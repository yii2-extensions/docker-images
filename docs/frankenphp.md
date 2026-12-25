# The `frankenphp` flavor

The `frankenphp` flavor runs [FrankenPHP](https://frankenphp.dev/) (`frankenphp run`, release `1.14.2`, set by
`FRANKENPHP_VERSION` in `docker-bake.hcl` and named by the label `io.github.yii2-extensions.frankenphp.version`) in
`APP_BASE_DIR`, under `tini`. FrankenPHP is a PHP application server built on [Caddy](https://caddyserver.com/): one
process answers HTTP, serves the files of the public directory and runs PHP in threads of its own, so its PHP is
thread-safe (ZTS) in every version. The image is built on the upstream image
`dunglas/frankenphp:<version>-php<PHP>-trixie` with the extensions of the other flavors, and serves plain HTTP: HTTPS
belongs to a reverse proxy in front of it.

It serves in one of two modes, chosen by `FRANKENPHP_MODE`, with the same image:

- **`classic`** (default): every request runs the entry script, `index.php` of the public directory, from the start, as
  PHP-FPM does. Any PHP application works as it is, Xdebug included.
- **`worker`**: `FRANKENPHP_WORKER_COUNT` workers boot the entry script once each and then serve request after request,
  keeping the application in memory. The entry script must be a worker script, which calls `frankenphp_handle_request()`
  in a loop (see [Worker mode](#worker-mode)).

## Quick start

With Docker Compose, from an application whose entry script is `public/index.php`, save this as `compose.yaml` in the
application root:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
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

FrankenPHP answers on `http://localhost:8080` in the classic mode, which runs any application as it is. Add
`FRANKENPHP_MODE: worker` to the environment for an entry script written as a [worker](#worker-mode).

## Variables

| Variable                   | Default        | Description                                                                                                              |
| -------------------------- | -------------- | ------------------------------------------------------------------------------------------------------------------------ |
| `FRANKENPHP_HTTP_PORT`     | `8080`         | Port of the HTTP server, on every address of the container.                                                              |
| `FRANKENPHP_MODE`          | `classic`      | `classic` or `worker`.                                                                                                   |
| `FRANKENPHP_WORKER_COUNT`  | twice the CPUs | Workers of the worker mode, each a thread that runs the entry script.                                                    |
| `FRANKENPHP_MAX_REQUESTS`  | `0`            | Requests after which FrankenPHP restarts a PHP thread, a worker included; `0` never restarts one.                        |
| `FRANKENPHP_ADMIN_ADDRESS` | `off`          | Caddy's admin API: `off`, a Unix socket (`unix//tmp/frankenphp-admin.sock`) or a loopback `host:port`.                   |
| `FRANKENPHP_STOP_TIMEOUT`  | `7`            | Seconds a stop may take before the requests still running are cut, `0` for none; see [Stopping](stopping.md#frankenphp). |
| `FRANKENPHP_CADDYFILE`     | unset          | Caddyfile to use instead of `Caddyfile` in `APP_BASE_DIR`; absolute, or relative to `APP_BASE_DIR`.                      |
| `HEALTHCHECK_PATH`         | `/.healthz`    | Path the Caddyfile answers itself to the loopback address and the health check asks for.                                 |

## Caddyfile

FrankenPHP reads the file `FRANKENPHP_CADDYFILE` names, otherwise the application's `Caddyfile` in `APP_BASE_DIR`,
otherwise the image's `/etc/frankenphp/Caddyfile`, and uses it as it is: the image passes nothing on the command line
but the file, and FrankenPHP runs in `APP_BASE_DIR`, where the relative paths of the file start. The image and the file
agree through the variables above (`FRANKENPHP_CADDYFILE` and `FRANKENPHP_STOP_TIMEOUT` aside, which belong to the
image), `APP_BASE_DIR` and `APP_PUBLIC_DIR`, which Caddy expands in the file (`{$VAR}`) and the entrypoint always sets,
restoring the default of one that is empty or removed from the container environment: an empty `FRANKENPHP_HTTP_PORT`
would make Caddy listen on port 80. The image's file reads all of them; an application's own file should too. A file
that sets its own values keeps them, and the container is unhealthy unless the file answers `HEALTHCHECK_PATH` on
`FRANKENPHP_HTTP_PORT`. At every start the entrypoint logs which file it uses, the values of `FRANKENPHP_HTTP_PORT` and
`HEALTHCHECK_PATH`, and a warning with the remedy when the file does not read them; it logs the mode and the bound of
the stop. A missing `FRANKENPHP_CADDYFILE` file stops the container with a remedy, and so do a port other than 1 to
65535, a mode other than `classic` and `worker`, a worker count that is not a positive number, a restart count that is
not a number, an admin address that is not `off`, `unix//` with an absolute path or a loopback address on another port
than the HTTP server (`localhost`, `127.x.x.x` or `[::1]`), a stop bound that is not a number of seconds, and a
`HEALTHCHECK_PATH` with a query, with other characters than letters, digits and `/ _ . ~ -`, or with a `.` or `..`
segment, which Caddy removes from the request path but not from the path the Caddyfile matches.

The variables of the upstream image, `SERVER_NAME`, `SERVER_ROOT`, `FRANKENPHP_CONFIG`, `CADDY_GLOBAL_OPTIONS`,
`CADDY_EXTRA_CONFIG` and `CADDY_SERVER_EXTRA_DIRECTIVES`, mean something only to a Caddyfile that reads them; the
image's does not. The entrypoint logs a warning for each one that is set and that the file in use does not read, with
the variable to set instead (`FRANKENPHP_HTTP_PORT`, `APP_PUBLIC_DIR`, `FRANKENPHP_MODE`) or the advice to write an own
Caddyfile.

A complete `Caddyfile` for an application, the image's own file, which FrankenPHP can also read outside the image when
the variables are set:

```caddyfile
# The mode, imported by the name FRANKENPHP_MODE gives it
(frankenphp-mode-classic) {
}

(frankenphp-mode-worker) {
    worker {
        file {$APP_BASE_DIR}/{$APP_PUBLIC_DIR}/index.php
        num {$FRANKENPHP_WORKER_COUNT}
    }
}

{
    admin {$FRANKENPHP_ADMIN_ADDRESS}
    auto_https off

    servers {
        protocols h1 h2c
    }

    frankenphp {
        max_requests {$FRANKENPHP_MAX_REQUESTS}
        import frankenphp-mode-{$FRANKENPHP_MODE}
    }
}

http://:{$FRANKENPHP_HTTP_PORT} {
    root * {$APP_BASE_DIR}/{$APP_PUBLIC_DIR}
    log
    encode zstd br gzip

    header {
        ?Referrer-Policy "strict-origin-when-cross-origin"
        ?X-Content-Type-Options "nosniff"
        ?X-Frame-Options "SAMEORIGIN"
        -Server
    }

    # the health check, answered by Caddy to the container only
    @health {
        path {$HEALTHCHECK_PATH}
        remote_ip 127.0.0.1 ::1
    }
    log_skip @health
    respond @health "OK" 200

    # hidden files, and every PHP file but the entry script
    @hidden {
        path */.*
        not path /.well-known/*
    }
    respond @hidden 403

    @php {
        path *.php *.php/*
        not path /index.php /index.php/*
    }
    respond @php 403

    php_server {
        try_files {path} index.php
    }
}
```

Caddy indents with tabs and logs a warning at every start for a file that `frankenphp fmt` would change, as it would
this one, indented with spaces here; run `frankenphp fmt --overwrite Caddyfile` after copying or editing it. Add the
application's own directives inside the site block, for example a `header` with its Content-Security-Policy or a
`@static` matcher with `header Cache-Control` for files whose names change with their content.

### What the image's Caddyfile serves

A file of the public directory that exists is served as it is, compressed with zstd, Brotli or gzip when the client
accepts it; every other path goes to the entry script, `/index.php` without path info (`/site/about` keeps its request
URI, from which Yii reads the route), and a request for `/index.php/<path>` passes `/<path>` as path info. It refuses
with 403 the hidden files and directories (`.htaccess`, `.git`, `.env`), except `/.well-known/`, and every PHP file but
the entry script, also below `uploads/`, so only the entry script runs, as in the other web flavors. Answers get
`X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN` and `Referrer-Policy: strict-origin-when-cross-origin`
unless the application sets them, and no `Server` header; PHP sends no `X-Powered-By` (`PHP_EXPOSE=0`). It sets no
Content-Security-Policy and no cache lifetime for static files, which depend on the application. HTTP/2 without TLS
(h2c) is answered to clients that use it with prior knowledge, as reverse proxies can; there is no HTTP/3 without TLS.

## Worker mode

A worker script boots the application once and then hands each request to it:

```php
<?php

// public/index.php of the worker mode: boot once, then serve request after request
require dirname(__DIR__) . '/vendor/autoload.php';

$application = require dirname(__DIR__) . '/config/bootstrap.php';

$handler = static function () use ($application): void {
    $application->handle(); // the application serves the current request from the superglobals
};

while (frankenphp_handle_request($handler)) {
    gc_collect_cycles();
}
```

Such a script cannot serve the classic mode: there `frankenphp_handle_request()` throws, and the request answers 500. A
Yii application needs a runner that resets its state between requests, such as the one the starter's worker layer uses.
When the image's Caddyfile is used, the entrypoint refuses to start the worker mode without a readable `index.php` in
the public directory. A request that arrives while the workers boot waits for one; a worker that fails at boot is logged
and started again, and after six failures in a row, about three seconds, FrankenPHP and the container exit with status 1
(`too many consecutive failures`). The workers keep the application in memory: load a code change by restarting the
container, or by restarting the workers through the admin API
(`FRANKENPHP_ADMIN_ADDRESS=unix//tmp/frankenphp-admin.sock`, then
`curl --unix-socket /tmp/frankenphp-admin.sock -X POST http://localhost/frankenphp/workers/restart` in the container).
FrankenPHP can also watch the files and restart the workers itself (`watch` in the `worker` block of an own Caddyfile);
the image does not turn that on. Xdebug 3.5 in the `dev` variant debugs a worker at its boot only, not each request
(Xdebug 3.6 changes that); debug in the classic mode. `FRANKENPHP_MAX_REQUESTS` recycles a worker after that many
requests, against memory that the application leaks; FrankenPHP marks the setting experimental.

## PHP settings, health check, admin API and logs

**PHP settings.** The requests read the PHP settings of every server (see [PHP](php.md#php-settings)), all `PHP_*`
variables of that section included, then `/usr/local/etc/php/server.d/zz-frankenphp.ini`, in the directory only
FrankenPHP reads (the entrypoint adds it to `PHP_INI_SCAN_DIR` for it), so a command given to `docker run` or
`docker exec` keeps the command line's settings. FrankenPHP writes the PHP errors it logs to Caddy's log, as JSON lines,
also with the default `PHP_ERROR_LOG`; PHP sessions are stored in `/run/yii2/sessions`. The file also turns the JIT off
in every variant, whatever the variant's file says: the server's threads share one JIT buffer, FrankenPHP 1.14.1 fixed a
use-after-free in its JIT support, and a Yii request spends its time waiting for databases more than running PHP code;
`opcache.jit` in an own `php_ini` global option of the Caddyfile turns it on again. It sets
`imagick.set_single_thread=1`, as FrankenPHP advises: ImageMagick's own OpenMP threads can conflict with FrankenPHP's.
That is php-imagick's default too; the image keeps it in place. Many concurrent Imagick operations ran without a failure
with and without it, which does not prove the conflict cannot happen. `max_execution_time` counts wall-clock time here,
so it also ends a request that waits.

**Health check.** The `healthcheck` command, which the Docker `HEALTHCHECK` runs with the timing of the other flavors,
asks FrankenPHP on `127.0.0.1`, port `FRANKENPHP_HTTP_PORT`, for `HEALTHCHECK_PATH`, by default `/.healthz`, and fails
unless it answers with a 2xx status within three seconds. The Caddyfile answers that path itself, without PHP, to the
loopback address only and outside the access log; other clients get what any request for that path gets, a 403 for the
default, which is a hidden path, or the application's answer for another path. The check fails while FrankenPHP is down
or not listening yet. Caddy starts its HTTP server and FrankenPHP's workers in no fixed order, so in the worker mode the
check can pass while the workers still boot; a request that arrives then waits for a worker, and workers that cannot
boot end the container instead. Its output says why it failed: no answer on the port, or the status of the answer (403,
or the application's 404, when the file does not answer the path). Like the other health checks, it is a PHP script run
without `php.ini` that needs no extra package.

**Admin API.** Caddy's admin API can replace the whole server configuration, so it is off by default
(`FRANKENPHP_ADMIN_ADDRESS=off`, which Caddy logs as a warning at start). Turn it on to restart the workers or read the
metrics, on a Unix socket, which only processes of the container can reach and which no URL names
(`unix//tmp/frankenphp-admin.sock`), or on a loopback address (`localhost:2019`), which PHP code of the application
could reach with an HTTP client. The entrypoint refuses any other address.

**Logs.** FrankenPHP writes Caddy's log to standard error as JSON lines: the start, a line per request (the access log
of the image's Caddyfile, without the health checks), and the PHP errors and `error_log()` calls of the requests, as
entries of the `http.handlers.php` logger. Caddy keeps its state (the autosaved configuration, an instance id, locks) in
`XDG_CONFIG_HOME` and `XDG_DATA_HOME`, both under `/tmp/frankenphp`, which every user can write, so a read-only root
filesystem needs `--tmpfs /tmp`, and `--tmpfs /run/yii2:mode=1777` for the PHP sessions; it obtains no certificate.

## Check a running container

The `frankenphp` flavor answers HTTP on port 8080 itself. Check which Caddyfile FrankenPHP reads, the mode, and whether
it answers the health check:

```bash
docker compose logs app | grep -E 'FrankenPHP configuration|Mode:'
docker compose exec app healthcheck
docker compose exec app frankenphp version
```

The first line names the file (the application's `Caddyfile`, the file of `FRANKENPHP_CADDYFILE` or the image's
`/etc/frankenphp/Caddyfile`) and the variables it is expected to read; a warning follows when the file does not read
them, and one for each variable of the upstream image (`SERVER_NAME`, `FRANKENPHP_CONFIG`, ...) that is set but not
read. `healthcheck` asks for `HEALTHCHECK_PATH` (default `/.healthz`) on `FRANKENPHP_HTTP_PORT` and prints why it fails.
FrankenPHP logs JSON lines to standard error: a line per request, and the PHP errors of the requests as entries of the
`http.handlers.php` logger.

In the worker mode (`FRANKENPHP_MODE: worker`) the workers keep the application in memory. Restart the service after a
code change, or turn the admin API on with a Unix socket and restart only the workers:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
    environment:
      FRANKENPHP_MODE: worker
      FRANKENPHP_ADMIN_ADDRESS: unix//tmp/frankenphp-admin.sock
```

```bash
docker compose exec app curl --fail --unix-socket /tmp/frankenphp-admin.sock -X POST \
    http://localhost/frankenphp/workers/restart
```

Debug with Xdebug in the classic mode: in the worker mode it connects when a worker boots, not for each request.

## Stopping

`docker stop` lets the requests in flight finish, in both modes, and cuts the ones still running after
`FRANKENPHP_STOP_TIMEOUT` seconds; see [Stopping](stopping.md#frankenphp).

[Back to documentation](../README.md#documentation)
