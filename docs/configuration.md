# Configuration reference

Every setting is an environment variable read when the container starts. The default is the value set by the image or,
when the image does not set the variable, the value the entrypoint falls back to.

This page covers what the six flavors share: the startup sequence and the variables of the entrypoint. The rest lives
with its subject:

| Subject                                                            | Page                            |
| ------------------------------------------------------------------ | ------------------------------- |
| Apache, HTTPS, the MPM, the health endpoints                       | [`apache`](apache.md)           |
| PHP-FPM health check, pool and status pages (`apache` and `fpm`)   | [`fpm`](fpm.md)                 |
| RoadRunner and its configuration file                              | [`road-runner`](road-runner.md) |
| FrankenPHP, its Caddyfile and the worker mode                      | [`frankenphp`](frankenphp.md)   |
| Rapira, its configuration file and its modes                       | [`rapira`](rapira.md)           |
| Commands and queue workers                                         | [`cli`](cli.md)                 |
| The `PHP_*` variables, the variants and Xdebug                     | [PHP](php.md)                   |
| The container user, the runtime state, a read-only root filesystem | [Users](users.md)               |
| Health checks and the stop of each flavor                          | [Stopping](stopping.md)         |

## Startup sequence

The entrypoint runs these steps in order and then starts the command.

1. Prints a banner with the flavor, variant, PHP version, user, `YII_ENV` and `YII_DEBUG` (`not set` when unset or
   empty).
2. Checks the [application directory](#application-directory), creates the runtime state in `/run/yii2` (`apache`,
   `fpm`) and the application directories, configures Apache (`apache`), checks the PHP-FPM settings (`fpm`) or the
   RoadRunner settings and chooses the RoadRunner configuration file (`road-runner`) or the FrankenPHP settings and
   Caddyfile (`frankenphp`) or the Rapira settings and writes the Rapira configuration file when the application has
   none (`rapira`), fixes permissions (root).
3. Waits for the configured services, when enabled.
4. Runs `composer install`, unless skipped.
5. Runs the Yii migrations, when enabled.
6. Runs the [startup hooks](#startup-hooks) of a derived image, when it adds any.
7. Starts the image's own process, `supervisord` with Apache and PHP-FPM (`apache`), PHP-FPM (`fpm`), RoadRunner under
   `tini` (`road-runner`), FrankenPHP under `tini` (`frankenphp`) or Rapira under `tini` (`rapira`), or, when a command
   is given, runs that command instead (under `tini` in `road-runner`, `frankenphp` and `rapira`). The `cli` flavor
   always has a command, `php -a` by default, and runs it under `tini` (see [Stopping](stopping.md#stopping)).

Step 2 creates `runtime` under `APP_BASE_DIR`, `assets` under its `APP_PUBLIC_DIR` (`runtime` and `web/assets` under
`/var/www/app` with the defaults) and the directories of `CUSTOM_DIRECTORIES`, and writes the Apache ports and defines
for HTTPS, the health endpoint and the PHP-FPM status. As root it also creates the `www-data` home directories and
assigns `runtime` and the `assets` directory to `www-data`, skipping any path that is or passes through a symbolic link;
as any other user it creates what it can and logs the remedy for what it cannot write. Apache configuration lives under
`/etc/apache2` and is static: the entrypoint only selects which sections apply through Apache defines, it never rewrites
configuration files.

## Application directory

| Variable         | Default                                           | Description                                                                                  |
| ---------------- | ------------------------------------------------- | -------------------------------------------------------------------------------------------- |
| `APP_BASE_DIR`   | `/var/www/app` (`apache`), `/app` (other flavors) | Absolute path of the application; the startup directories, Composer and migrations use it.   |
| `APP_PUBLIC_DIR` | `web` (`apache`), `public` (other flavors)        | Public directory relative to `APP_BASE_DIR`: the document root, with its `assets` directory. |

The `fpm`, `cli`, `road-runner`, `frankenphp` and `rapira` flavors default to `/app` and `public/`, as the Yii 22.0
basic template and the runtime layers of the starter have it, with `WORKDIR /app`; the web server in front of `fpm`
serves `APP_PUBLIC_DIR` and must see the application at the same path, and the RoadRunner configuration and the
Caddyfile of the image, and the Rapira configuration the entrypoint writes, serve it and run its `index.php`. In the
`apache` flavor the defaults are the paths of the earlier releases: a container that sets neither variable behaves as
before. To mount the application at `/app` with a `public/` directory in the `apache` flavor, on an unprivileged HTTP
port without HTTPS:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:8080 \
    -e APP_BASE_DIR=/app -e APP_PUBLIC_DIR=public -e APACHE_HTTP_PORT=8080 -e APACHE_SSL_ENABLED=false \
    -w /app -v "$PWD":/app ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

- **Document root.** `APACHE_DOCUMENT_ROOT` stays supported and wins whenever it is set to a value other than its image
  default `/var/www/app/web`; otherwise the document root is `APP_PUBLIC_DIR` under `APP_BASE_DIR`. A container cannot
  tell an explicit `/var/www/app/web` from the image default, so with exactly that value the two variables decide, which
  gives the same directory unless they are changed too. The `assets` directory always follows `APP_PUBLIC_DIR`, also
  when `APACHE_DOCUMENT_ROOT` points elsewhere, as it followed `web/` before; prefer `APP_PUBLIC_DIR` for a public
  directory inside the application.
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
- **Elsewhere.** The protection of the application's source directories (see
  [Apache and HTTPS](apache.md#apache-and-https)) follows `APP_BASE_DIR`. The health check does not depend on these
  paths: its script is part of the image. Programs added to `/etc/supervisor/conf.d` can use `%(ENV_APP_BASE_DIR)s`, as
  the queue worker examples in `queue.conf` do.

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
| `COMPOSER_HOME`          | `/var/www/.composer`                           | Set by the image; a user that cannot write it gets a [private one](users.md).                                |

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
  migrations) and before `supervisord`, PHP-FPM, RoadRunner, FrankenPHP, Rapira or the command starts. Hooks also run
  for a one-off command such as `docker run IMAGE php -v` or `./yii migrate`, as those steps do; the command is passed
  to each hook as its arguments (none when the stack of the `apache`, `fpm`, `road-runner`, `frankenphp` or `rapira`
  flavor starts), so a hook can skip work for one-off commands. In the `cli` flavor there is always a command, `php -a`
  when none is given.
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

[Back to documentation](../README.md#documentation)
