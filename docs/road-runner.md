# The `road-runner` flavor

The `road-runner` flavor runs [RoadRunner](https://roadrunner.dev/) (`rr serve`, release `3.5.0`, set by
`ROADRUNNER_VERSION` in `docker-bake.hcl` and named by the label `io.github.yii2-extensions.roadrunner.version`) in
`APP_BASE_DIR`, under `tini`. It answers HTTP itself and passes requests to PHP worker processes: PHP command line
processes that run the application's worker loop and serve request after request. The application provides that loop,
usually in its entry script, with the Composer packages `roadrunner/http` and a PSR-7 implementation such as
`nyholm/psr7`; they require the `sockets` extension, which every flavor loads in every variant.

## Quick start

With Docker Compose, from an application whose entry script `public/index.php` runs the worker loop, save this as
`compose.yaml` in the application root:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/road-runner:8.5-debian-dev
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - .:/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"
```

```bash
export APP_UID="$(id -u)" APP_GID="$(id -g)"
docker compose up -d --wait
curl --fail http://127.0.0.1:8080/
```

RoadRunner answers on `http://localhost:8080`, serves the files of `public/` itself and passes every other request to
the workers. The workers keep the application in memory: restart the container to load code changes.

## Variables

| Variable                    | Default                | Description                                                                                                               |
| --------------------------- | ---------------------- | ------------------------------------------------------------------------------------------------------------------------- |
| `ROADRUNNER_HTTP_ADDRESS`   | `0.0.0.0:8080`         | Address of the HTTP server (`http.address`).                                                                              |
| `ROADRUNNER_STATUS_ADDRESS` | `127.0.0.1:2114`       | Address of the status plugin (`status.address`), which the health check asks.                                             |
| `ROADRUNNER_RPC_ADDRESS`    | `tcp://127.0.0.1:6001` | Address of the RPC server (`rpc.listen`), which the workers, `rr reset` and `rr workers` use: `tcp://host:port`.          |
| `ROADRUNNER_GRACE_PERIOD`   | `5`                    | Seconds RoadRunner's plugins get to stop (`endure.grace_period`); see [Stopping](stopping.md#road-runner).                |
| `ROADRUNNER_STOP_TIMEOUT`   | grace period plus `2`  | Seconds a stop may take before the requests still running are cut, `0` for none; see [Stopping](stopping.md#road-runner). |
| `ROADRUNNER_LOG_MODE`       | `production`           | Mode of RoadRunner's log (`logs.mode`): `production` (JSON lines), `development` (text), `raw`, `off` or `none`.          |
| `ROADRUNNER_CONFIG`         | unset                  | Configuration file to use instead of `.rr.yaml` in `APP_BASE_DIR`; absolute, or relative to `APP_BASE_DIR`.               |
| `HEALTHCHECK_PATH`          | `/health?plugin=http`  | What the health check asks the status plugin for: an absolute path with an optional query.                                |

## Configuration file

RoadRunner reads the file `ROADRUNNER_CONFIG` names, otherwise the application's `.rr.yaml` in `APP_BASE_DIR`, otherwise
the image's `/etc/rr.yaml`, and uses it as it is: the image passes nothing on the command line but the file and the
working directory (`APP_BASE_DIR`, where the relative paths of the file start). The image and the file agree through the
variables above and `APP_PUBLIC_DIR`, which RoadRunner expands in the file (`${VAR}`) and the entrypoint always sets,
restoring the default of one that is empty or removed from the container environment. The image's file reads all of
them; an application's own file should too. A file that sets its own values keeps them: the server listens where the
file says, and the container is unhealthy unless the file enables the status plugin on `ROADRUNNER_STATUS_ADDRESS`. At
every start the entrypoint logs which file it uses and the values of the variables it expects the file to read, then a
warning with the remedy that names those the file does not mention. A missing `ROADRUNNER_CONFIG` file stops the
container with a remedy, and so do an address that is not `host:port`, `[IPv6]:port` or `:port`, the same address for
HTTP and the status plugin, a grace period that is not a positive number of seconds, a stop timeout that is not a number
of seconds or is shorter than the grace period, and a `HEALTHCHECK_PATH` with other characters than letters, digits and
`/ _ . ~ -` (in its query also `= & , %`). `ROADRUNNER_STOP_TIMEOUT` is the image's, not RoadRunner's: the file does not
read it.

A complete `.rr.yaml` for an application, which RoadRunner can also read outside the image when the variables are set:

```yaml
version: "3"

rpc:
  listen: "${ROADRUNNER_RPC_ADDRESS}"

server:
  # the entry script runs the worker loop
  command: "php -f ${APP_PUBLIC_DIR}/index.php"
  relay: pipes

http:
  address: "${ROADRUNNER_HTTP_ADDRESS}"
  access_logs: true
  middleware: [static, compression]
  static:
    dir: "${APP_PUBLIC_DIR}"
    forbid: [".php", ".htaccess"]
  pool:
    num_workers: 4
    supervisor:
      max_worker_memory: 128

status:
  address: "${ROADRUNNER_STATUS_ADDRESS}"

endure:
  grace_period: "${ROADRUNNER_GRACE_PERIOD}s"

logs:
  mode: "${ROADRUNNER_LOG_MODE}"
  level: info
```

The image's `/etc/rr.yaml` is the same without `pool`, so RoadRunner starts one worker per CPU it sees. Write each value
as one plain `${VAR}`, as above. RoadRunner 3.5.0 also accepts `${VAR:-default}`, for a file that must work where the
variables are not set, but a string that combines `${A}` with `${B:-default}` expands to an empty string.

The `compression` middleware compresses what the workers answer with Zstandard, Brotli or gzip, whichever the client
accepts; the files of the public directory are served as they are. RoadRunner 3.5.0 replaced the `gzip` and `zstd`
middleware with it: a `.rr.yaml` that still lists one of them starts, logs `requested middleware does not exist` and
answers without compression until the entry is renamed.

## Workers, health check and logs

**Workers.** A worker's standard output is its protocol with RoadRunner: anything else PHP prints there, such as a
warning raised before the worker loop starts, ends the worker and, while RoadRunner starts, RoadRunner itself
(`validation failed on the message sent to STDOUT`). The workers read the PHP settings of the requests (see
[PHP](php.md#php-settings)), which the entrypoint adds for RoadRunner only, then `zz-road-runner.ini`, which turns
`display_errors` off in every variant: PHP logs each error on standard error (`PHP_LOG_ERRORS`, `PHP_ERROR_LOG`), and
RoadRunner writes what a worker prints there as `INFO` lines of the `server` logger. A command, `docker exec` included,
keeps the command line's settings. OPcache runs in the workers too (`opcache.enable_cli` is on in every variant). A
worker that exits while RoadRunner starts makes RoadRunner, and the container, exit with status 1; a worker that fails
later is replaced, and while none can start the health check fails. The workers keep the application in memory between
requests, so code changes need a restart of the container.

**Health check.** The `healthcheck` command, which the Docker `HEALTHCHECK` runs with the timing of the other flavors,
asks the status plugin on `ROADRUNNER_STATUS_ADDRESS` (a wildcard host on loopback) for `HEALTHCHECK_PATH`, by default
`/health?plugin=http`, and fails unless it answers 200 within three seconds: by default, at least one HTTP worker is
ready. Its output says why it failed: no answer, because RoadRunner is not running or still starting or the
configuration file does not set `status.address` to `${ROADRUNNER_STATUS_ADDRESS}`, or the status and body of the answer
(503 when no worker is ready, 404 for a path the plugin does not serve). `/ready?plugin=http` is stricter: it answers
503 whenever every worker is busy, so a loaded server turns unhealthy; that is why it is not the default. Name a plugin:
`/health` alone answers 200 without checking any. `HEALTHCHECK_PATH` is the variable that moves the public health
endpoint of the `apache` flavor; here it is what the health check asks, and it may carry a query. An empty or removed
value takes the default. Like the PHP-FPM health check, it is a PHP script run without `php.ini` that needs no extra
package.

**Logs.** RoadRunner writes its log, one log line per request with `access_logs: true` and the workers' standard error
included, to standard error, as JSON lines by default (`ROADRUNNER_LOG_MODE=production`) or as text with
`ROADRUNNER_LOG_MODE=development`, and one start line to standard output.

## Check a running container

The `road-runner` flavor answers HTTP on port 8080 itself; its workers keep the application in memory, so restart the
service after a code change. Check which configuration file RoadRunner reads and whether a worker is ready:

```bash
docker compose logs app | grep 'RoadRunner configuration'
docker compose exec app healthcheck
docker compose exec app rr --version
docker compose restart app
```

The first line names the file (the application's `.rr.yaml`, the file of `ROADRUNNER_CONFIG` or the image's
`/etc/rr.yaml`) and the variables it is expected to read; a warning follows when the file does not read them.
`healthcheck` asks RoadRunner's status plugin for `HEALTHCHECK_PATH` (default `/health?plugin=http`) and prints why it
fails: no answer on `ROADRUNNER_STATUS_ADDRESS` (the configuration file must set `status.address` to it) or no ready
worker. RoadRunner logs JSON lines to standard error, a line per request and what the workers print on standard error
among them, PHP errors included; a worker must print nothing else on standard output.

## Stopping

`docker stop` lets the requests in flight finish and cuts the ones still running after `ROADRUNNER_STOP_TIMEOUT`
seconds; see [Stopping](stopping.md#road-runner).

[Back to documentation](../README.md#documentation)
