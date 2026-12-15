# Use the images with an application

The commands below assume the [quick start](../README.md#quick-start) container named `app` of the `apache` flavor and
an application mounted at `/var/www/app`, unless a section names another flavor. The `fpm`, `cli`, `road-runner` and
`frankenphp` flavors mount the application at `/app`. Use your actual container name for another environment.

## Composer and console commands

`docker exec` runs the command directly as the container user; it does not rerun the entrypoint. Automatic Composer
installation is skipped when `vendor/` exists, even if a lockfile changed. Reconcile dependencies explicitly:

```bash
docker exec -e COMPOSER_HOME=/tmp/app-composer app composer install --no-interaction --prefer-dist
docker exec app php yii help
```

Only run migrations against the database authorized for this application. The opt-in `YII_RUN_MIGRATIONS=true` executes
`php yii migrate --interactive=0` at startup, except when `YII_ENV=test`. Service waits check TCP access, not
credentials, schema readiness or database health. Use application-specific database variables in its PHP configuration;
the image's `DB_*_HOST` variables configure only the optional TCP wait.

A one-off command given to `docker run IMAGE COMMAND` still runs entrypoint initialization first. Disable unwanted
startup work explicitly for a test or diagnostic container:

```bash
docker run --rm --user "$(id -u):$(id -g)" \
    -e SKIP_COMPOSER_INSTALL=true -e SKIP_DB_WAIT=true -e YII_RUN_MIGRATIONS=false \
    --mount type=bind,src="$PWD",dst=/var/www/app \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0 php -v
```

The `cli` flavor is made for these commands: it skips the Composer install unless `SKIP_COMPOSER_INSTALL=false`, runs
the command under `tini` in `/app` and exits with its status. Run console commands, Composer and test suites with it,
beside a web container or in CI:

```bash
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev ./yii help
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app -e COMPOSER_HOME=/tmp/composer \
    ghcr.io/yii2-extensions/cli:8.5-debian-dev composer install --no-interaction --prefer-dist
docker run --rm -it ghcr.io/yii2-extensions/cli:8.5-debian-dev
```

The last command opens the interactive PHP shell, the image's default command. A queue worker runs the same way as a
long-lived service; see the [README](../README.md#console-commands-and-queue-workers) for a Compose example and how it
stops.

## PHP-FPM behind a web server

The `fpm` flavor serves nothing over HTTP. The web server in front of it, in its own container on the same network,
serves the files of the public directory and passes the entry script over FastCGI to port 9000; it must see the
application at the same path as PHP-FPM, `APP_BASE_DIR` (`/app` by default), with `APP_PUBLIC_DIR` under it as its
document root, and must not pass any other PHP file. The [README](../README.md#php-fpm-behind-nginx) has a Compose file
and an nginx server block for `nginx/nginx-unprivileged`, which runs without root on port 8080. The official `nginx`
image works with the same server block and the same port mapping (`8080` inside the container); to serve on port 80
inside the container, change both the `listen` directive and the container side of the mapping (`127.0.0.1:8080:80`).
Keep port 9000 unpublished.

```bash
docker compose exec app php -v
docker compose exec app healthcheck
docker compose logs app
```

`healthcheck` asks PHP-FPM for its ping page, as the Docker health check does. PHP-FPM writes its request log, without
the health check's requests, to standard error, as the official image does; the web server keeps its own access log.

## RoadRunner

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
among them, PHP errors included; a worker must print nothing else on standard output. See
[RoadRunner](configuration.md#roadrunner) for the variables and a complete `.rr.yaml`.

## FrankenPHP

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

Debug with Xdebug in the classic mode: in the worker mode it connects when a worker boots, not for each request. See
[FrankenPHP](configuration.md#frankenphp) for the variables and a complete `Caddyfile`.

## Mounts and persistence

A bind mount of the project at `/var/www/app` hides files copied there by a derived image, including `vendor/`. Do not
expect dependencies baked into the image to remain visible under a full project mount. Install them into the mounted
project or select application-owned mounts deliberately.

The image does not declare application volumes. Files in a container's writable layer disappear when it is removed.
Persist uploads and any file-backed application state using paths chosen for the application. An empty named volume is
not guaranteed to be writable by an arbitrary UID; initialize only a new volume you own, and verify permissions using
the intended runtime user. Avoid `chmod -R 777` and recursive ownership changes to a shared checkout.

PHP sessions default to `/run/yii2/sessions`. Treat runtime state and generated self-signed certificates as ephemeral;
use mounted certificates and an application-managed session store when persistence is required. For an advanced
template, set `APACHE_DOCUMENT_ROOT` to its actual `frontend/web` or `backend/web` and prepare its corresponding runtime
and assets directories; the default paths target a single `web/` entry point. Images from `v2.6.0` also accept
`APP_PUBLIC_DIR=frontend/web`, which creates that directory's `assets` and `uploads` too; the entrypoint still creates
only the `runtime` directory at the application root. For `v2.0.0`, adapt the
[directory override](installation.md#match-the-document-root) to that path as well.

## Configuration and diagnostics

```bash
docker logs --tail 100 app
docker inspect --format '{{json .State.Health}}' app
docker exec app healthcheck
docker exec app apache2ctl configtest   # apache flavor
docker exec app php -v
docker exec app php -m
curl --fail http://127.0.0.1:8080/health
curl --fail --insecure https://127.0.0.1:8443/health
```

`--insecure` is for the generated local certificate only. Use trusted certificates for deployed applications. `YII_ENV`
and `YII_DEBUG` must be consumed by the application's bootstrap. The health response echoes `YII_ENV` but does not prove
that the application changed its own environment.

Most `PHP_*` variables configure the PHP-FPM pool, not CLI PHP. `docker exec app php -i` cannot verify the effective Web
request settings. Inspect a controlled application response for those; do not expose a public `phpinfo()` page. For a
CLI process, pass `php -d memory_limit=512M ...` as needed. See [Xdebug configuration](configuration.md#xdebug) and
[test commands](testing.md#test-an-application).

With `ENABLE_FPM_STATUS=true`, query the status from inside the container because the endpoint is loopback-only:

```bash
docker exec app curl --fail 'http://127.0.0.1/fpm-status?full'
```

Production `prod` uses HTTPS-only session cookies. For local HTTP testing, choose `dev` or supply an intentional PHP
configuration; do not diagnose missing HTTP session cookies as a database failure. OPcache in `prod` does not validate
file timestamps, so use `dev` for bind-mounted live edits.

## Stop an environment you own

For the quick-start container, inspect its name and mounts before removing it:

```bash
docker inspect --format '{{.Name}} {{json .Mounts}}' app
docker stop app
docker rm app
```

For Compose, run `docker compose down` from that application's project. It preserves named volumes by default. Remove
test volumes only when you created them for that test and no longer need their data. Do not use `prune`, bulk removal,
or another project's Compose configuration to clean up this environment.

[Back to documentation](../README.md#documentation)
