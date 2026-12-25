# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Conventional Commits](https://www.conventionalcommits.org/en/v1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## v3.4.0 December 25, 2026

- docs: add PHP-FPM behind Angie to the `fpm` guide; `CONTRACT_WEB_CONFIG` lets the `fpm` tests run with Angie in front.
- feat: add the `rapira` flavor, Rapira `0.12.0` serving HTTP in classic, worker or dispatcher mode, for PHP 8.4 and newer.

## v3.3.0 December 19, 2026

- build: update FrankenPHP to `1.14.2`, a security release, and RoadRunner to `3.5.0`, whose `compression` middleware replaces `gzip`.
- feat: add the label `io.github.yii2-extensions.php.thread-safety`, `zts` or `nts`, to every image.

## v3.2.0 December 17, 2026

- fix: follow the `pkgconf` name of the PHP build dependencies, which stopped every build; name the exact PHP release in the label `php.release`.

## v3.1.0 December 17, 2026

- fix: make `xdebug.mode` read `XDEBUG_MODE` in `dev`, so Yii keeps the trace of a PHP warning when the variable turns Xdebug off.

## v3.0.0 December 16, 2026

- feat!: drop the `full` variant; `dev` is `prod` plus Xdebug and Node.js, other extensions are optional through `install-extensions`.
- feat!: add Xdebug variables and FPM pool fallbacks, load `sockets` in every flavor, give any `--user` a home; drop `uploads` and the alias targets.
- feat!: read every `PHP_*` setting from one `server.ini` loaded by PHP-FPM, FrankenPHP and RoadRunner workers; commands read memory and timezone.
- refactor: copy the files every flavor shares as one layer, four layers fewer per image; move repeated script and test helpers into one place.
- docs: split the guides into one page per flavor and subject, shorten the README, add `UPGRADE.md`; the messages of the images name the new pages.
- docs: fix typos and clarify instructions in `README.md` and testing documentation.

## v2.10.0 December 15, 2026

- fix: remove the font cache log from the images, whose line order changed the root filesystem layer at every build.
- feat: add the `frankenphp` image flavor: FrankenPHP `1.14.1` in classic or worker mode, configured by variables its `Caddyfile` reads.

## v2.9.0 December 14, 2026

- feat: bound the stop of the `road-runner` flavor at `ROADRUNNER_STOP_TIMEOUT`, cutting requests still running and exiting with `143`.
- feat: set the browser cache lifetime of images, CSS and fonts in the `apache` flavor with `APACHE_STATIC_CACHE_MAX_AGE`, still one year by default.
- fix: correct the `apache` trailing-slash redirect, path-info URLs, compressed 304s, `.js` lifetime, OPcache check; let apps lower `display_errors`.

## v2.8.0 December 13, 2026

- feat: add the `road-runner` image flavor: RoadRunner `3.4.0` with PHP workers and `sockets`, configured by variables its `.rr.yaml` reads.
- build: make image layers reproducible with a fixed `SOURCE_DATE_EPOCH`, so a rebuild whose content did not change uploads no layer again.

## v2.7.0 December 11, 2026

- feat: build and publish PHP `8.6` as a stable version, with the extensions that already support it.
- ci: store signatures in the `signatures` package and the build cache in `buildcache`, so image packages list image tags only.

## v2.6.0 December 10, 2026

- feat: add `APP_BASE_DIR` and `APP_PUBLIC_DIR`, `/etc/entrypoint.d` hooks, a graceful stop, a 1s health start interval and namespaced labels.
- feat: add the `fpm` and `cli` image flavors, built with `apache` from one Dockerfile that shares PHP, extensions and entrypoint.
- fix: report PHP errors in web requests; PHP-FPM read the `PHP_ERROR_REPORTING` expression as `0`, so none were logged.
- docs: update references to `fpm` and `cli` packages to reflect their availability from `v2.6.0`.

## v2.5.0 November 30, 2026

- ci: update reusable workflows to yii2-framework/actions `v2.0.8` and use the bundled quality defaults.

## v2.4.0 October 22, 2026

- ci: update workflows to `yii2-framework/actions` `v2.0.1` pinned to its release commit.
- ci: update linter configurations and workflows for improved quality checks.
- docs: refactor documentation for clarity and consistency.

## v2.3.0 October 20, 2026

- docs: use the shared Composer bootstrap and retain optional repository/manual skill installation.

## v2.2.0 October 16, 2026

- docs: enhance `README.md` with comprehensive documentation and AI assistance guides.
- docs/fix: clarify image provenance and document roots; preserve Apache cookies, errors, caching, HTTPS/CSP and routing; lint CI helpers.
- fix: keep Apache access logs valid JSON for UTF-8, invalid bytes, empty users and literal escapes using a native encoder.

## v2.1.0 October 15, 2026

- feat(skills): add an isolated Docker environment skill and document image setup, configuration, debugging and testing.

## v2.0.0 October 06, 2026

- feat!: rebuild the images with `docker buildx bake`, ship them slimmer, and add `install-extensions`, smoke tests and a new Apache setup.

## v1.1.0 January 22, 2026

- feat: update to PHP `8.5`.
- fix: build `sqlsrv/pdo_sqlsrv` in the full image on PHP `8.5` using `BuildKit-mounted` scripts.

## v1.0.0 September 13, 2025

- feat: add Apache, PHP `8.4`, PHP-FPM, and HTTP/2 support, image for Debian Trixie.
