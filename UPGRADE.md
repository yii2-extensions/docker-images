# Upgrade guide

Each section lists the incompatibilities of one major version and the action to take.

## Upgrading from v2

Version 3 contains breaking changes. Review each item before switching tags.

- **No `full` variant.** Its `-full` tags are no longer published: the rolling `<php>-debian-full` tags are removed from
  the registry, and the frozen `-full-vX.Y.Z` tags of earlier releases stay. Use `dev` and add the extensions your tests
  need in a derived image (see [Optional extensions](docs/extensions.md#optional-extensions)):

  ```dockerfile
  FROM ghcr.io/yii2-extensions/apache:8.5-debian-dev

  USER root
  RUN install-extensions memcached mongodb oci8 pdo_oci pdo_sqlsrv soap sqlsrv tidy yaml
  USER www-data
  ```

  `full` also set `sqlsrv.WarningsReturnAsErrors = 0` (see
  [Optional extensions](docs/extensions.md#optional-extensions)), 512 MB of OPcache memory and 32 MB of interned
  strings; `dev` keeps 256 MB and 16 MB.

- **`dev` loads the extensions of `prod` plus Xdebug.** memcached, mongodb, soap and yaml are no longer in `dev`;
  install the ones the application uses in a derived image, as above. Node.js, npm and the PHP settings of `dev` are
  unchanged.
- **Build arguments of a source build renamed.** `PHP_EXTENSIONS` replaces `PHP_EXTENSIONS_PROD` and lists the
  extensions of every variant; `PHP_EXTENSIONS_DEV` lists only what `dev` adds; `PHP_EXTENSIONS_FULL` is gone. A
  `frankenphp` build outside `docker buildx bake` needs `--build-arg PHP_UPSTREAM=frankenphp`. The image contract tests
  read the same names.

- **No `uploads` directory at startup.** The entrypoint creates `runtime` and the `assets` directory of the public
  directory only; an application that keeps its uploads in `web/uploads` (or `public/uploads`) creates it or names it in
  `CUSTOM_DIRECTORIES`.
- **`PHP_FPM_ACCESS_LOG` of `apache` defaults to `/dev/null`.** PHP-FPM points its standard output to `/dev/null`, so
  the earlier default `/proc/self/fd/1` already discarded its request log; set `/proc/self/fd/2` to write it to the
  container log.
- **`composer`, `npm` and `npx` give a user that cannot write its home a private one.** It is `/run/yii2/home/<uid>`
  (see [Users and privileges](docs/users.md)); `/var/www/.npm` is gone, so a volume mounted there no longer holds npm's
  cache, and the `-e COMPOSER_HOME=...` of earlier examples is no longer needed.
- **One source for the PHP settings.** The `PHP_*` variables are read from `server.ini`, which PHP-FPM, FrankenPHP and
  the RoadRunner workers load, and no longer appear in `docker inspect`; their defaults are unchanged and listed in the
  [configuration reference](docs/php.md#php-settings). PHP-FPM no longer locks them with `php_admin_value`: the
  application may change `memory_limit` and `max_execution_time` with `ini_set()`, and a `.user.ini` may change the
  per-directory settings. Commands read `PHP_MEMORY_LIMIT` and `PHP_DATE_TIMEZONE`, so their memory limit becomes `256M`
  (was PHP's `128M`). RoadRunner workers get the settings of web requests (`max_input_vars` 1000, the six disabled shell
  functions, sessions in `/run/yii2/sessions`); `frankenphp` gains `PHP_DISPLAY_STARTUP_ERRORS`, `PHP_ERROR_LOG`,
  `PHP_LOG_ERRORS` and the session variables. `road-runner` and `frankenphp` with a read-only root filesystem need
  `--tmpfs /run/yii2:mode=1777`. An empty value is passed to PHP as it is; only an unset one takes the default. The
  command line of `road-runner` no longer forces `display_errors = stderr`, and its workers log their errors
  (`PHP_LOG_ERRORS`) instead of displaying them there.
- **Earlier bake target names removed.** `image-<php>-<variant>` and `digest-<php>-<variant>` are gone; build the
  `apache` images with `image-apache-<php>-<variant>`.

The `prod` images, the flavors, the tag scheme, the `build.type` labels (now `prod` or `dev`) and every environment
variable keep their names, but the default of `PHP_FPM_ACCESS_LOG` in `apache` and the PHP settings above.

## Upgrading from v1

Version 2 contains breaking changes. Review each item before switching tags.

- **No toolchain in the image.** Images ship without compilers and PHP sources. Derived images that compile extensions
  use the included `install-extensions` command (see [Extending the image](docs/extensions.md)).
- **Runs as `www-data`.** The image declares `USER www-data` and the whole stack runs as the container user;
  `docker exec` defaults to `www-data`. Use `--user "$(id -u):$(id -g)"` for bind mounts on Linux (v1 changed the owner
  of the project to `www-data` instead), or `--user root` for the v1 behavior (root initialization, `FIX_PERMS`, workers
  as `www-data`). Derived images need `USER root` before installing packages or extensions and `USER www-data` after;
  application files copied into a derived image must be readable by the runtime user, and directories used by Composer
  or the application must be writable (the quick start uses `COPY --chown=www-data:www-data`).
- **Runtime state moved to `/run/yii2`.** Pid files, the PHP-FPM socket (`/run/yii2/php/php-fpm.sock`), the supervisor
  socket, PHP sessions (`PHP_SESSION_PATH=/run/yii2/sessions`), PHP temporary files and the generated self-signed
  certificate (`/run/yii2/ssl`) are created at every start. Generated certificates are no longer written to `SSL_DIR`
  and do not survive a restart; mounted certificates must be readable by the container user, otherwise the container
  serves HTTP only and logs why. `/etc/apache2` and `/etc/apache2/ssl` belong to root.
- **No `sudo`, `gosu`, `vim-tiny` or `brotli` CLI.** `www-data` no longer has passwordless `sudo`, and the entrypoint no
  longer re-executes itself as root.
- **Node.js is no longer downloaded at startup.** `dev` and `full` include Node.js 24 and npm; `prod` does not. Build
  front-end assets in your application image or in a separate build stage.
- **`prod` skips `composer install` by default.** Install dependencies in the application image, or set
  `SKIP_COMPOSER_INSTALL=false` to restore the v1 behavior.
- **`FAIL_ON_*` flags are honored.** `FAIL_ON_SERVICE_TIMEOUT` and `FAIL_ON_COMPOSER_ERROR` default to `false`, so an
  unreachable service or a failed Composer install is logged and startup continues; v1 aborted the container. Set them
  to `true` to keep failing fast. `FAIL_ON_MIGRATION_ERROR` defaults to `true`.
- **Health endpoint served from the image.** Nothing is written to `web/` any more; remove the `web/health/` directory
  that v1 created in the application. `/__health` is reserved. The container now turns unhealthy when PHP-FPM is down.
- **No User-Agent filter.** Requests from clients whose User-Agent contains `bot`, `curl`, `wget`, `python` or `scan`
  are no longer rejected with 403. Block unwanted clients at your proxy or firewall if needed.
- **Single virtual host file.** `sites-available/vhost-ssl.conf` and `sites-available/vhost-ssl-full.conf` are gone;
  `sites-available/vhost.conf` is driven by Apache defines and the entrypoint no longer rewrites configuration files.
  `APACHE_HTTPS_PORT` is not opened when `APACHE_SSL_ENABLED=false`. Images that replaced or patched these files must be
  updated.
- **Apache defaults.** The ineffective `<LimitExcept>` block, the inert global rewrite rules and `07-rate-limiting.conf`
  are removed. Debian's default configuration snippets are disabled, so the `Server` header is `Apache` and nothing is
  logged to files inside the container.
- **Shorter `PHP_DISABLE_FUNCTIONS` default.** Web requests now block only the shell functions (`exec`, `passthru`,
  `shell_exec`, `system`, `proc_open`, `popen`); `parse_ini_file` and `show_source` are available again. The list is
  applied to the PHP-FPM master instead of the pool, so pools you add inherit it and cannot re-enable its functions with
  `php_admin_value[disable_functions]`; set the variable instead.
- **PHP-FPM status is opt-in.** Set `ENABLE_FPM_STATUS=true` to serve `PHP_FPM_STATUS_PATH` and `PHP_FPM_PING_PATH` to
  loopback only. `/fpm-status-full` is replaced by `?full` on the status path.
- **SQL Server drivers.** `sqlsrv` and `pdo_sqlsrv` 5.13 come from the extension installer instead of a patched 5.12.0
  build.
- **Xdebug configuration.** The unused `xdebug.ini` is removed; configure Xdebug with `XDEBUG_MODE` and `XDEBUG_CONFIG`
  (see the [configuration reference](docs/php.md#xdebug)).
- **No JIT in `full`.** Xdebug made PHP disable the tracing JIT anyway and warn at every startup; `full` now turns it
  off like `dev`. `prod` keeps the tracing JIT.
- **Inert Apache variables removed.** `APACHE_RUN_USER`, `APACHE_RUN_GROUP`, `APACHE_RUN_DIR`, `APACHE_PID_FILE` and
  `APACHE_LOCK_DIR` are no longer in the image environment. `/etc/apache2/envvars` always overrode them, so setting them
  never had an effect; drop them from your configuration.
- **Published assets are served.** The Yii directory protection is anchored at `/var/www/app`, so files under
  `web/assets/<hash>/widgets/` or `web/assets/<hash>/vendor/` (jQuery UI, for example) no longer return 403.

`APACHE_SSL_REDIRECT`, `SSL_AUTO_GENERATE`, `SSL_CERT_FILE`, `SSL_KEY_FILE`, `SSL_DIR`, `SSL_CHAIN_FILE`,
`APACHE_DISABLE_OCSP_STAPLING`, `DEBUG_ENTRYPOINT`, `FORCE_COMPOSER_INSTALL`, `FIX_PERMS` and every `APACHE_*` and
`PHP_*` tuning variable keep their names, defaults and behavior, except `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT`: it defaults
to `4` since the container stops Apache gracefully (see [Stopping](docs/stopping.md#stopping)); v1 and earlier v2
releases set `10` without ever using it.
