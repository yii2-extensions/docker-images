# PHP: variants, settings and Xdebug

What each variant contains, the `PHP_*` variables and which process reads them, and Xdebug in `dev`.

## Variants

Every flavor has the two variants, with the same extensions, tools and PHP settings. `dev` loads the extensions of
`prod` and adds Xdebug, Node.js and npm, with the development PHP settings. Other extensions, such as the Oracle and SQL
Server drivers, are [optional](extensions.md#optional-extensions).

| Variant | PHP extensions                                                                             | Tools                     |
| ------- | ------------------------------------------------------------------------------------------ | ------------------------- |
| `prod`  | apcu, bcmath, gd, imagick, intl, opcache, pcntl, pdo_mysql, pdo_pgsql, redis, sockets, zip | Composer                  |
| `dev`   | `prod` plus xdebug                                                                         | Composer, Node.js 24, npm |

- `prod`: OPcache without timestamp validation and with the tracing JIT, session cookies restricted to HTTPS
  (`session.cookie_secure`) and `SameSite=Strict`, `assert()` calls compiled out (`zend.assertions=-1`), no Composer
  install at startup by default.
- `dev`: OPcache revalidates files on every request, JIT disabled, Xdebug loaded, `assert()` calls executed
  (`zend.assertions=1`).

The `frankenphp` flavor serves its requests without the JIT in every variant, and with Xdebug a worker of its worker
mode is debugged at its boot only; see [FrankenPHP](frankenphp.md). The `rapira` flavor, which has no PHP 8.3 image,
serves its requests without the JIT as well; see [Rapira](rapira.md).

The PHP 8.6 images add mbstring, which PHP 8.6 no longer bundles, and leave out the extensions whose latest release does
not build on PHP 8.6 yet: apcu, imagick, redis and xdebug. Their 8.6 `dev` images therefore have no Xdebug. Each one
returns when its release supports PHP 8.6; `docker-bake.hcl` names the release and the upstream issue of each.

Compressed size of the PHP 8.5 images:

| Variant | v1.1.0    | v2.0.0    |
| ------- | --------- | --------- |
| `prod`  | 232.9 MiB | 125.1 MiB |
| `dev`   | 235.3 MiB | 175.4 MiB |

## PHP settings

These values apply to the requests of the server of every flavor: PHP-FPM in `apache` and `fpm`, FrankenPHP in
`frankenphp`, Rapira in `rapira` and the workers of `road-runner`. The server reads them from
`/usr/local/etc/php/server.d/server.ini`, a directory that only the server scans: the process that starts it adds the
directory to `PHP_INI_SCAN_DIR`, after a value set for the container. Each default is written there once, as
`${VAR:-default}`, so the image environment (`docker inspect`) does not list these variables. A variable that is unset
or removed from the container environment (`-e PHP_MEMORY_LIMIT` or Compose `environment: [PHP_MEMORY_LIMIT]` while it
is unset on the host) takes the default of this table; an empty value is passed to PHP as it is: an empty
`PHP_DISABLE_FUNCTIONS` disables nothing, an empty `PHP_MEMORY_LIMIT` makes PHP warn and keep its own 128M.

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
[RoadRunner](road-runner.md)).

In `rapira`, `PHP_ERROR_LOG` is empty by default: PHP hands its errors to Rapira, which logs them as JSON lines on
standard error (see [Rapira](rapira.md#php-settings-health-check-and-logs)).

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

The image also sets `xdebug.mode` from `XDEBUG_MODE`, so `ini_get('xdebug.mode')` returns the mode in effect.

Two image variables set the Xdebug settings that `XDEBUG_CONFIG` cannot:

| Variable                        | Default   | Xdebug setting                                                                         |
| ------------------------------- | --------- | -------------------------------------------------------------------------------------- |
| `PHP_XDEBUG_START_WITH_REQUEST` | `default` | [`xdebug.start_with_request`](https://xdebug.org/docs/all_settings#start_with_request) |
| `PHP_XDEBUG_CONNECT_TIMEOUT_MS` | `200`     | [`xdebug.connect_timeout_ms`](https://xdebug.org/docs/all_settings#connect_timeout_ms) |

The `php.ini` of `dev` reads them, so they apply the same way to commands, `docker exec`, PHP-FPM requests, RoadRunner
workers, FrankenPHP in both modes and Rapira; each PHP process reads them when it starts. Unset, they keep Xdebug's
defaults, which is the behavior of earlier releases. An empty `PHP_XDEBUG_START_WITH_REQUEST` starts no session, as the
default does without a trigger; an empty `PHP_XDEBUG_CONNECT_TIMEOUT_MS` gives up at once (`waited: 0 ms`). `prod` and
the PHP 8.6 images, which have no Xdebug, ignore both without a warning.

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
