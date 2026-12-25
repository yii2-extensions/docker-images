# The `apache` flavor

`ghcr.io/yii2-extensions/apache` runs Apache 2.4 (event MPM, HTTP/2, HTTPS) in front of PHP-FPM, both under
`supervisord`, and serves the application from `/var/www/app/web`, or from the directories that `APP_BASE_DIR` and
`APP_PUBLIC_DIR` name (see the [application directory](configuration.md#application-directory)).

## Quick start

From the root of an application with `composer.json` and `web/index.php`, run the `dev` variant; for an entry script in
`public/`, see [Match the document root](installation.md#match-the-document-root). On Linux, pass your own user so the
files the container creates (`vendor/`, `runtime/`, `web/assets/`) belong to you:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 -v "$PWD":/var/www/app \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

The application answers on `http://localhost:8080` and, with a generated self-signed certificate, on
`https://localhost:8443`. Composer installs the dependencies at startup when `vendor/` is missing, as the container
user, so the project directory must be writable by it. Without `--user` the stack runs as `www-data` (UID 33), which can
suit Docker Desktop. A named volume must also have suitable ownership; mounting one does not grant UID 33 write access
automatically. On runtimes that keep ports below 1024 privileged (Kubernetes, `--network host`), set
`APACHE_HTTP_PORT=8080` and `APACHE_HTTPS_PORT=8443` and map `-p 8080:8080 -p 8443:8443` instead.

With Docker Compose, save this as `compose.yaml` in the application root:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/apache:8.5-debian-dev
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    ports:
      - "127.0.0.1:8080:80"
      - "127.0.0.1:8443:443"
    volumes:
      - .:/var/www/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"
      FAIL_ON_COMPOSER_ERROR: "true"
```

```bash
export APP_UID="$(id -u)" APP_GID="$(id -g)"
docker compose up -d
docker compose logs app
curl --fail http://127.0.0.1:8080/health
```

`YII_ENV` and `YII_DEBUG` are available to PHP, but your application entry scripts must read them; setting container
variables does not override constants already defined by the application. The health endpoint checks the stack, so also
request an application route. [Usage examples](examples.md) cover CLI commands and cleanup.

## Your own certificate

To use your own certificate, mount it and point the entrypoint at it:

```bash
docker run -d -p 80:80 -p 443:443 \
    -v /path/to/certs:/run/certs:ro \
    -e SSL_AUTO_GENERATE=false \
    -e SSL_CERT_FILE=/run/certs/fullchain.pem \
    -e SSL_KEY_FILE=/run/certs/privkey.pem \
    -e APACHE_SSL_REDIRECT=true \
    my-app
```

## Apache and HTTPS

These variables configure Apache, in the `apache` flavor only.

| Variable                       | Default               | Description                                                                                                                      |
| ------------------------------ | --------------------- | -------------------------------------------------------------------------------------------------------------------------------- |
| `APACHE_HTTP_PORT`             | `80`                  | HTTP port; the healthcheck uses it.                                                                                              |
| `APACHE_HTTPS_PORT`            | `443`                 | HTTPS listener and virtual host port.                                                                                            |
| `APACHE_SSL_ENABLED`           | `true`                | `true` serves HTTPS with HTTP/2 on `APACHE_HTTPS_PORT`. `false` serves HTTP only and does not open `APACHE_HTTPS_PORT`.          |
| `APACHE_SSL_REDIRECT`          | `false`               | `true` redirects HTTP to HTTPS with status 301 (see below).                                                                      |
| `SSL_AUTO_GENERATE`            | `true`                | `true` generates a self-signed certificate (RSA 2048, valid 365 days) when the files are missing.                                |
| `SSL_DIR`                      | `/etc/apache2/ssl`    | Searched for mounted certificates and `openssl.conf`.                                                                            |
| `SSL_CERT_FILE`                | `${SSL_DIR}/cert.pem` | Certificate file.                                                                                                                |
| `SSL_KEY_FILE`                 | `${SSL_DIR}/key.pem`  | Private key file.                                                                                                                |
| `SSL_CHAIN_FILE`               | empty                 | Optional chain file. A path that does not exist is ignored with a warning.                                                       |
| `APACHE_DISABLE_OCSP_STAPLING` | `false`               | `true` disables OCSP stapling.                                                                                                   |
| `APACHE_DOCUMENT_ROOT`         | `/var/www/app/web`    | Document root; any other value wins over `APP_PUBLIC_DIR` (see [Application directory](configuration.md#application-directory)). |
| `APACHE_STATIC_CACHE_MAX_AGE`  | `31536000`            | Seconds browsers may cache images, CSS, JavaScript and fonts without asking; `0` makes them revalidate on every use.             |
| `APACHE_ACCESS_LOG`            | `/proc/self/fd/1`     | Access log destination (JSON lines).                                                                                             |
| `APACHE_ERROR_LOG_FILE`        | `/proc/self/fd/2`     | Error log destination.                                                                                                           |
| `APACHE_ARGUMENTS`             | empty                 | Extra arguments for `apache2ctl`; the entrypoint appends its own `-D` defines.                                                   |

`APACHE_DOCUMENT_ROOT` selects the served directory only; it does not relocate the application root `APP_BASE_DIR` used
by startup, Composer or migrations, nor the `assets` directory under `APP_PUBLIC_DIR`. The sensitive-directory rule
covers source directories at `APP_BASE_DIR` and one level below it, excluding the document root subtree. If you serve
application files from another root or add aliases, configure access restrictions for those paths explicitly.

The default configuration preserves application cookie attributes, error response bodies and dynamic JSON cache policy.
The default CSP upgrades insecure resources on HTTPS responses only; an application-supplied CSP takes precedence.

Paths that are neither a file nor a directory reach the entry script `index.php`, unless the application's own
`.htaccess` in the document root has rewrite rules, which replace these. `RewriteOptions Inherit` in that file runs the
image's rules after the file's own: a front-controller rule in the file then answers a routed path first, so the
redirect below never runs for it, and an application that keeps such a rule and wants the redirect writes its own before
it. A `GET` or `HEAD` request for such a path that ends in a slash is redirected with status 301 to the same URL path
without the slash, the query string kept; other methods reach the application as sent, body included. A path after the
name of a PHP file, such as `/index.php/site/about` (Yii's URLs with `showScriptName`), runs that file with the rest as
`PATH_INFO`; a file that is not PHP is never run, whatever follows its name.

Static files get explicit cache lifetimes by type, wherever they are in the document root. Images (JPEG, GIF, PNG, WebP,
SVG, icons), CSS, JavaScript (`.js` and `.mjs`) and fonts (TTF, OTF, WOFF, WOFF2, EOT) get `Cache-Control: max-age` and
`Expires` for `APACHE_STATIC_CACHE_MAX_AGE` seconds, one year by default: browsers reuse them without asking until then,
which suits file names that change with their content. HTML pages get `max-age=0`. Other types, such as JSON, source
maps, web manifests, AVIF images and video, get no lifetime, so browsers apply their own heuristics.

Set `APACHE_STATIC_CACHE_MAX_AGE=0` when changed files keep their names, as an application's own stylesheets and images
usually do. Yii's published assets are treated the same: the hash directory under `assets/` follows the source directory
and its modification time, which editing a file in place does not change, unless the asset manager appends timestamps to
the URLs (`appendTimestamp`). With `0`, these types get `max-age=0`, as HTML pages do, so browsers ask again at every
use with `If-None-Match` and `If-Modified-Since`, and receive a changed file at once. Apache answers `304 Not Modified`
without a body while the file is unchanged, also for the types it compresses (CSS, JavaScript, SVG): the `ETag` of a
compressed answer ends in `-br` or `-gzip`, and Apache matches it when the request accepts that encoding. To do so it
removes that ending from `If-None-Match` before the request is handled, for PHP as well, so a validator the application
sets on a compressed answer (Yii's `HttpCache`) matches too; an application whose own `ETag` ends in `-br"` or `-gzip"`
on an answer that is not compressed receives it without that ending and answers in full. An unset or empty value takes
the default, also when the variable is removed from the container environment; the entrypoint stops with an error and a
remedy when it is not a whole number of seconds from `0` to `2147483647`, the largest Apache reads.

JSON access logs keep their field names and numeric types. Valid UTF-8 is preserved; bytes outside valid UTF-8 sequences
are represented as `\u00HH`, one code point per original byte. Literal backslashes remain literal. Encoding runs inside
Apache without a logging subprocess, using the selected access-log destination and Apache's normal write-error
reporting. The default unbuffered writer serializes whole records across workers.

When HTTPS is enabled but no certificate is usable (files missing and `SSL_AUTO_GENERATE=false`, or generation failed),
the container starts HTTP only and logs a warning.

With `APACHE_SSL_REDIRECT=true`, requests for `localhost` are redirected to `https://localhost:8443`, matching a
`8443:443` port mapping; requests for any other host name are redirected to port 443. With another `APACHE_HTTPS_PORT`,
every host is redirected to that port. The internal `/__health` endpoint is never redirected.

OCSP stapling is enabled only for certificates you provide: when `SSL_AUTO_GENERATE` is not `true` and
`APACHE_DISABLE_OCSP_STAPLING` is not `true`.

### MPM event

| Variable                             | Default |
| ------------------------------------ | ------- |
| `APACHE_ASYNC_REQUEST_WORKER_FACTOR` | `2`     |
| `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT`   | `4`     |
| `APACHE_LISTEN_BACKLOG`              | `511`   |
| `APACHE_MAX_CONNECTIONS_PER_CHILD`   | `5000`  |
| `APACHE_MAX_REQUEST_WORKERS`         | `800`   |
| `APACHE_MAX_SPARE_THREADS`           | `100`   |
| `APACHE_MIN_SPARE_THREADS`           | `25`    |
| `APACHE_SERVER_LIMIT`                | `32`    |
| `APACHE_START_SERVERS`               | `4`     |
| `APACHE_THREAD_LIMIT`                | `64`    |
| `APACHE_THREADS_PER_CHILD`           | `25`    |

Each variable maps to the [MPM directive](https://httpd.apache.org/docs/2.4/mod/mpm_common.html) of the same name.
`APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` is the time the requests in flight get when the container stops (see
[Stopping](stopping.md#stopping)). Its default was `10` while the container stopped Apache with `SIGTERM`, which never
used it.

## Health endpoints

These endpoints are served by Apache, in the `apache` flavor only. The health script is part of the image and runs
through Apache and PHP-FPM. Application rewrite rules and `.htaccess` files do not apply to it, nothing is written to
the application directory, and served health requests are not written to the access log.

| Variable                 | Default    | Description                                                                  |
| ------------------------ | ---------- | ---------------------------------------------------------------------------- |
| `ENABLE_HEALTH_ENDPOINT` | `true`     | `false` disables the public endpoint; the path then reaches the application. |
| `HEALTHCHECK_PATH`       | `/health`  | Public endpoint path, answered with and without a trailing slash.            |
| `SERVICE_NAME`           | `yii2-app` | `service` field of the response.                                             |
| `APP_VERSION`            | `unknown`  | `version` field of the response.                                             |

Non-empty endpoint values are literal absolute URL paths. Whitespace, quotes, backslashes, queries and fragments are
rejected at startup. FPM status and ping paths must also use the characters accepted by PHP-FPM. An empty
`HEALTHCHECK_PATH` uses `/health`.

The response is a JSON document with the fields `status` (`healthy`), `timestamp`, `service`, `version`, `environment`
(`YII_ENV`), `php_version` and `checks` (whether `pdo`, `intl` and `opcache` are loaded).

The path `/__health` is reserved. It is always enabled, answers loopback requests only and backs the `healthcheck`
command that the Docker `HEALTHCHECK` runs, so the container turns unhealthy when Apache or PHP-FPM stops answering. It
does not depend on `ENABLE_HEALTH_ENDPOINT` or `APACHE_SSL_REDIRECT`, nor on the application directory.

The timing of the `HEALTHCHECK` is the same in every flavor; see [Health checks](stopping.md#health-checks).

## PHP-FPM

Apache passes PHP requests to PHP-FPM over a socket in `/run/yii2/php`. The pool is the one of the `fpm` flavor, with
the same variables and defaults: see the [PHP-FPM pool](fpm.md#php-fpm-pool) and the
[PHP settings](php.md#php-settings). With `ENABLE_FPM_STATUS=true` Apache serves the
[status and ping pages](fpm.md#php-fpm-status) of PHP-FPM to loopback only; query them from inside the container:

```bash
docker exec app curl -s 'http://127.0.0.1/fpm-status?full'
```

## Stopping

`docker stop` stops Apache gracefully, then PHP-FPM, within the default 10-second grace period; see
[Stopping](stopping.md#apache) for the sequence and for longer grace periods.

[Back to documentation](../README.md#documentation)
