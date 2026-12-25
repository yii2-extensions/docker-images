# The `rapira` flavor

The `rapira` flavor runs [Rapira](https://rapira.rs/) (`rapira serve`, release `0.12.0`, set by `RAPIRA_VERSION` in
`docker-bake.hcl` and named by the label `io.github.yii2-extensions.rapira.version`) in `APP_BASE_DIR`, under `tini`.
Rapira is a PHP application server written in Rust: one process answers HTTP, serves the files of the public directory
and runs PHP in threads of its own, so its PHP is thread-safe (ZTS) in every version. The image is built on the upstream
image `ghcr.io/rapira-rs/rapira:<version>-php<PHP>-trixie` with the extensions of the other flavors, for PHP 8.4 and
newer: Rapira publishes no image for PHP 8.3. It serves plain HTTP/1.1; HTTPS belongs to a reverse proxy in front of it.

It serves in one of three [modes](#modes), chosen by `RAPIRA_MODE`, with the same image: `classic` (default) runs any
PHP application as it is; `worker` and `dispatcher` keep the application in memory and need an entry script written for
them.

## Quick start

With Docker Compose, from an application whose entry script is `public/index.php`, save this as `compose.yaml` in the
application root:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/rapira:8.5-debian-dev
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

Rapira answers on `http://localhost:8080` in the classic mode. An application that has its own `rapira.toml` in the
application root is served as that file says; see [Configuration file](#configuration-file).

## Variables

| Variable                | Default          | Description                                                                                                                                                      |
| ----------------------- | ---------------- | ---------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `RAPIRA_HTTP_PORT`      | `8080`           | Port of the HTTP server, on every IPv4 address of the container (`http.listen`).                                                                                 |
| `RAPIRA_STATUS_ADDRESS` | `127.0.0.1:2114` | Loopback IP address and port of Rapira's probes (`observability.listen`), which the health check asks.                                                           |
| `RAPIRA_MODE`           | `classic`        | `classic`, `worker` or `dispatcher` (`http.pool.mode`).                                                                                                          |
| `RAPIRA_WORKER_COUNT`   | one per CPU      | Workers, each a thread that runs PHP (`http.pool.workers`).                                                                                                      |
| `RAPIRA_MAX_REQUESTS`   | `0`              | Requests after which a worker boots the application again, `0` for never; Rapira adds up to half of the number (`http.pool.max_requests`). No effect in classic. |
| `RAPIRA_STOP_TIMEOUT`   | `7`              | Seconds a stop may take before the requests still running are cut, `0` for none; see [Stopping](stopping.md#rapira).                                             |
| `RAPIRA_LOG_LEVEL`      | `info`           | Level of Rapira's own log (`log.level`): `error`, `warn`, `info`, `debug` or `trace`.                                                                            |
| `RAPIRA_CONFIG`         | unset            | Configuration file to use instead of `rapira.toml` in `APP_BASE_DIR`; absolute, or relative to `APP_BASE_DIR`.                                                   |

An empty variable, or one removed from the container environment, takes its default. A value that Rapira would not
accept stops the container with a remedy. `HEALTHCHECK_PATH` has no effect in this flavor.

## Configuration file

Rapira reads the file `RAPIRA_CONFIG` names, otherwise the application's `rapira.toml` in `APP_BASE_DIR`, otherwise the
file the entrypoint writes. At every start the entrypoint logs which one it uses.

### The file the entrypoint writes

Rapira expands no variable in its configuration file and takes no option on the command line. For an application without
a file of its own, the entrypoint therefore writes `/run/yii2/rapira/rapira.toml` at every start, from the variables
above, `APP_BASE_DIR`, `APP_PUBLIC_DIR` and PHP's own limits. With the defaults it is:

```toml
[http]
listen = "0.0.0.0:8080"
max_body_size_mb = 50
middleware = ["compress", "static"]

[http.static]
root = "/app/public"

[http.pool]
entrypoint = "/app/public/index.php"
mode = "classic"
max_requests = 0

[observability]
listen = "127.0.0.1:2114"

[observability.probes]

[server]
stop_timeout_secs = 17

[log]
level = "info"
format = "json"

[log.targets]
php = "debug"
```

- `max_body_size_mb` is `PHP_POST_MAX_SIZE` in MiB, rounded up; Rapira answers 413 to a larger body. Rapira has no value
  for "no limit": a PHP limit of `0` becomes 1048576 MiB.
- `workers` is written when `RAPIRA_WORKER_COUNT` is set.
- In the dispatcher mode, where Rapira parses the uploads itself, `[http.uploads]` is written with
  `PHP_UPLOAD_MAX_FILESIZE` and `PHP_MAX_FILE_UPLOADS`; the latter must be at least 1 there.
- `stop_timeout_secs` is `RAPIRA_STOP_TIMEOUT` plus 10, or 86400, Rapira's maximum, when that is `0`.
- `php = "debug"` lets `PHP_ERROR_REPORTING` alone choose which PHP errors are logged; see
  [PHP settings, health check and logs](#php-settings-health-check-and-logs).

The entrypoint refuses to start Rapira with this file when the public directory has no readable `index.php`.

### An application's own file

An application's own file is used as it is. No variable changes what it sets: `RAPIRA_HTTP_PORT`, `RAPIRA_MODE`,
`RAPIRA_WORKER_COUNT`, `RAPIRA_MAX_REQUESTS`, `RAPIRA_LOG_LEVEL` and `PHP_POST_MAX_SIZE` do not reach it.
`RAPIRA_STATUS_ADDRESS` and `RAPIRA_STOP_TIMEOUT` still tell the health check and the stop script of the image what to
do, so the file must agree with them. Start from the file above; relative paths in it start at the directory of the
file. For the container to behave as documented, it needs:

- **A reachable address.** `http.listen` on `0.0.0.0`: on `127.0.0.1`, Rapira's own default, a published port does not
  reach Rapira, while the health check still passes.
- **The probes.** `[observability]` with `listen` set to `RAPIRA_STATUS_ADDRESS`, and `[observability.probes]`. Without
  them the health check fails.
- **A log level.** Rapira's own default, `log.level = "error"`, hides PHP warnings, notices and deprecations. Set
  `[log.targets]` with `php = "debug"` to log every PHP error that `PHP_ERROR_REPORTING` allows.
- **A long enough stop.** `server.stop_timeout_secs` at least `RAPIRA_STOP_TIMEOUT` plus 10, as the image writes it.
  Rapira cuts the requests five seconds before its own deadline and exits with status 0, so with a shorter value a cut
  request looks like a clean stop. Rapira's default, 30, is enough for the default of `RAPIRA_STOP_TIMEOUT`.
- **The body limit.** Rapira's own defaults are 8 MiB for `http.max_body_size_mb` and, in the dispatcher mode, 2 MiB for
  `http.uploads.max_file_size_mb`, whatever the `PHP_*` variables say.

The entrypoint reads the file at startup and logs a warning with the remedy for each of the first four that it finds
missing. Set `http.pool.mode` too: Rapira's own default is `dispatcher`.

## Modes

| Mode         | The entry script                                            | Requests reach it through                                           |
| ------------ | ----------------------------------------------------------- | ------------------------------------------------------------------- |
| `classic`    | Runs from the start for every request, as with PHP-FPM      | The PHP superglobals; any PHP application works as it is            |
| `worker`     | Boots once per worker, then serves request after request    | The PHP superglobals, in a loop around `\Rapira\handle_request()`   |
| `dispatcher` | Boots once per worker, then takes one request after another | Objects from `\Rapira\get_dispatcher()`; no superglobals are filled |

A Yii application needs the package [`yii2-extensions/rapira`](https://github.com/yii2-extensions/rapira) for the worker
and dispatcher modes; its documentation has the entry script and the requirements of each mode. With that entry script
in `public/index.php`, choose the mode in the environment:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/rapira:8.5-debian-dev
    environment:
      RAPIRA_MODE: worker
```

The two functions belong to the server and work in their own mode only: a script that calls `\Rapira\handle_request()`
without detecting the mode answers 500 in the classic mode. While the workers boot, the health check fails. Workers that
cannot boot end the container with status 70, after several attempts.

The worker and dispatcher modes keep the application in memory. After a code change, restart the container or send
`SIGHUP`, on which every worker boots the application again while the container keeps running:

```bash
docker compose kill --signal HUP app
```

`SIGHUP` does not read the configuration file or the PHP settings again; those need a restart.

## What Rapira serves, and what it does not

A file of the public directory that exists is served as it is; every other path goes to the entry script, as
`/index.php`, and keeps its request URI, from which Yii reads the route. Answers of at least 1 KiB are compressed with
zstd or gzip when the client accepts it. PHP sends no `X-Powered-By` (`PHP_EXPOSE=0`), and Rapira sends no `Server`
header.

Rapira `0.12.0` leaves the rest to the application or to a reverse proxy in front of it:

- **No TLS and no HTTP/2.**
- **No access log.**
- **No response headers.** It adds no `X-Content-Type-Options`, `X-Frame-Options` or `Referrer-Policy`, which the
  `frankenphp` flavor sends, and no setting adds one.
- **No refused paths.** Hidden files and directories (`.git`, `.env`, and `/.well-known/`) and every `.php` file but the
  entry script are neither served nor run: a request for one reaches the entry script, and the application answers it.
  The `frankenphp` flavor answers 403 to them and serves `/.well-known/`.
- **No cache lifetime for static files.** They carry an `ETag` and `Last-Modified`, but no `Cache-Control`.
- **No path info.** `PATH_INFO` is empty in the classic mode, also for `/index.php/site/about`.
- **No container variables in `$_SERVER`** in the classic and worker modes. Read them with `getenv()`, which works in
  every mode.

## PHP settings, health check and logs

**PHP settings.** The requests read the PHP settings of every server (see [PHP](php.md#php-settings)), all `PHP_*`
variables of that section included, then `/usr/local/etc/php/server.d/zz-rapira.ini`, in the directory only Rapira reads
(the entrypoint adds it to `PHP_INI_SCAN_DIR` for it), so a command given to `docker run` or `docker exec` keeps the
command line's settings. The file turns the JIT off in every variant, because the server's threads share one JIT buffer,
sets `imagick.set_single_thread=1`, and leaves `error_log` empty unless `PHP_ERROR_LOG` is set, so that PHP hands its
errors to Rapira. PHP sessions are stored in `/run/yii2/sessions`. `max_execution_time` counts wall-clock time here, so
it also ends a request that waits.

**The `redis` extension.** The image ships the same extensions as the other flavors, `redis` included (PHP 8.6 aside,
see [Variants](php.md#variants)). Rapira removed it from its own images; the
[changelog of `0.10.0`](https://github.com/rapira-rs/rapira/blob/v0.12.0/CHANGELOG.md) says: "Removed the `redis`
extension because it is unsafe under ZTS PHP."

**Health check.** The `healthcheck` command, which the Docker `HEALTHCHECK` runs with the timing of the other flavors,
asks Rapira's readiness probe, `GET /readyz` on `RAPIRA_STATUS_ADDRESS`, and fails unless it answers 200 within three
seconds: at least one worker serves or waits for a request. The probe runs no PHP, so an application that answers with
errors is still healthy. It listens on a loopback address only, on a port of its own; `/readyz` on the HTTP port goes to
the application. Its output says why it failed: no answer (Rapira is not running or still starting, or the configuration
file does not serve the probes there) or the status of the answer (503 while no worker is ready).

**Logs.** Rapira writes its log to standard error as JSON lines: a few at the start, then none per request. PHP errors
and `error_log()` calls of the requests are entries with the target `php`. With the file the entrypoint writes,
`PHP_ERROR_REPORTING` alone chooses which PHP errors are logged, whatever `RAPIRA_LOG_LEVEL` says. In `dev`, where
Xdebug is loaded, they all arrive at the level `INFO`.

**Read-only root filesystem.** It needs `--tmpfs /tmp`, for PHP's temporary files and the uploads of the dispatcher
mode, and `--tmpfs /run/yii2:mode=1777`, for the PHP sessions and the configuration file.

## Check a running container

The `rapira` flavor answers HTTP on port 8080 itself. Check which configuration file Rapira reads, the mode, and whether
a worker is ready:

```bash
docker compose logs app | grep -E 'Rapira configuration|Mode:'
docker compose exec app healthcheck
docker compose exec app rapira --version
docker compose exec app cat /run/yii2/rapira/rapira.toml
```

The first command names the file: the one the entrypoint wrote, with the port and the address of the probes, or the
application's own, for which no `Mode:` line follows. A warning follows when an application's file does not serve the
probes. `healthcheck` prints why it fails. The last command prints the file the entrypoint wrote; it does not exist when
the application has its own.

## Stopping

`docker stop` lets the requests in flight finish, in every mode, and cuts the ones still running after
`RAPIRA_STOP_TIMEOUT` seconds; see [Stopping](stopping.md#rapira).

[Back to documentation](../README.md#documentation)
