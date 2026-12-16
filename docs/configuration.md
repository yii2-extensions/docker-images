# Configuration reference

Every setting is an environment variable read when the container starts. The default is the value set by the image or,
when the image does not set the variable, the value the entrypoint falls back to.

The five flavors share the entrypoint and read the variables that concern them:

| Sections                                                                                 | `apache` | `fpm` | `cli` | `road-runner` | `frankenphp` |
| ---------------------------------------------------------------------------------------- | -------- | ----- | ----- | ------------- | ------------ |
| Application directory, Entrypoint, Service wait, Composer, Yii migrations, Startup hooks | yes      | yes   | yes   | yes           | yes          |
| Apache and HTTPS, MPM event, Health endpoints                                            | yes      |       |       |               |              |
| PHP-FPM health check                                                                     |          | yes   |       |               |              |
| RoadRunner                                                                               |          |       |       | yes           |              |
| FrankenPHP                                                                               |          |       |       |               | yes          |
| PHP-FPM status, PHP-FPM pool                                                             | yes      | yes   |       |               |              |
| PHP                                                                                      | yes      | yes   |       |               | most         |
| Stopping                                                                                 | yes      | yes   | yes   | yes           | yes          |
| Xdebug (`dev`)                                                                           | yes      | yes   | yes   | yes           | yes          |

## Startup sequence

The entrypoint runs these steps in order and then starts the command.

1. Prints a banner with the flavor, variant, PHP version, user, `YII_ENV` and `YII_DEBUG` (`not set` when unset or
   empty).
2. Checks the [application directory](#application-directory), creates the runtime state in `/run/yii2` (`apache`,
   `fpm`) and the application directories, configures Apache (`apache`), checks the PHP-FPM settings (`fpm`) or the
   RoadRunner settings and chooses the RoadRunner configuration file (`road-runner`) or the FrankenPHP settings and
   Caddyfile (`frankenphp`), fixes permissions (root).
3. Waits for the configured services, when enabled.
4. Runs `composer install`, unless skipped.
5. Runs the Yii migrations, when enabled.
6. Runs the [startup hooks](#startup-hooks) of a derived image, when it adds any.
7. Starts the image's own process, `supervisord` with Apache and PHP-FPM (`apache`), PHP-FPM (`fpm`), RoadRunner under
   `tini` (`road-runner`) or FrankenPHP under `tini` (`frankenphp`), or, when a command is given, runs that command
   instead (under `tini` in `road-runner` and `frankenphp`). The `cli` flavor always has a command, `php -a` by default,
   and runs it under `tini` (see [Stopping](#stopping)).

Step 2 creates `runtime` under `APP_BASE_DIR`, `assets` under its `APP_PUBLIC_DIR` (`runtime` and `web/assets` under
`/var/www/app` with the defaults) and the directories of `CUSTOM_DIRECTORIES`, and writes the Apache ports and defines
for HTTPS, the health endpoint and the PHP-FPM status. As root it also creates the `www-data` home directories and
assigns `runtime` and the `assets` directory to `www-data`, skipping any path that is or passes through a symbolic link;
as any other user it creates what it can and logs the remedy for what it cannot write. Apache configuration lives under
`/etc/apache2` and is static: the entrypoint only selects which sections apply through Apache defines, it never rewrites
configuration files.

## Users and privileges

The stack runs as the container user: `www-data` by default, any UID:GID with `--user` (no passwd entry needed), or root
with `--user root`, where Apache and PHP-FPM drop their workers to `www-data`, RoadRunner and its workers and FrankenPHP
run as `www-data`, and a `cli` command runs as root. `supervisord` cannot assign programs to another user unless it is
root, so custom programs in `/etc/supervisor/conf.d` of the `apache` flavor only keep `user=` lines in root mode.

| Path                   | Content                                                                        | Flavors         |
| ---------------------- | ------------------------------------------------------------------------------ | --------------- |
| `/run/yii2/apache`     | `runtime.env` (defines, ports, certificate paths), pid file, locks, SSL caches | `apache`        |
| `/run/yii2/php`        | PHP-FPM socket                                                                 | `apache`        |
| `/run/yii2/supervisor` | `supervisord` pid file and control socket                                      | `apache`        |
| `/run/yii2/ssl`        | Generated self-signed certificate and key                                      | `apache`        |
| `/run/yii2/sessions`   | PHP sessions (`PHP_SESSION_PATH`)                                              | every server    |
| `/run/yii2/tmp`        | PHP upload and temporary files                                                 | `apache`, `fpm` |
| `/run/yii2/home/<uid>` | Home of one user for `composer`, `npm` and `npx` (see below)                   | every flavor    |

The entrypoint creates the directories of its flavor at every start for the running user; in root mode they belong to
root, except `sessions` and `tmp`, which belong to `www-data`, and `home`, which every user can add its own directory
to. The private homes are created on first use (see below). Apart from them and the sessions of `road-runner` and
`frankenphp`, the `cli`, `road-runner` and `frankenphp` flavors keep no state there: the command line uses `/tmp`,
RoadRunner talks to its workers through pipes, and FrankenPHP keeps Caddy's state and PHP's temporary files in `/tmp`.
`/etc/apache2/envvars` sources `runtime.env` only when the calling user owns it, so run `docker exec` as the container
user (the default) to get the same Apache configuration. In root mode nothing that root sources, executes or loads as
configuration is writable by `www-data`; in the non-root modes no process can become root.

In the `apache` flavor `supervisord` logs one `CRIT` line at startup,
`Server 'unix_http_server' running without any HTTP authentication checking`: its control socket,
`/run/yii2/supervisor/supervisor.sock`, is private to the container user (mode 0700), so it needs none.

`composer`, and in `dev` `npm` and `npx`, run through a small wrapper. A user that cannot write its home, which is every
user but root (`www-data` has `/var/www`, owned by root, and a UID without an account in the image has `/`), gets the
private home `/run/yii2/home/<uid>`, created with mode 0700, for npm's cache and configuration; the wrapper refuses one
that belongs to another user. When that user cannot write `COMPOSER_HOME` either (any UID but `www-data`), the Composer
home and its cache move there too. Root and `www-data` keep `/var/www/.composer`, and an explicit writable `HOME` or
`COMPOSER_HOME` wins. The same applies under the entrypoint, in a hook and in `docker exec`, so
`composer config --global` and `npm config set` work for every user. The home lasts as long as the container; with a
read-only `/run/yii2` the tools keep the home they have.

A read-only root filesystem works with tmpfs mounts for the runtime state and the temporary directory, plus writable
application directories when the application is part of the image (`/app/runtime` and `/app/public/assets` in the other
flavors):

```bash
docker run -d --read-only --tmpfs /run/yii2:mode=1777 --tmpfs /tmp:mode=1777 \
    --tmpfs /var/www/app/runtime:uid=33,gid=33 --tmpfs /var/www/app/web/assets:uid=33,gid=33 \
    -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 my-app
```

Ports 80 and 443 of the `apache` flavor can be bound by a non-root user under `docker run` (Docker sets
`net.ipv4.ip_unprivileged_port_start=0`). Kubernetes and `--network host` usually keep the 1024 limit: set
`APACHE_HTTP_PORT=8080` and `APACHE_HTTPS_PORT=8443` and map or expose those ports. The entrypoint stops with this
remedy when a configured port is privileged for the running user. PHP-FPM of the `fpm` flavor listens on port 9000 on
every address of the container, for the web server on the same network; never publish that port. RoadRunner of the
`road-runner` flavor serves HTTP on `ROADRUNNER_HTTP_ADDRESS` (port 8080 on every address by default) and its status
plugin on loopback port 2114. FrankenPHP of the `frankenphp` flavor serves HTTP on `FRANKENPHP_HTTP_PORT` (8080) on
every address, its admin API nowhere by default.

The `frankenphp` flavor runs as any user with no capability and with `no-new-privileges`
(`--cap-drop ALL --security-opt no-new-privileges`), because the image removes the file capability that upstream gives
the FrankenPHP binary to bind ports below 1024; with a read-only root filesystem it needs `--tmpfs /tmp` and
`--tmpfs /run/yii2:mode=1777` (the PHP sessions), as the other servers do. Root mode needs the capabilities that let
root hand FrankenPHP to `www-data`.

## Application directory

| Variable         | Default                                           | Description                                                                                  |
| ---------------- | ------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `APP_BASE_DIR`   | `/var/www/app` (`apache`), `/app` (other flavors) | Absolute path of the application; the startup directories, Composer and migrations use it.   |
| `APP_PUBLIC_DIR` | `web` (`apache`), `public` (other flavors)        | Public directory relative to `APP_BASE_DIR`: the document root, with `assets` and `uploads`. |

The `fpm`, `cli`, `road-runner` and `frankenphp` flavors default to `/app` and `public/`, as the Yii 22.0 basic template
and the runtime layers of the starter have it, with `WORKDIR /app`; the web server in front of `fpm` serves
`APP_PUBLIC_DIR` and must see the application at the same path, and the RoadRunner configuration and the Caddyfile of
the image serve it and run its `index.php`. In the `apache` flavor the defaults are the paths of the earlier releases: a
container that sets neither variable behaves as before. To mount the application at `/app` with a `public/` directory in
the `apache` flavor, on an unprivileged HTTP port without HTTPS:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:8080 \
    -e APP_BASE_DIR=/app -e APP_PUBLIC_DIR=public -e APACHE_HTTP_PORT=8080 -e APACHE_SSL_ENABLED=false \
    -w /app -v "$PWD":/app ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

- **Document root.** `APACHE_DOCUMENT_ROOT` stays supported and wins whenever it is set to a value other than its image
  default `/var/www/app/web`; otherwise the document root is `APP_PUBLIC_DIR` under `APP_BASE_DIR`. A container cannot
  tell an explicit `/var/www/app/web` from the image default, so with exactly that value the two variables decide, which
  gives the same directory unless they are changed too. The `assets` and `uploads` directories always follow
  `APP_PUBLIC_DIR`, also when `APACHE_DOCUMENT_ROOT` points elsewhere, as they followed `web/` before; prefer
  `APP_PUBLIC_DIR` for a public directory inside the application.
- **Working directory.** The `apache` image keeps `WORKDIR /var/www/app` (`/app` in the other flavors), and the
  entrypoint does not change directory. Set the working directory to `APP_BASE_DIR` too when you move it (`-w /app`,
  Compose `working_dir: /app`), so that commands such as `./yii migrate` given to `docker run`, `docker exec` or Compose
  start in the application.
- **Accepted values.** An unset or empty variable takes its default, also when it is removed from the container
  environment (`-e APP_BASE_DIR` while it is unset on the host); trailing slashes are ignored. The entrypoint stops with
  an error and a remedy when `APP_BASE_DIR` is not an absolute path, is `/`, or has `.` or `..` segments; when
  `APP_PUBLIC_DIR` is an absolute path or has `.` or `..` segments, which could lead outside the application (in the
  `apache` flavor, serve such a directory with `APACHE_DOCUMENT_ROOT` instead); and when either has a character other
  than letters, digits, dots, underscores, hyphens and slashes. The values reach Apache directives, where `*`, `?` and
  `[` are wildcards and spaces split arguments, and supervisord commands, so other characters are refused rather than
  escaped, in every flavor.
- **Elsewhere.** The protection of the application's source directories (see [Apache and HTTPS](#apache-and-https))
  follows `APP_BASE_DIR`. The health check does not depend on these paths: its script is part of the image. Programs
  added to `/etc/supervisor/conf.d` can use `%(ENV_APP_BASE_DIR)s`, as the queue worker examples in `queue.conf` do.

## Entrypoint

| Variable             | Default      | Description                                                                                          |
| -------------------- | ------------ | ---------------------------------------------------------------------------------------------------- |
| `DEBUG_ENTRYPOINT`   | `false`      | `true` prints debug messages from the entrypoint.                                                    |
| `CUSTOM_DIRECTORIES` | empty        | Comma-separated list of extra directories to create and assign to `www-data` at startup (root only). |
| `BUILD_TYPE`         | variant      | Set by the image to `prod` or `dev`. Selects the Composer defaults below; do not override it.        |
| `SERVICE_TYPE`       | `apache-fpm` | Set by the `apache` image. Apache is configured only for `apache-fpm`; do not override it.           |
| `YII_ENV`            | empty        | Shown in the banner and the health response. `test` enables the service wait and skips migrations.   |
| `YII_DEBUG`          | empty        | Shown in the banner.                                                                                 |

## Service wait

The entrypoint opens a TCP connection to every configured host until it succeeds or the timeout expires.

| Variable                  | Default | Description                                                                             |
| ------------------------- | ------- | --------------------------------------------------------------------------------------- |
| `WAIT_FOR_SERVICES`       | `false` | `true` enables the wait. It is also enabled when `YII_ENV=test`.                        |
| `SKIP_DB_WAIT`            | `false` | `true` disables the wait in every case.                                                 |
| `SERVICE_WAIT_TIMEOUT`    | `30`    | Seconds to wait for each service.                                                       |
| `FAIL_ON_SERVICE_TIMEOUT` | `false` | `true` exits with status 1 when a service is not reachable; `false` logs and continues. |

Only services whose host variable is set are checked.

| Host variable     | Port variable     | Default port |
| ----------------- | ----------------- | ------------ |
| `DB_MYSQL_HOST`   | `DB_MYSQL_PORT`   | `3306`       |
| `DB_PGSQL_HOST`   | `DB_PGSQL_PORT`   | `5432`       |
| `DB_REDIS_HOST`   | `DB_REDIS_PORT`   | `6379`       |
| `DB_MONGODB_HOST` | `DB_MONGODB_PORT` | `27017`      |
| `DB_MSSQL_HOST`   | `DB_MSSQL_PORT`   | `1433`       |
| `DB_ORACLE_HOST`  | `DB_ORACLE_PORT`  | `1521`       |

## Composer

`composer install` runs in `APP_BASE_DIR` as `www-data` (or as the current user when not root), only when
`composer.json` exists, with `--no-interaction --no-progress --optimize-autoloader --prefer-dist`. `--no-dev` is added
when `YII_ENV=prod` or `BUILD_TYPE=prod`.

The `cli` flavor skips it by default in every variant: its command is your own, often Composer itself or a CI step that
installs with its own flags, and a worker that starts beside a web service must not install into the same `vendor/` at
the same time. Set `SKIP_COMPOSER_INSTALL=false` to install before the command. The `road-runner` flavor follows the
`apache` and `fpm` flavors: it installs in `dev` and skips in `prod`.

| Variable                 | Default                                        | Description                                                                                                  |
| ------------------------ | ---------------------------------------------- | ------------------------------------------------------------------------------------------------------------ |
| `SKIP_COMPOSER_INSTALL`  | `true` for `prod` and `cli`, `false` otherwise | `true` skips the install. An explicit value always wins over the default.                                    |
| `FORCE_COMPOSER_INSTALL` | `false`                                        | `true` installs even when `vendor/` already exists.                                                          |
| `FIX_PERMS`              | `true`                                         | As root, `true` runs `chown -R www-data:www-data` and `chmod -R g+rwX` on `APP_BASE_DIR` before the install. |
| `FAIL_ON_COMPOSER_ERROR` | `false`                                        | `true` exits with status 1 when the install fails; `false` logs and continues.                               |
| `COMPOSER_HOME`          | `/var/www/.composer`                           | Set by the image; a user that cannot write it gets a [private one](#users-and-privileges).                   |

`FIX_PERMS` acts only when the install runs (not skipped, `composer.json` present, no `vendor/` unless
`FORCE_COMPOSER_INSTALL=true`), as in v1: it gives `www-data` write access for Composer and leaves the application alone
otherwise, so the `prod` default never makes the code writable by the web server. In root mode the entrypoint always
hands `runtime/` and the `assets/` directory of `APP_PUBLIC_DIR` to `www-data` when they exist.

## Yii migrations

| Variable                  | Default | Description                                                                                          |
| ------------------------- | ------- | ---------------------------------------------------------------------------------------------------- |
| `YII_RUN_MIGRATIONS`      | `false` | `true` runs `php yii migrate --interactive=0` in `APP_BASE_DIR`. Skipped without `yii` or in `test`. |
| `FAIL_ON_MIGRATION_ERROR` | `true`  | `true` exits with status 1 when a migration fails; `false` logs and continues.                       |

Migrations run as the application user: the selected non-root UID, or `www-data` in root mode.

## Startup hooks

A derived image can run its own preparation at every start by adding shell scripts to `/etc/entrypoint.d`. The image
ships that directory empty, so an image without hooks starts exactly as before.

```dockerfile
FROM ghcr.io/yii2-extensions/apache:8.5-debian-prod

COPY --chmod=0755 docker/entrypoint.d/ /etc/entrypoint.d/
```

```bash
#!/bin/bash
# docker/entrypoint.d/20-cache.sh: flush the application cache when the stack starts, not for one-off commands
set -euo pipefail

if [[ $# -gt 0 ]]; then
    exit 0
fi
php "${APP_BASE_DIR}/yii" cache/flush-all --interactive=0
```

- **Which and in which order.** Every file named `*.sh` directly in `/etc/entrypoint.d`, in version order of the names
  (`9-a.sh` runs before `10-b.sh`); other files, an extensionless `10-setup` for example, are ignored. Symbolic links
  are followed: `/etc/entrypoint.d` may link to another directory and a hook to its file. Each name is resolved once,
  and the file it resolves to is what is checked and run, so a link changed afterwards cannot redirect it.
- **When.** After the image's own startup steps (application directories, Apache configuration, service wait, Composer,
  migrations) and before `supervisord`, PHP-FPM, RoadRunner or the command starts. Hooks also run for a one-off command
  such as `docker run IMAGE php -v` or `./yii migrate`, as those steps do; the command is passed to each hook as its
  arguments (none when the stack of the `apache`, `fpm` or `road-runner` flavor starts), so a hook can skip work for
  one-off commands. In the `cli` flavor there is always a command, `php -a` when none is given.
- **How.** Each hook is executed, not sourced: `bash <hook> [command...]` in its own process, with the exported
  container environment (including `APP_BASE_DIR` and `APP_PUBLIC_DIR`) and the container's working directory. It cannot
  change the entrypoint or set variables for Apache and PHP-FPM; use `ENV` in the derived image or the container
  environment for those. Its standard output goes to standard error, with the entrypoint log, so the output of a one-off
  command stays its own. A hook that exits with a non-zero status stops the container with status 1, and the log names
  the hook.
- **As which user.** As the container user, like the rest of the stack: `www-data` by default, the UID given with
  `--user`, or root with `--user root`. In every mode a hook must be readable by that user.
- **Root mode.** Hooks run as root, before Apache and PHP-FPM drop their workers to `www-data`, so the entrypoint checks
  two things and stops with a remedy when either fails. The directory `/etc/entrypoint.d` resolves to, and every
  directory above it, must belong to root and must not be writable by group or others: nobody else may add, remove or
  relink a hook. The file each hook resolves to, and every directory above it, must pass the same check. Files and
  directories created by a Dockerfile `COPY` belong to root, and `--chmod=0755` removes a group write bit that a host
  umask may have left; a hook directory bind-mounted from a host user is refused, even when its hooks link to files of
  root, and so is a hook that links to a file another user can change. The non-root modes check nothing: a hook there
  runs with the rights the container user has anyway.

## Apache and HTTPS

These variables configure Apache, in the `apache` flavor only.

| Variable                       | Default               | Description                                                                                                             |
| ------------------------------ | --------------------- | ----------------------------------------------------------------------------------------------------------------------- |
| `APACHE_HTTP_PORT`             | `80`                  | HTTP port; the healthcheck uses it.                                                                                     |
| `APACHE_HTTPS_PORT`            | `443`                 | HTTPS listener and virtual host port.                                                                                   |
| `APACHE_SSL_ENABLED`           | `true`                | `true` serves HTTPS with HTTP/2 on `APACHE_HTTPS_PORT`. `false` serves HTTP only and does not open `APACHE_HTTPS_PORT`. |
| `APACHE_SSL_REDIRECT`          | `false`               | `true` redirects HTTP to HTTPS with status 301 (see below).                                                             |
| `SSL_AUTO_GENERATE`            | `true`                | `true` generates a self-signed certificate (RSA 2048, valid 365 days) when the files are missing.                       |
| `SSL_DIR`                      | `/etc/apache2/ssl`    | Searched for mounted certificates and `openssl.conf`.                                                                   |
| `SSL_CERT_FILE`                | `${SSL_DIR}/cert.pem` | Certificate file.                                                                                                       |
| `SSL_KEY_FILE`                 | `${SSL_DIR}/key.pem`  | Private key file.                                                                                                       |
| `SSL_CHAIN_FILE`               | empty                 | Optional chain file. A path that does not exist is ignored with a warning.                                              |
| `APACHE_DISABLE_OCSP_STAPLING` | `false`               | `true` disables OCSP stapling.                                                                                          |
| `APACHE_DOCUMENT_ROOT`         | `/var/www/app/web`    | Document root; any other value wins over `APP_PUBLIC_DIR` (see [Application directory](#application-directory)).        |
| `APACHE_STATIC_CACHE_MAX_AGE`  | `31536000`            | Seconds browsers may cache images, CSS, JavaScript and fonts without asking; `0` makes them revalidate on every use.    |
| `APACHE_ACCESS_LOG`            | `/proc/self/fd/1`     | Access log destination (JSON lines).                                                                                    |
| `APACHE_ERROR_LOG_FILE`        | `/proc/self/fd/2`     | Error log destination.                                                                                                  |
| `APACHE_ARGUMENTS`             | empty                 | Extra arguments for `apache2ctl`; the entrypoint appends its own `-D` defines.                                          |

`APACHE_DOCUMENT_ROOT` selects the served directory only; it does not relocate the application root `APP_BASE_DIR` used
by startup, Composer or migrations, nor the `assets` and `uploads` directories under `APP_PUBLIC_DIR`. The
sensitive-directory rule covers source directories at `APP_BASE_DIR` and one level below it, excluding the document root
subtree. If you serve application files from another root or add aliases, configure access restrictions for those paths
explicitly.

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
[Stopping](#stopping)). Its default was `10` while the container stopped Apache with `SIGTERM`, which never used it.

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

The `HEALTHCHECK` probes every 30 seconds with a 5-second timeout and reports unhealthy after 3 failures in a row.
During the first 40 seconds (the start period) failures do not count and it probes every second (the start interval), so
Docker reports the container healthy about a second after it answers. The start interval needs Docker Engine 25 or
newer; older engines ignore it and probe first after 30 seconds. A Compose `healthcheck:` entry overrides these values
one by one and keeps the probe when it sets no `test`.

## PHP-FPM health check

The `fpm` flavor has no HTTP endpoint of its own. Its `healthcheck` command, which the Docker `HEALTHCHECK` runs with
the timing above, asks PHP-FPM for its ping page over FastCGI on `127.0.0.1:9000`, as the web server in front of it
talks to it, and fails unless a worker answers `pong` within three seconds: PHP-FPM accepts connections and a worker is
free to serve a request. It is a small PHP script run without `php.ini`, so it needs no extra package and neither the
variant's settings nor the application affect it.

| Variable            | Default     | Description                                                                                                            |
| ------------------- | ----------- | ---------------------------------------------------------------------------------------------------------------------- |
| `PHP_FPM_PING_PATH` | `/fpm-ping` | Ping page the health check asks for: an absolute path of the characters PHP-FPM accepts, at most 1024 characters long. |

The entrypoint stops with a remedy when `PHP_FPM_PING_PATH` is empty or not such a path, because the health check
depends on it (the length bound keeps the health check's FastCGI request, which names the path three times, well within
one record). Its default is an image variable, which the health check reads too, so a variable removed from the
container environment (`-e PHP_FPM_PING_PATH` while it is unset on the host) is empty and stops the start. The `cli`
flavor has no `HEALTHCHECK`: a command has nothing to probe.

## RoadRunner

The `road-runner` flavor runs [RoadRunner](https://roadrunner.dev/) (`rr serve`, release `3.4.0`, set by
`ROADRUNNER_VERSION` in `docker-bake.hcl` and named by the label `io.github.yii2-extensions.roadrunner.version`) in
`APP_BASE_DIR`, under `tini`. It answers HTTP itself and passes requests to PHP worker processes: PHP command line
processes that run the application's worker loop and serve request after request. The application provides that loop,
usually in its entry script, with the Composer packages `roadrunner/http` and a PSR-7 implementation such as
`nyholm/psr7`; they require the `sockets` extension, which every flavor loads in every variant.

| Variable                    | Default                | Description                                                                                                      |
| --------------------------- | ---------------------- | ---------------------------------------------------------------------------------------------------------------- |
| `ROADRUNNER_HTTP_ADDRESS`   | `0.0.0.0:8080`         | Address of the HTTP server (`http.address`).                                                                     |
| `ROADRUNNER_STATUS_ADDRESS` | `127.0.0.1:2114`       | Address of the status plugin (`status.address`), which the health check asks.                                    |
| `ROADRUNNER_RPC_ADDRESS`    | `tcp://127.0.0.1:6001` | Address of the RPC server (`rpc.listen`), which the workers, `rr reset` and `rr workers` use: `tcp://host:port`. |
| `ROADRUNNER_GRACE_PERIOD`   | `5`                    | Seconds RoadRunner's plugins get to stop (`endure.grace_period`); see [Stopping](#road-runner).                  |
| `ROADRUNNER_STOP_TIMEOUT`   | grace period plus `2`  | Seconds a stop may take before the requests still running are cut, `0` for none; see [Stopping](#road-runner).   |
| `ROADRUNNER_LOG_MODE`       | `production`           | Mode of RoadRunner's log (`logs.mode`): `production` (JSON lines), `development` (text), `raw`, `off` or `none`. |
| `ROADRUNNER_CONFIG`         | unset                  | Configuration file to use instead of `.rr.yaml` in `APP_BASE_DIR`; absolute, or relative to `APP_BASE_DIR`.      |
| `HEALTHCHECK_PATH`          | `/health?plugin=http`  | What the health check asks the status plugin for: an absolute path with an optional query.                       |

**Configuration file.** RoadRunner reads the file `ROADRUNNER_CONFIG` names, otherwise the application's `.rr.yaml` in
`APP_BASE_DIR`, otherwise the image's `/etc/rr.yaml`, and uses it as it is: the image passes nothing on the command line
but the file and the working directory (`APP_BASE_DIR`, where the relative paths of the file start). The image and the
file agree through the variables above and `APP_PUBLIC_DIR`, which RoadRunner expands in the file (`${VAR}`) and the
entrypoint always sets, restoring the default of one that is empty or removed from the container environment. The
image's file reads all of them; an application's own file should too. A file that sets its own values keeps them: the
server listens where the file says, and the container is unhealthy unless the file enables the status plugin on
`ROADRUNNER_STATUS_ADDRESS`. At every start the entrypoint logs which file it uses and the values of the variables it
expects the file to read, then a warning with the remedy that names those the file does not mention. A missing
`ROADRUNNER_CONFIG` file stops the container with a remedy, and so do an address that is not `host:port`, `[IPv6]:port`
or `:port`, the same address for HTTP and the status plugin, a grace period that is not a positive number of seconds, a
stop timeout that is not a number of seconds or is shorter than the grace period, and a `HEALTHCHECK_PATH` with other
characters than letters, digits and `/ _ . ~ -` (in its query also `= & , %`). `ROADRUNNER_STOP_TIMEOUT` is the image's,
not RoadRunner's: the file does not read it.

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
  middleware: [static, gzip]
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
as one plain `${VAR}`, as above. RoadRunner 3.4.0 also accepts `${VAR:-default}`, for a file that must work where the
variables are not set, but a string that combines `${A}` with `${B:-default}` expands to an empty string.

**Workers.** A worker's standard output is its protocol with RoadRunner: anything else PHP prints there, such as a
warning raised before the worker loop starts, ends the worker and, while RoadRunner starts, RoadRunner itself
(`validation failed on the message sent to STDOUT`). The workers read the PHP settings of the requests (see
[PHP](#php)), which the entrypoint adds for RoadRunner only, then `zz-road-runner.ini`, which turns `display_errors` off
in every variant: PHP logs each error on standard error (`PHP_LOG_ERRORS`, `PHP_ERROR_LOG`), and RoadRunner writes what
a worker prints there as `INFO` lines of the `server` logger. A command, `docker exec` included, keeps the command
line's settings. OPcache runs in the workers too (`opcache.enable_cli` is on in every variant). A worker that exits
while RoadRunner starts makes RoadRunner, and the container, exit with status 1; a worker that fails later is replaced,
and while none can start the health check fails. The workers keep the application in memory between requests, so code
changes need a restart of the container.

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

## FrankenPHP

The `frankenphp` flavor runs [FrankenPHP](https://frankenphp.dev/) (`frankenphp run`, release `1.14.1`, set by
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
  in a loop (see below).

| Variable                   | Default        | Description                                                                                                   |
| -------------------------- | -------------- | ------------------------------------------------------------------------------------------------------------- |
| `FRANKENPHP_HTTP_PORT`     | `8080`         | Port of the HTTP server, on every address of the container.                                                   |
| `FRANKENPHP_MODE`          | `classic`      | `classic` or `worker`.                                                                                        |
| `FRANKENPHP_WORKER_COUNT`  | twice the CPUs | Workers of the worker mode, each a thread that runs the entry script.                                         |
| `FRANKENPHP_MAX_REQUESTS`  | `0`            | Requests after which FrankenPHP restarts a PHP thread, a worker included; `0` never restarts one.             |
| `FRANKENPHP_ADMIN_ADDRESS` | `off`          | Caddy's admin API: `off`, a Unix socket (`unix//tmp/frankenphp-admin.sock`) or a loopback `host:port`.        |
| `FRANKENPHP_STOP_TIMEOUT`  | `7`            | Seconds a stop may take before the requests still running are cut, `0` for none; see [Stopping](#frankenphp). |
| `FRANKENPHP_CADDYFILE`     | unset          | Caddyfile to use instead of `Caddyfile` in `APP_BASE_DIR`; absolute, or relative to `APP_BASE_DIR`.           |
| `HEALTHCHECK_PATH`         | `/.healthz`    | Path the Caddyfile answers itself to the loopback address and the health check asks for.                      |

**Caddyfile.** FrankenPHP reads the file `FRANKENPHP_CADDYFILE` names, otherwise the application's `Caddyfile` in
`APP_BASE_DIR`, otherwise the image's `/etc/frankenphp/Caddyfile`, and uses it as it is: the image passes nothing on the
command line but the file, and FrankenPHP runs in `APP_BASE_DIR`, where the relative paths of the file start. The image
and the file agree through the variables above (`FRANKENPHP_CADDYFILE` and `FRANKENPHP_STOP_TIMEOUT` aside, which belong
to the image), `APP_BASE_DIR` and `APP_PUBLIC_DIR`, which Caddy expands in the file (`{$VAR}`) and the entrypoint always
sets, restoring the default of one that is empty or removed from the container environment: an empty
`FRANKENPHP_HTTP_PORT` would make Caddy listen on port 80. The image's file reads all of them; an application's own file
should too. A file that sets its own values keeps them, and the container is unhealthy unless the file answers
`HEALTHCHECK_PATH` on `FRANKENPHP_HTTP_PORT`. At every start the entrypoint logs which file it uses, the values of
`FRANKENPHP_HTTP_PORT` and `HEALTHCHECK_PATH`, and a warning with the remedy when the file does not read them; it logs
the mode and the bound of the stop. A missing `FRANKENPHP_CADDYFILE` file stops the container with a remedy, and so do a
port other than 1 to 65535, a mode other than `classic` and `worker`, a worker count that is not a positive number, a
restart count that is not a number, an admin address that is not `off`, `unix//` with an absolute path or a loopback
address on another port than the HTTP server (`localhost`, `127.x.x.x` or `[::1]`), a stop bound that is not a number of
seconds, and a `HEALTHCHECK_PATH` with a query, with other characters than letters, digits and `/ _ . ~ -`, or with a
`.` or `..` segment, which Caddy removes from the request path but not from the path the Caddyfile matches.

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

**What the image's Caddyfile serves.** A file of the public directory that exists is served as it is, compressed with
zstd, Brotli or gzip when the client accepts it; every other path goes to the entry script, `/index.php` without path
info (`/site/about` keeps its request URI, from which Yii reads the route), and a request for `/index.php/<path>` passes
`/<path>` as path info. It refuses with 403 the hidden files and directories (`.htaccess`, `.git`, `.env`), except
`/.well-known/`, and every PHP file but the entry script, also below `uploads/`, so only the entry script runs, as in
the other web flavors. Answers get `X-Content-Type-Options: nosniff`, `X-Frame-Options: SAMEORIGIN` and
`Referrer-Policy: strict-origin-when-cross-origin` unless the application sets them, and no `Server` header; PHP sends
no `X-Powered-By` (`PHP_EXPOSE=0`). It sets no Content-Security-Policy and no cache lifetime for static files, which
depend on the application. HTTP/2 without TLS (h2c) is answered to clients that use it with prior knowledge, as reverse
proxies can; there is no HTTP/3 without TLS.

**Worker mode.** A worker script boots the application once and then hands each request to it:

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

**PHP settings.** The requests read the PHP settings of every server (see [PHP](#php)), all `PHP_*` variables of that
section included, then `/usr/local/etc/php/server.d/zz-frankenphp.ini`, in the directory only FrankenPHP reads (the
entrypoint adds it to `PHP_INI_SCAN_DIR` for it), so a command given to `docker run` or `docker exec` keeps the command
line's settings. FrankenPHP writes the PHP errors it logs to Caddy's log, as JSON lines, also with the default
`PHP_ERROR_LOG`; PHP sessions are stored in `/run/yii2/sessions`. The file also turns the JIT off in every variant,
whatever the variant's file says: the server's threads share one JIT buffer, FrankenPHP 1.14.1 fixed a use-after-free in
its JIT support, and a Yii request spends its time waiting for databases more than running PHP code; `opcache.jit` in an
own `php_ini` global option of the Caddyfile turns it on again. It sets `imagick.set_single_thread=1`, as FrankenPHP
advises: ImageMagick's own OpenMP threads can conflict with FrankenPHP's. That is php-imagick's default too; the image
keeps it in place. Many concurrent Imagick operations ran without a failure with and without it, which does not prove
the conflict cannot happen. `max_execution_time` counts wall-clock time here, so it also ends a request that waits.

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

## Stopping

`docker stop`, `docker compose stop` and `docker compose down` send the image's `STOPSIGNAL` to the container's main
process, which differs by flavor.

### `apache`

The stop signal is `SIGTERM`, to `supervisord`, the container's main process. `supervisord` stops the programs one after
the other:

1. Apache with `SIGWINCH`, a graceful stop: it stops accepting connections and lets the requests in flight finish for up
   to `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` seconds (default `4`). `supervisord` kills Apache when that time is up, within
   about a second, if a request is still running.
2. PHP-FPM with `SIGQUIT`, a graceful stop: it has served those requests until then; with Apache gone, a worker still
   running a request that Apache gave up on gets one more second.

The container then exits with status 0, in every user mode. Without requests in flight a stop takes one to three
seconds, as in earlier releases. In the worst case, a request that does not end, it takes about six seconds, inside the
10-second grace period of `docker stop` and Compose. Earlier releases stopped Apache with `SIGTERM`, which ended the
requests in flight without an answer.

To give requests more time, raise `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` together with the grace period of the runtime,
keeping the grace period at least five seconds longer: for example `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT=25` with
`docker stop --time 30`, Compose `stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`. `0` lets
Apache wait until the runtime kills the container. Programs added to `/etc/supervisor/conf.d` with a higher `priority`
stop before Apache, one after the other, and each `stopwaitsecs` adds to the time a stop may take.

Stopping PHP-FPM alone while Apache serves, with `supervisorctl stop php-fpm` or `restart php-fpm`, keeps the grace of
earlier releases: a running request gets up to 10 seconds (`process_control_timeout`) before PHP-FPM terminates it. The
one-second limit applies only once Apache has exited.

A command given to `docker run` runs as the main process instead of `supervisord` and receives `SIGTERM` itself.

### `fpm`

The stop signal is `SIGQUIT`, to PHP-FPM, the container's main process: a graceful stop. Idle workers exit at once; a
worker running a request finishes it, for up to `PHP_FPM_PROCESS_CONTROL_TIMEOUT` seconds (default `5`), after which
PHP-FPM terminates it. The container then exits with status 0, in every user mode. Without requests in flight a stop
takes well under a second; in the worst case, a request that does not end, five to six seconds, inside the 10-second
grace period of `docker stop` and Compose.

| Variable                          | Default | Description                                                                     |
| --------------------------------- | ------- | ------------------------------------------------------------------------------- |
| `PHP_FPM_PROCESS_CONTROL_TIMEOUT` | `5`     | Seconds a request in flight gets on a stop (PHP-FPM `process_control_timeout`). |

To give requests more time, raise it together with the grace period of the runtime, keeping the grace period at least
three seconds longer, for example `PHP_FPM_PROCESS_CONTROL_TIMEOUT=25` with Compose `stop_grace_period: 30s`. The
entrypoint stops with a remedy when the value is not a number of seconds; removed from the container environment, it
takes the default of the pool file.

The web server in front of PHP-FPM stops on its own. `docker compose down` stops it first when it `depends_on` the
PHP-FPM service, so nginx, which also stops gracefully on `SIGQUIT`, lets its requests finish while PHP-FPM still serves
them. A command given to `docker run` runs as the main process instead of PHP-FPM and receives `SIGQUIT` itself.

### `cli`

The stop signal is `SIGTERM`. The command runs as a child of `tini`, the container's main process, which passes the
signal on to the command, reaps the processes the command leaves behind and exits with the command's status: `143` (128
plus the signal number) when the signal ended the command. A PHP command that installs no signal handler ends at once;
one that handles `SIGTERM`, such as yii2-queue's `queue/listen` with the `pcntl` extension that every variant loads,
finishes its current job and exits with its own status. Run as the main process without `tini`, a PHP command without a
handler would ignore `SIGTERM` until the runtime kills it at the end of its grace period. Give a worker whose jobs may
last longer than the grace period a longer one (`docker stop --time`, Compose `stop_grace_period`).

### `road-runner`

The stop signal is `SIGTERM`. RoadRunner runs under `tini`, the container's main process, which passes the signal on and
reaps the processes the workers leave behind (RoadRunner itself handles `SIGTERM` but does not reap orphaned processes);
between the two, the image's `yii2-roadrunner` script passes the signal on to RoadRunner and bounds the stop. RoadRunner
stops accepting connections, lets the requests in flight finish, stops its workers and exits with status 0, in every
user mode: without requests in flight a stop takes about one second, with a three-second request in flight about one
second more than the request.

RoadRunner does not end a running request when its grace period, `ROADRUNNER_GRACE_PERIOD` seconds (default `5`), is up:
the request still gets its whole answer, RoadRunner logs `context deadline exceeded` and exits with status 1 right after
the request. The grace period bounds the stop of RoadRunner's other plugins. The image bounds the stop instead: when
RoadRunner still runs `ROADRUNNER_STOP_TIMEOUT` seconds after the stop signal, by default the grace period plus `2`, so
`7`, `yii2-roadrunner` logs a warning (`RoadRunner was still running 7 seconds after the stop signal`, naming the
variable) and sends `SIGTERM` again, on which RoadRunner exits at once (`exit forced`). The requests still running are
cut: their clients get no answer, the connection closes. Their workers end with the container, which exits with status
143 within a second of the bound, about seven seconds after the stop signal by default, inside the 10-second grace
period of `docker stop` and Compose, in every user mode.

| Status | Stop                                                                                                       |
| ------ | ---------------------------------------------------------------------------------------------------------- |
| `0`    | Every request ended, and RoadRunner stopped, within `ROADRUNNER_GRACE_PERIOD`.                             |
| `1`    | The stop outlasted `ROADRUNNER_GRACE_PERIOD`; every request ended before the bound, with its whole answer. |
| `143`  | A request still ran at `ROADRUNNER_STOP_TIMEOUT` and was cut.                                              |
| `137`  | The runtime killed the container: its grace period ended first, or `ROADRUNNER_STOP_TIMEOUT` is `0`.       |

RoadRunner also exits with status 1 when it cannot start, for example when a worker fails at startup.

To give requests more time, raise `ROADRUNNER_GRACE_PERIOD`, which moves the default of `ROADRUNNER_STOP_TIMEOUT` with
it, or `ROADRUNNER_STOP_TIMEOUT` alone, together with the grace period of the runtime, keeping the latter at least two
seconds longer than `ROADRUNNER_STOP_TIMEOUT`: for example `ROADRUNNER_GRACE_PERIOD=25` (the bound is then 27 seconds)
with `docker stop --time 30`, Compose `stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`.
`ROADRUNNER_STOP_TIMEOUT=0` sets no bound: RoadRunner waits for the requests however long they take, until the runtime
kills the container, as earlier releases did. The entrypoint stops with a remedy when `ROADRUNNER_STOP_TIMEOUT` is not a
number of seconds or is shorter than `ROADRUNNER_GRACE_PERIOD`, takes the default when it is empty or removed from the
container environment, and logs the bound at every start.

A command given to `docker run` runs under `tini` instead of RoadRunner, without `yii2-roadrunner`, and receives
`SIGTERM` itself.

### `frankenphp`

The stop signal is `SIGTERM`. FrankenPHP runs under `tini`, the container's main process, which passes the signal on and
reaps the processes that PHP code leaves behind; between the two, the image's `yii2-frankenphp` script passes the signal
on to FrankenPHP and bounds the stop. Caddy stops accepting connections, lets the requests in flight finish, in the
classic and the worker mode, stops the PHP threads and exits with status 0, in every user mode: without requests in
flight a stop takes well under a second, with a three-second request in flight about as long as the request.

Neither FrankenPHP nor Caddy ends a running request on a stop: Caddy's own `grace_period` would close the client's
connection, but PHP would still run the request to its end, so the image sets none. The image bounds the stop instead:
when FrankenPHP still runs `FRANKENPHP_STOP_TIMEOUT` seconds after the stop signal (default `7`), `yii2-frankenphp` logs
a warning (`FrankenPHP was still running 7 seconds after the stop signal`, naming the variable) and ends FrankenPHP with
`SIGKILL`: once its graceful stop has begun, Caddy acts on no other signal until it ends, `SIGQUIT` included. The
requests still running are cut: their clients get no answer, the connection closes. The container exits with status 143
within a second of the bound, inside the 10-second grace period of `docker stop` and Compose, in every user mode.

| Status | Stop                                                                                                 |
| ------ | ---------------------------------------------------------------------------------------------------- |
| `0`    | Every request ended before `FRANKENPHP_STOP_TIMEOUT`, with its whole answer.                         |
| `143`  | A request still ran at `FRANKENPHP_STOP_TIMEOUT` and was cut.                                        |
| `137`  | The runtime killed the container: its grace period ended first, or `FRANKENPHP_STOP_TIMEOUT` is `0`. |

FrankenPHP exits with status 1 when it cannot start, for example when the Caddyfile is invalid or the workers cannot
boot. `SIGQUIT` as the first signal, or a second `SIGINT` after a first one, ends Caddy at once with status 2; after a
`SIGTERM` they wait for the graceful stop, like a second `SIGTERM`.

To give requests more time, raise `FRANKENPHP_STOP_TIMEOUT` together with the grace period of the runtime, keeping the
latter at least two seconds longer: for example `FRANKENPHP_STOP_TIMEOUT=25` with `docker stop --time 30`, Compose
`stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`. `FRANKENPHP_STOP_TIMEOUT=0` sets no bound:
FrankenPHP waits for the requests however long they take, until the runtime kills the container. The entrypoint stops
with a remedy when the value is not a number of seconds, takes the default when it is empty or removed from the
container environment, and logs the bound at every start. `max_execution_time` (`PHP_MAX_EXECUTION_TIME`, default `30`)
still ends a request that runs longer, stop or not.

A command given to `docker run` runs under `tini` instead of FrankenPHP, without `yii2-frankenphp`, and receives
`SIGTERM` itself.

## PHP-FPM status

| Variable              | Default       | Description                                                                                                                                                          |
| --------------------- | ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ENABLE_FPM_STATUS`   | `false`       | `apache`: `true` serves the PHP-FPM status and ping pages to loopback only. `fpm`: `true` configures the status page, which PHP-FPM answers to every FastCGI client. |
| `PHP_FPM_STATUS_PATH` | `/fpm-status` | Status page path. Append `?full` for the per-process status.                                                                                                         |
| `PHP_FPM_PING_PATH`   | `/fpm-ping`   | Ping path; answers `pong`.                                                                                                                                           |

The two paths are image variables (`docker inspect` lists them), because the health check and the Apache routes read
them too; an empty value, or a variable removed from the container environment, disables the page in `apache` (PHP-FPM
and Apache) and, for the ping page, stops the start of `fpm`. To disable the Apache status and ping routes, set
`ENABLE_FPM_STATUS=false`.

In the `apache` flavor, query them from inside the container, where Apache answers HTTP on loopback:

```bash
docker exec app curl -s 'http://127.0.0.1/fpm-status?full'
```

In the `fpm` flavor there is no loopback restriction: PHP-FPM answers both pages to every FastCGI client that reaches
port 9000, the web server in front of it and any other container on its network. The image publishes no port, and the
web server decides whether HTTP clients reach the pages; the [nginx configuration](../README.md#php-fpm-behind-nginx) of
the README passes the entry script only and routes neither. The status page exists only with `ENABLE_FPM_STATUS=true`
(otherwise the entrypoint empties `PHP_FPM_STATUS_PATH`); the ping page always exists, whatever `ENABLE_FPM_STATUS`
says, because the [health check](#php-fpm-health-check) asks for it.

The `fpm` image answers FastCGI only, so the `curl` command above does not reach it. Its own health check asks for the
ping page and exits with 0 when a worker answers `pong`: `docker compose exec app healthcheck`. To read the status page,
route both pages in the web server to trusted clients only, for example to loopback in the nginx container of the
README, by adding this block to its `server`:

```nginx
# PHP-FPM's status and ping pages, for requests from inside this container only
location ~ ^/(fpm-status|fpm-ping)$ {
    allow 127.0.0.1;
    deny all;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;
    fastcgi_pass app:9000;
}
```

and query them from that container:

```bash
docker compose exec web curl -s 'http://127.0.0.1:8080/fpm-status?full'
```

Change the two paths of the `location` when you change `PHP_FPM_STATUS_PATH` or `PHP_FPM_PING_PATH`.

## PHP

These values apply to the requests of the server of every flavor: PHP-FPM in `apache` and `fpm`, FrankenPHP in
`frankenphp` and the workers of `road-runner`. The server reads them from `/usr/local/etc/php/server.d/server.ini`, a
directory that only the server scans: the process that starts it adds the directory to `PHP_INI_SCAN_DIR`, after a value
set for the container. Each default is written there once, as `${VAR:-default}`, so the image environment
(`docker inspect`) does not list these variables. A variable that is unset or removed from the container environment
(`-e PHP_MEMORY_LIMIT` or Compose `environment: [PHP_MEMORY_LIMIT]` while it is unset on the host) takes the default of
this table; an empty value is passed to PHP as it is: an empty `PHP_DISABLE_FUNCTIONS` disables nothing, an empty
`PHP_MEMORY_LIMIT` makes PHP warn and keep its own 128M.

Commands (`docker run IMAGE php ...`, `docker exec`, the `cli` flavor, Composer, the programs of supervisord) read
`conf.d` only. Of these variables they read `PHP_MEMORY_LIMIT` and `PHP_DATE_TIMEZONE`
(`/usr/local/etc/php/conf.d/98-common.ini`, which the servers read too) and nothing else: a command keeps every PHP
function and runs without a time limit.

These are `php.ini` values, not pool values. The application may change at run time those that PHP allows to change:
`ini_set()` sets `memory_limit`, `max_execution_time`, `display_errors`, `error_log`, `date.timezone` and the session
settings for its request (Yii's error handler turns `display_errors` off before it renders its own error page, so with
`PHP_DISPLAY_ERRORS=1` an error is shown once, by Yii), and in `apache` and `fpm` a `.user.ini` file of the application
may change the per-directory ones such as `post_max_size`, `upload_max_filesize` and `max_input_vars`. Earlier releases
locked all but `display_errors` and the session settings for PHP-FPM with `php_admin_value`. A pool can disable more
functions with `php_admin_value[disable_functions]` but cannot re-enable the ones in `PHP_DISABLE_FUNCTIONS`; change the
variable instead. On PHP 8.6, whose images are thread-safe, a pool's `disable_functions` makes its workers crash with
`SIGSEGV` when they stop or are recycled ([php/php-src#21974](https://github.com/php/php-src/issues/21974)); the
variable does not, so use it there.

In `road-runner`, `PHP_MAX_EXECUTION_TIME` and `PHP_MAX_INPUT_TIME` have no effect: a worker is a PHP command line
process, which runs without these limits whatever an ini file says (`ROADRUNNER_STOP_TIMEOUT` bounds a request when the
container stops). `zz-road-runner.ini` follows `server.ini` in the same directory: `display_errors` is always off there,
whatever `PHP_DISPLAY_ERRORS` says, and each error reaches RoadRunner's log through `PHP_LOG_ERRORS` (see
[RoadRunner](#roadrunner)).

| Variable                     | Default                                           |
| ---------------------------- | ------------------------------------------------- |
| `PHP_ALLOW_URL_FOPEN`        | `0`                                               |
| `PHP_ALLOW_URL_INCLUDE`      | `0`                                               |
| `PHP_DATE_TIMEZONE`          | `UTC`                                             |
| `PHP_DISABLE_FUNCTIONS`      | `exec,passthru,shell_exec,system,proc_open,popen` |
| `PHP_DISPLAY_ERRORS`         | `0`                                               |
| `PHP_DISPLAY_STARTUP_ERRORS` | `0`                                               |
| `PHP_ERROR_LOG`              | `/proc/self/fd/2`                                 |
| `PHP_ERROR_REPORTING`        | `E_ALL & ~E_DEPRECATED`                           |
| `PHP_EXPOSE`                 | `0`                                               |
| `PHP_LOG_ERRORS`             | `1`                                               |
| `PHP_MAX_EXECUTION_TIME`     | `30`                                              |
| `PHP_MAX_FILE_UPLOADS`       | `20`                                              |
| `PHP_MAX_INPUT_TIME`         | `60`                                              |
| `PHP_MAX_INPUT_VARS`         | `1000`                                            |
| `PHP_MEMORY_LIMIT`           | `256M`                                            |
| `PHP_POST_MAX_SIZE`          | `50M`                                             |
| `PHP_SESSION_HANDLER`        | `files`                                           |
| `PHP_SESSION_PATH`           | `/run/yii2/sessions`                              |
| `PHP_UPLOAD_MAX_FILESIZE`    | `50M`                                             |

## PHP-FPM pool

| Variable                  | Default                                |
| ------------------------- | -------------------------------------- |
| `PHP_FPM_ACCESS_LOG`      | `/dev/null`, `/proc/self/fd/2` (`fpm`) |
| `PHP_FPM_CATCH_OUTPUT`    | `yes`                                  |
| `PHP_FPM_IDLE_TIMEOUT`    | `10s`                                  |
| `PHP_FPM_LOG_LEVEL`       | `warning`                              |
| `PHP_FPM_MAX_CHILDREN`    | `50`                                   |
| `PHP_FPM_MAX_REQUESTS`    | `500`                                  |
| `PHP_FPM_MAX_SPARE`       | `35`                                   |
| `PHP_FPM_MIN_SPARE`       | `5`                                    |
| `PHP_FPM_PM`              | `dynamic`                              |
| `PHP_FPM_REQUEST_TIMEOUT` | `30`                                   |
| `PHP_FPM_RLIMIT_FILES`    | `131072`                               |
| `PHP_FPM_SLOWLOG_TIMEOUT` | `5s`                                   |
| `PHP_FPM_START_SERVERS`   | `5`                                    |

Each variable maps to the [pool directive](https://www.php.net/manual/en/install.fpm.configuration.php) of the same role
(`pm`, `pm.max_children`, `request_terminate_timeout`, `rlimit_files` and so on). The `apache` and `fpm` flavors share
the pool and its defaults; the `fpm` flavor listens on TCP port 9000 instead of the socket of the `apache` flavor and
adds `PHP_FPM_PROCESS_CONTROL_TIMEOUT` (see [Stopping](#stopping)). A variable removed from the container environment
(`-e PHP_FPM_PM` or Compose `environment: [PHP_FPM_PM]` while it is unset on the host) gives its directive the default
of this table, and so do the variables of [PHP](#php); an empty value stays empty, and a value PHP-FPM does not accept
stops PHP-FPM at startup with the name of the directive. The pool keeps the container environment (`clear_env = no`), so
PHP code reads every variable passed to the container, `YII_ENV` and `YII_DEBUG` included.

`PHP_FPM_ACCESS_LOG` is the file of PHP-FPM's request log, one line per request:

- `/dev/null`, the default of `apache`: no request log from PHP-FPM; Apache logs every request (see
  [Apache and HTTPS](#apache-and-https)).
- `/proc/self/fd/2`, the default of `fpm`: the container log, as in the official image. In `fpm` it leaves out the
  health check's requests for `PHP_FPM_PING_PATH`; in `apache` each request is then logged twice, by Apache and by
  PHP-FPM.
- Another path: a file PHP-FPM appends to, which the user PHP-FPM runs as (`root` in root mode) must be able to create.

PHP-FPM points its own standard output to `/dev/null`, so `/proc/self/fd/1` also discards the request log.

## Xdebug

Xdebug is loaded in `dev` only. The PHP-FPM pool keeps the container environment (`clear_env = no`), so `XDEBUG_MODE`
reaches web requests as well as CLI commands. Apart from the two variables below, the image ships no Xdebug settings;
configure it with the standard [`XDEBUG_MODE`](https://xdebug.org/docs/all_settings#mode) and
[`XDEBUG_CONFIG`](https://xdebug.org/docs/all_settings#XDEBUG_CONFIG) environment variables:

```bash
docker run -d -p 127.0.0.1:8080:80 -v "$PWD":/var/www/app \
    --add-host=host.docker.internal:host-gateway \
    -e XDEBUG_MODE=debug \
    -e XDEBUG_TRIGGER=1 \
    -e XDEBUG_CONFIG="client_host=host.docker.internal client_port=9003" \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

The IDE must listen on port 9003 and map `/var/www/app` (or `APP_BASE_DIR`) to the local application root. Xdebug
initiates the connection to the IDE; publishing container port 9003 is unnecessary. `XDEBUG_TRIGGER=1` is a local
development example; omit it and trigger selected requests with the `XDEBUG_TRIGGER` query parameter or cookie instead.
Use `XDEBUG_MODE=off` when debugging is not required and `XDEBUG_MODE=coverage` for coverage runs. See
[testing](testing.md) for CLI coverage and [usage examples](examples.md) for the distinction between web and CLI PHP
settings.

Two image variables set the Xdebug settings that `XDEBUG_CONFIG` cannot:

| Variable                        | Default   | Xdebug setting                                                                         |
| ------------------------------- | --------- | -------------------------------------------------------------------------------------- |
| `PHP_XDEBUG_START_WITH_REQUEST` | `default` | [`xdebug.start_with_request`](https://xdebug.org/docs/all_settings#start_with_request) |
| `PHP_XDEBUG_CONNECT_TIMEOUT_MS` | `200`     | [`xdebug.connect_timeout_ms`](https://xdebug.org/docs/all_settings#connect_timeout_ms) |

The `php.ini` of `dev` reads them, so they apply the same way to commands, `docker exec`, PHP-FPM requests, RoadRunner
workers and FrankenPHP in both modes; each PHP process reads them when it starts. Unset, they keep Xdebug's defaults,
which is the behavior of earlier releases. An empty `PHP_XDEBUG_START_WITH_REQUEST` starts no session, as the default
does without a trigger; an empty `PHP_XDEBUG_CONNECT_TIMEOUT_MS` gives up at once (`waited: 0 ms`). `prod` and the PHP
8.6 images, which have no Xdebug, ignore both without a warning.

`PHP_XDEBUG_START_WITH_REQUEST=yes` with `XDEBUG_MODE=debug` connects to the IDE at every request and command, without a
trigger. When no IDE listens and the host does not refuse the connection, each request waits the whole timeout and logs
one line: measured on `apache` 8.5 `dev`, a request took 202 ms with the default timeout and 21 ms with
`PHP_XDEBUG_CONNECT_TIMEOUT_MS=20`, against 1 ms without a connection attempt, each with
`Xdebug: [Step Debug] Time-out connecting to debugging client, waited: 200 ms` on standard error. A refused connection
costs no time but still logs `Could not connect to debugging client` per request. With Docker Compose on Linux, give the
container the host's address under the name `XDEBUG_CONFIG` uses:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/apache:8.5-debian-dev
    extra_hosts:
      - host.docker.internal:host-gateway
    environment:
      XDEBUG_MODE: debug
      XDEBUG_CONFIG: client_host=host.docker.internal client_port=9003
      PHP_XDEBUG_START_WITH_REQUEST: "yes"
      PHP_XDEBUG_CONNECT_TIMEOUT_MS: "50"
```

[Back to documentation](../README.md#documentation)
