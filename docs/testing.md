# Validate a Docker environment

Validate the image stack separately from the application. The portable helper checks Apache, PHP-FPM and filesystem
behavior of the `apache` flavor; it does not install Yii, connect to a database or replace application tests.

This Docker-only package has no Composer or PHP test suite. Its image contract tests in `tests/` state what the images
guarantee, one behavior per test, and CI runs them on every image before anything is published. CI also runs the shared
repository quality checks, Hadolint, ShellCheck, workflow security, and Docker Buildx image builds.

Tool references:

- [Actionlint](https://github.com/rhysd/actionlint) for GitHub Actions workflow linting.
- [Bats-core](https://github.com/bats-core/bats-core) for the image contract tests.
- [Codespell](https://github.com/codespell-project/codespell) for spelling checks.
- [Docker Buildx](https://docs.docker.com/build/) for image builds.
- [EditorConfig Checker](https://github.com/editorconfig-checker/editorconfig-checker) for EditorConfig compliance.
- [Gitleaks](https://github.com/gitleaks/gitleaks) for secret scanning.
- [Hadolint](https://github.com/hadolint/hadolint) for Dockerfile linting.
- [Markdownlint-cli2](https://github.com/DavidAnson/markdownlint-cli2) for Markdown linting.
- [Prettier](https://prettier.io/) for Markdown and YAML formatting checks.
- [ShellCheck](https://www.shellcheck.net/) for shell script linting.
- [Yamllint](https://github.com/adrienverge/yamllint) for YAML linting.
- [Zizmor](https://github.com/zizmorcore/zizmor) for GitHub Actions security audits.

## Repository quality checks

CI runs actionlint, codespell, EditorConfig Checker, markdownlint-cli2, Prettier and yamllint through the shared
[yii2-framework/actions](https://github.com/yii2-framework/actions) quality workflow. The repository's formatting rules
stay in `.editorconfig`.

Make actionlint and ShellCheck available on `PATH` to lint workflows locally.

```bash
actionlint
```

## Workflow security checks

CI runs zizmor and Gitleaks through the shared security workflow. Gitleaks uses its default rules. The Gitleaks scan
requires `GITLEAKS_LICENSE` in the workflow.

Make zizmor available on `PATH` to audit the workflows locally with the same pedantic persona.

```bash
zizmor --persona=pedantic .github
```

Zizmor needs GitHub API access for its online audits. Use the offline flag to run without API access.

```bash
zizmor --persona=pedantic --offline .github
```

The shared workflows' pinned tool versions and hosted security credentials are separate from these local commands.
Report hosted CI execution separately and keep generated reports in ignored `internal/`.

## Dockerfile and shell script linters

Hadolint and ShellCheck run through digest-pinned container images with the configuration in `.github/linters`. The
helper requires Docker and matches the `hadolint` and `shellcheck` jobs of the quality workflow:

```bash
bash .github/scripts/lint.sh hadolint
bash .github/scripts/lint.sh shellcheck
```

The Docker image validation and build steps below also require Docker.

## Run the image contract tests

The tests under `tests/` state what the images guarantee, one behavior per test, and check each statement against a
built image. They start containers from a local image the way the README describes, serve a dependency-free fixture
application and compare what they observe with the documented behavior. The suite uses
[bats-core](https://github.com/bats-core/bats-core): each `@test` is named by the behavior it checks, and the shared
mechanics (starting a container, waiting until it is ready, sending a request, comparing a result) live in
[`tests/helpers.bash`](https://github.com/yii2-extensions/docker-images/blob/main/tests/helpers.bash), so the tests read
as statements.

Requirements: Bash, Docker with a local rootful Linux daemon without user-namespace remapping (Docker Engine 25 or newer
for the health start interval), curl with HTTP/2 and Brotli support (`HTTP2` and `brotli` among the features of
`curl --version`), jq and bats-core 1.5 or newer (package `bats` on Debian, Ubuntu and Arch Linux, `bats-core` on
Homebrew). Run them as a non-root user: they compare the owners of the files a container creates in a bind-mounted
project with that user. The image must exist locally; nothing is pushed or published, and the only image pulled is the
web server that the tests of an `fpm` image put in front of it, `nginx/nginx-unprivileged` pinned by digest in
`tests/run.sh`, when it is not local yet (`CONTRACT_WEB_IMAGE` selects another). The tests of a `road-runner` image
install the Composer packages of their RoadRunner worker from Packagist once per run, so they need network access; those
of a `frankenphp` image need no package.

Build an image and run the whole suite against it:

```bash
docker buildx bake image-apache-8-5-dev --load
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

The same suite tests every flavor. `tests/run.sh` reads the flavor from the image's `io.github.yii2-extensions.flavor`
label (an image without it is an `apache` image of a release before the flavors) and every test that does not apply to
it is reported as skipped, as for the variants:

```bash
docker buildx bake image-fpm-8-5-dev image-cli-8-5-dev image-road-runner-8-5-dev image-frankenphp-8-5-dev --load
bash tests/run.sh ghcr.io/yii2-extensions/fpm:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/cli:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/road-runner:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
```

Run one file, or the tests whose name matches a pattern:

```bash
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev tests/health.bats
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev --filter 'HTTP/2'
```

A published image works the same way once pulled, for example `ghcr.io/yii2-extensions/apache:8.5-debian-prod`. The
flavor, the variant and the PHP version come from the image labels; `tests/run.sh` documents the variables that override
them. A run takes four to seven minutes per `apache` image, about four per `fpm` image, two per `cli` image, four to six
per `road-runner` image and about nine per `frankenphp` image. The test in `extending.bats` that builds a derived image
downloads Debian packages, the PHP source and a PECL release, so it needs network access.

The tests of an `fpm` image put a web tier in front of it: the helpers start the image on a network of their own and an
nginx container on that network with
[`tests/fpm/nginx.conf`](https://github.com/yii2-extensions/docker-images/blob/main/tests/fpm/nginx.conf), the server
block of the nginx runtime layer of the starter, which serves the mounted application's public directory and passes the
entry script to PHP-FPM on port 9000. The tests then talk HTTP to nginx, as a user would, and
[`tests/fpm/fastcgi.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/fpm/fastcgi.php) asks PHP-FPM
directly for the pages nginx does not route.

The tests of a `road-runner` image need a real RoadRunner worker. `road-runner.bats` installs the Composer packages of
[`tests/road-runner/composer.json`](https://github.com/yii2-extensions/docker-images/blob/main/tests/road-runner/composer.json)
(`roadrunner/http` and `nyholm/psr7`) once per run with the image's own Composer, and each test copies the fixture with
those packages in `vendor/` and
[`tests/road-runner/worker.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/road-runner/worker.php)
as its `public/index.php`, the entry script that the image's RoadRunner configuration runs. The tests then talk HTTP to
RoadRunner on port 8080, as a user would.

The tests of a `frankenphp` image talk HTTP to FrankenPHP on port 8080. Most serve the fixture as it is, in the classic
mode; those of the worker mode copy
[`tests/frankenphp/worker.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/frankenphp/worker.php)
over its `public/index.php` and move the fixture's front controller to `public/fixture.php`, which the worker runs for
each request. Both use
[`tests/frankenphp/slow.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/frankenphp/slow.php),
whose slow requests may last longer than the grace period of `docker stop`.

The output has one line per test: `ok`, `not ok`, or `ok ... # skip` with the reason for a test that does not apply to
the flavor or the variant. Below a failing test bats prints the failing line, what was expected and what was observed,
and the last log lines of each container the test started. Every container, network and derived image is named
`image-contract-<run id>-...` and removed after its test; no other Docker resource is touched, apart from the build
cache that the derived build leaves, as any build does.

In CI, the build workflow builds every PHP version on `linux/amd64` and `linux/arm64`, one job per version and
architecture that builds the images of every flavor together (they share their extension stages), loads them on the
runner with their file times rewritten to `SOURCE_DATE_EPOCH` as a release pushes them (reproducible layers, see
[Tags](../README.md#tags)), and runs the suite against each flavor and variant; a failing test fails the build. The
exception is an experimental PHP version, a release candidate whose `base` in `docker-bake.hcl` differs from its version
(there is none at present): its jobs may fail without failing the workflow (`continue-on-error` in `bake.yml`) and its
images are never published, so a passing workflow says nothing about its tests; read its jobs. A version with its own
extension lists in `docker-bake.hcl`, such as PHP 8.6, is tested against those lists. Each run receives the flavor, PHP
version and variant of its bake target, and the label tests compare them with the image's labels. The release workflow
pushes each image by digest, into the package of its flavor, with its SBOM and provenance attestations (a layer the
registry already holds is not uploaded again), pulls that digest and runs the suite against it, and pushes manifest
lists by digest only from the digests that passed; it fails when a planned or pushed manifest list holds any image or
attestation other than those of the tested digests of its own target. It reads each list back by its digest right after
pushing it; GHCR has answered such a read with "not found" for a list that appeared seconds later, so that one read is
made up to `BAKE_READ_ATTEMPTS` times in all (default 4: the first read and three retries), the first retry after
`BAKE_READ_RETRY_DELAY` seconds (default 2) and each further retry after twice the previous delay, with a warning per
retry, and a list that never appears still fails the job. It then signs those manifest lists (see
[Verify an image](../README.md#verify-an-image)), storing the signatures in the `signatures` package, one list at a
time, trying a failed signature again and skipping a list that an earlier run already signed, and only then moves the
tags to them, so no tag points to an unsigned list. Before any tag moves, the tag job verifies every signature again
without credentials, as a user does. GHCR creates a package private, so the first release that creates the `signatures`
package fails there with nothing tagged: make the package public in its settings, then run the failed `Tag` job again.
The registry build cache lives in the `buildcache` package, one tag per PHP version and architecture. Neither is an
image: they are packages of their own so that the page of each image package lists image tags only. bats-core is checked
out at a pinned commit; the scripts are `.github/scripts/bake-test.sh`, `.github/scripts/bake-merge.sh`,
`.github/scripts/release-sign.sh` and `.github/scripts/release-tag.sh`.

### What each test checks

#### `serving.bats`: serving the application over HTTP and HTTPS

Every test of this file applies to the `apache` flavor only.

| Test                                                                                          | Guarantee                                                                         |
| --------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------- |
| serves the application over HTTP on port 80                                                   | [Quick start](../README.md#quick-start)                                           |
| serves the application over HTTPS on port 443 with a generated self-signed certificate        | [Quick start](../README.md#quick-start), `SSL_AUTO_GENERATE` in [Configuration][] |
| speaks HTTP/2 over HTTPS                                                                      | [Configuration][] (`APACHE_SSL_ENABLED`: HTTPS with HTTP/2)                       |
| listens on the ports set by APACHE_HTTP_PORT and APACHE_HTTPS_PORT                            | [Configuration][], [Users and privileges][]                                       |
| serves HTTP only when APACHE_SSL_ENABLED is false                                             | [Apache and HTTPS][]                                                              |
| redirects HTTP to HTTPS with status 301 when APACHE_SSL_REDIRECT is true                      | [Apache and HTTPS][] (`localhost` to 8443, other hosts to 443)                    |
| redirects every host to APACHE_HTTPS_PORT when it is not 443                                  | [Apache and HTTPS][]                                                              |
| serves HTTPS with the certificate mounted at SSL_CERT_FILE and SSL_KEY_FILE                   | [Configuration][] ("To use your own certificate")                                 |
| serves HTTP only, and says why, when no certificate is mounted and SSL_AUTO_GENERATE is false | [Apache and HTTPS][] (HTTP only with a warning)                                   |
| serves HTTP only, and says why, when the --user cannot read the mounted key                   | [Upgrading from v1][] ("Runtime state moved to `/run/yii2`")                      |
| serves the document root set by APACHE_DOCUMENT_ROOT, with its published assets               | [Apache and HTTPS][], [Match the document root][]                                 |
| serves published assets, including directories named widgets and vendor                       | [Upgrading from v1][] ("Published assets are served")                             |
| denies hidden files such as .env in the document root                                         | Intended: `vhost-common.conf` denies hidden files in the document root            |
| passes PUT, PATCH and DELETE requests to the application                                      | [Upgrading from v1][] (`<LimitExcept>` removed)                                   |
| redirects GET and HEAD for a path with a trailing slash to the same URL path without it       | [Apache and HTTPS][] (trailing slash)                                             |
| passes other methods for a path with a trailing slash to the application, body included       | [Apache and HTTPS][] (trailing slash)                                             |
| redirects to the URL path under another application directory, document root or port          | [Apache and HTTPS][] (trailing slash), [Application directory][]                  |
| runs the entry script for a path after its name, as in Yii URLs that show the script name     | [Apache and HTTPS][] (`PATH_INFO`)                                                |
| runs no other file through the path after a script; a missing script reaches the application  | [Apache and HTTPS][] (`PATH_INFO`)                                                |

#### `health.bats`: health checks

Every test of this file applies to the `apache` flavor only; `fpm.bats` and `road-runner.bats` check the health checks
of `fpm` and `road-runner`.

| Test                                                                                                       | Guarantee                                                 |
| ---------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| reports healthy to Docker once Apache and PHP-FPM answer                                                   | [Health checks][]                                         |
| reports healthy to Docker within three seconds of answering, because it probes every second while starting | [Health checks][], [Health endpoints][] (start interval)  |
| answers /health with a JSON status document, with or without a trailing slash                              | [Health checks][], [Health endpoints][]                   |
| reports the PDO, intl and OPcache extensions as loaded in the health document                              | [Health endpoints][] (`checks`)                           |
| moves the public health endpoint to HEALTHCHECK_PATH                                                       | [Health endpoints][]                                      |
| refuses to start when HEALTHCHECK_PATH is not an absolute URL path                                         | [Health endpoints][]                                      |
| hands /health to the application when ENABLE_HEALTH_ENDPOINT is false                                      | [Health endpoints][]                                      |
| refuses the internal /\_\_health endpoint to clients outside the container                                 | [Health checks][], [Health endpoints][]                   |
| fails the healthcheck while PHP-FPM is stopped and passes it again once PHP-FPM is back                    | [Health checks][]                                         |
| serves the PHP-FPM status and ping pages to loopback only when ENABLE_FPM_STATUS is true                   | [PHP-FPM status](../docs/configuration.md#php-fpm-status) |

#### `users.bats`: users, privileges and file ownership

| Test                                                                                                       | Guarantee                                                                      | Flavors  |
| ---------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ | -------- |
| runs the whole stack as www-data by default                                                                | [Users and privileges][]                                                       | `apache` |
| runs the whole stack as any --user UID:GID, which needs no account in the image                            | [Users and privileges][]                                                       | `apache` |
| creates runtime/, web/assets/ and vendor/ owned by the --user in a bind-mounted project                    | [Quick start](../README.md#quick-start)                                        | `apache` |
| names the remedy when the --user cannot write the application directory                                    | [Users and privileges][]                                                       | all      |
| starts as root with --user root and runs the Apache and PHP-FPM workers as www-data                        | [Users and privileges][]                                                       | `apache` |
| hands runtime/ and web/assets/ to www-data in root mode                                                    | [Startup sequence][]                                                           | `apache` |
| keeps the generated private key readable by root only in root mode                                         | [Users and privileges][]                                                       | `apache` |
| stops with the remedy when a non-root user cannot bind the configured port                                 | [Users and privileges][]                                                       | `apache` |
| ships without sudo or gosu                                                                                 | [Upgrading from v1][] ("No `sudo`, `gosu`")                                    | all      |
| keeps everything under /etc/apache2 owned by root                                                          | [Upgrading from v1][] ("`/etc/apache2` and `/etc/apache2/ssl` belong to root") | `apache` |
| gives composer and npm a private home for a --user UID, through the entrypoint and in docker exec          | [Users and privileges](configuration.md#users-and-privileges)                  | all      |
| keeps the Composer home of www-data, the default user, and gives its npm a private home                    | [Users and privileges](configuration.md#users-and-privileges)                  | all      |
| keeps root's own homes in root mode, and gives www-data a private home for the Composer install at startup | [Users and privileges](configuration.md#users-and-privileges)                  | all      |

#### `startup.bats`: startup preparation

| Test                                                                                                        | Guarantee                                               | Flavors       |
| ----------------------------------------------------------------------------------------------------------- | ------------------------------------------------------- | ------------- |
| creates runtime/ and web/assets/ before it runs a command, and web/uploads/ only through CUSTOM_DIRECTORIES | [Startup sequence][], [Composer and console commands][] | `apache`      |
| says in its banner that YII_ENV and YII_DEBUG are not set, and names their values when they are             | [Startup sequence][]                                    | all           |
| dev: runs composer install at startup when vendor/ is missing                                               | [Composer][], [Quick start](../README.md#quick-start)   | all but `cli` |
| prod: skips composer install at startup unless SKIP_COMPOSER_INSTALL is false                               | [Variants][], [Composer][]                              | all           |
| continues after a failed composer install unless FAIL_ON_COMPOSER_ERROR is true                             | [Composer][], [Upgrading from v1][]                     | all           |
| runs no migrations unless YII_RUN_MIGRATIONS is true                                                        | [Yii migrations][]                                      | all           |
| runs yii migrate as the container user when YII_RUN_MIGRATIONS is true                                      | [Yii migrations][]                                      | all           |
| runs yii migrate as www-data in root mode                                                                   | [Yii migrations][]                                      | all           |
| stops when a migration fails, because FAIL_ON_MIGRATION_ERROR defaults to true                              | [Yii migrations][], [Upgrading from v1][]               | all           |
| waits for a DB\_\*\_HOST service and continues after the timeout unless FAIL_ON_SERVICE_TIMEOUT is true     | [Service wait][]                                        | all           |

#### `application.bats`: the application directory

| Test                                                                                                          | Guarantee                                                                         | Flavors          |
| ------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------- | ---------------- |
| serves the application from APP_PUBLIC_DIR under APP_BASE_DIR, with its published assets                      | [Application directory][], [Configuration][]                                      | `apache`         |
| serves the application from APP_PUBLIC_DIR under APP_BASE_DIR as www-data by default                          | [Application directory][]                                                         | `apache`         |
| prepares APP_BASE_DIR as the --user: runtime/, assets/ of APP_PUBLIC_DIR, Composer, migrations                | [Application directory][], [Startup sequence][], [Composer][], [Yii migrations][] | all              |
| prepares APP_BASE_DIR as www-data by default: runtime/, assets/ of APP_PUBLIC_DIR, Composer, migrations       | [Application directory][], [Startup sequence][], [Composer][], [Yii migrations][] | all              |
| keeps /var/www/app and web/ when APP_BASE_DIR and APP_PUBLIC_DIR are removed from the container environment   | [Application directory][] (accepted values)                                       | `apache`         |
| keeps /app and public/ when APP_BASE_DIR and APP_PUBLIC_DIR are removed from the container environment        | [Application directory][] (accepted values)                                       | all but `apache` |
| serves APACHE_DOCUMENT_ROOT instead of APP_PUBLIC_DIR when it is set to another directory                     | [Application directory][] (document root), [Apache and HTTPS][]                   | `apache`         |
| refuses to start when APP_BASE_DIR is not an absolute path, and names the remedy                              | [Application directory][] (accepted values)                                       | all              |
| refuses to start when APP_PUBLIC_DIR leads outside APP_BASE_DIR, and names the remedy                         | [Application directory][] (accepted values)                                       | all              |
| serves an application whose paths use dots, underscores, hyphens and a nested public directory                | [Application directory][] (accepted values)                                       | `apache`         |
| refuses to start when APP_BASE_DIR or APP_PUBLIC_DIR has a character other than letters, digits, . \_ - and / | [Application directory][] (accepted values)                                       | all              |

#### `php.bats`: PHP and the tools of each variant

| Test                                                                                                                   | Guarantee                                                             | Flavors                       |
| ---------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- | ----------------------------- |
| runs the PHP version the image is built for                                                                            | [Tags](../README.md#tags)                                             | all                           |
| loads every PHP extension of its variant                                                                               | [Variants][]                                                          | all                           |
| leaves the optional extensions out of every variant, for install-extensions to add                                     | [Variants][], [Optional extensions][]                                 | all                           |
| prod: does not load Xdebug                                                                                             | [Variants][]                                                          | all                           |
| prod: compiles assert() calls out, so they cost nothing and never fail a request                                       | [Variants][]                                                          | all                           |
| dev: executes assert() calls and throws AssertionError when one fails                                                  | [Variants][]                                                          | all                           |
| prod: serves requests without OPcache timestamp checks, with the tracing JIT and HTTPS-only session cookies            | [Variants][]                                                          | `apache`, `fpm`               |
| dev: serves requests with OPcache revalidating every file and the JIT disabled                                         | [Variants][]                                                          | `apache`, `fpm`               |
| dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to commands, Xdebug's defaults when unset | [Xdebug][]                                                            | all                           |
| dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to web requests and docker exec           | [Xdebug][]                                                            | `apache`, `fpm`, `frankenphp` |
| accepts the Xdebug variables without a startup warning, also where Xdebug is not loaded                                | [Xdebug][]                                                            | all                           |
| reads and writes PNG, JPEG, WebP and GIF with Imagick, and ships without Ghostscript                                   | [Extending the image][] (Ghostscript is not included)                 | all                           |
| reports the errors of PHP_ERROR_REPORTING in web requests, every level but deprecations by default                     | [PHP][] (`PHP_ERROR_REPORTING`)                                       | `apache`, `fpm`, `frankenphp` |
| applies a custom PHP_ERROR_REPORTING to web requests, and refuses a value that is not an error level                   | [PHP][] (`PHP_ERROR_REPORTING`)                                       | `apache`, `fpm`, `frankenphp` |
| displays PHP errors with PHP_DISPLAY_ERRORS=1 until the application turns display_errors off, as Yii does              | [PHP][] (`PHP_DISPLAY_ERRORS`)                                        | `apache`, `fpm`, `frankenphp` |
| applies PHP_MEMORY_LIMIT to web requests                                                                               | [Configuration][], [PHP][]                                            | `apache`, `fpm`, `frankenphp` |
| blocks the shell functions of PHP_DISABLE_FUNCTIONS in web requests, not in the CLI                                    | [PHP][]                                                               | `apache`, `fpm`, `frankenphp` |
| applies a custom PHP_DISABLE_FUNCTIONS to web requests                                                                 | [PHP][]                                                               | `apache`, `fpm`, `frankenphp` |
| starts with the defaults of its PHP files when every PHP variable they read is removed from the environment            | [PHP][], [PHP-FPM pool][]                                             | all but `road-runner`         |
| writes the default of each PHP variable once: a fallback in its file, or an image variable without one                 | Intended; one written default per variable ([PHP][])                  | all                           |
| applies PHP_MEMORY_LIMIT and PHP_DATE_TIMEZONE to commands and docker exec, and no other PHP setting variable          | [PHP][] (commands)                                                    | all                           |
| stops PHP-FPM at startup with a pool variable that is not a valid value, and says which                                | [PHP-FPM pool][]                                                      | `apache`, `fpm`               |
| starts PHP and PHP-FPM without startup warnings                                                                        | Intended; derived images get the same check ([Extending the image][]) | `apache`, `fpm`               |
| includes Composer                                                                                                      | [Variants][]                                                          | all                           |
| dev: includes Node.js 24 and npm                                                                                       | [Variants][]                                                          | all                           |
| prod: ships without Node.js and npm                                                                                    | [Variants][], [Upgrading from v1][]                                   | all                           |
| ships without a compiler toolchain or the PHP source                                                                   | [Extending the image][]                                               | all                           |
| resolves the shared libraries of every program and extension it ships, through the image's loader cache                | Intended; the build checks the same before the image is exported      | all                           |

#### `responses.bats`: responses pass through as the application sends them

Every test of this file applies to the `apache` flavor only.

| Test                                                                                     | Guarantee                                                  |
| ---------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| passes an application error status and its body through unchanged                        | [Apache and HTTPS][] (error response bodies)               |
| names only Apache in its Server header and sends no X-Powered-By, even with PHP_EXPOSE=1 | [Apache and HTTPS][], [PHP][] (`PHP_EXPOSE`)               |
| keeps the cookies the application sets, with their attributes                            | [Apache and HTTPS][] (cookie attributes)                   |
| keeps the Content-Security-Policy the application sends                                  | [Apache and HTTPS][] (an application CSP takes precedence) |
| adds upgrade-insecure-requests to the default Content-Security-Policy over HTTPS only    | [Apache and HTTPS][] (default CSP)                         |
| adds no cache lifetime to dynamic responses                                              | [Apache and HTTPS][] (dynamic JSON cache policy)           |
| gives images, CSS, JavaScript and fonts a one-year cache lifetime by default             | [Apache and HTTPS][] (static cache lifetimes)              |
| has browsers revalidate static files at APACHE_STATIC_CACHE_MAX_AGE=0, answering 304     | [Apache and HTTPS][] (static cache lifetimes)              |
| gives images, CSS, JavaScript and fonts the lifetime of APACHE_STATIC_CACHE_MAX_AGE      | [Apache and HTTPS][] (static cache lifetimes)              |
| refuses an APACHE_STATIC_CACHE_MAX_AGE that is not a number of seconds, with a remedy    | [Apache and HTTPS][] (static cache lifetimes)              |
| keeps the one-year lifetime when APACHE_STATIC_CACHE_MAX_AGE is empty or removed         | [Apache and HTTPS][] (static cache lifetimes)              |
| answers 304 to revalidations of Brotli and gzip answers, over HTTP/1.1 and HTTP/2        | [Apache and HTTPS][] (static cache lifetimes)              |
| sends the default Content-Security-Policy and Permissions-Policy with single spaces      | [Apache and HTTPS][] (default CSP)                         |

#### `logs-and-stop.bats`: logs and stopping

Every test of this file applies to the `apache` flavor only; `fpm.bats`, `cli.bats` and `road-runner.bats` check the
logs and the stop of the other flavors.

| Test                                                                                                    | Guarantee                                                                 |
| ------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| writes every request to standard output as one JSON access log line                                     | [Apache and HTTPS][] (`APACHE_ACCESS_LOG`, JSON access logs)              |
| keeps served health requests out of the access log                                                      | [Health endpoints][]                                                      |
| writes no log files inside the container, even as root                                                  | [Upgrading from v1][] ("nothing is logged to files inside the container") |
| discards the request log of PHP-FPM by default, and writes it to standard error with PHP_FPM_ACCESS_LOG | [PHP-FPM pool][]                                                          |
| stops cleanly within the 10-second grace period of docker stop                                          | [Stopping][], README [Stopping](../README.md#stopping)                    |
| lets a request in flight finish before it stops, within the grace period, in each privilege mode        | [Stopping][], README [Stopping](../README.md#stopping)                    |
| stops within the grace period when a request outlasts APACHE_GRACEFUL_SHUTDOWN_TIMEOUT                  | [Stopping][]                                                              |
| lets a running request finish when PHP-FPM alone is stopped while Apache serves                         | [Stopping][] (PHP-FPM alone)                                              |
| declares SIGTERM, on which supervisord stops Apache and PHP-FPM gracefully, as its stop signal          | [Stopping][]                                                              |

#### `extending.bats`: extending the image

Every test of this file applies to every flavor. The derived image adds two optional extensions, `tidy`, which PHP
bundles, and `yaml` from PECL; a PHP 8.6 image gets `tidy` only, as `yaml` does not build on PHP 8.6 yet.
`CONTRACT_OPTIONAL_EXTENSIONS` names other extensions instead: the weekly `optional-extensions` workflow installs
`oci8 pdo_oci` and `pdo_sqlsrv sqlsrv` that way in a derived image of the latest published `prod` image
(`apache:latest`) and checks that they load. It runs every Tuesday and on demand; no pull request or release waits for
it, and a failure fails that workflow only, as the vendors' downloads (Oracle Instant Client, Microsoft ODBC Driver) are
outside the repository's control.

| Test                                                                                                | Guarantee                                        |
| --------------------------------------------------------------------------------------------------- | ------------------------------------------------ |
| install-extensions adds optional extensions, bundled and from PECL, and removes the toolchain again | [Extending the image][], [Optional extensions][] |
| install-extensions refuses to run without root and says what to add to the Dockerfile               | [Extending the image][]                          |

#### `hooks.bats`: startup hooks of derived images

Every test of this file applies to every flavor.

| Test                                                                                                         | Guarantee                                  |
| ------------------------------------------------------------------------------------------------------------ | ------------------------------------------ |
| runs the \*.sh hooks of /etc/entrypoint.d in version order, as www-data or as the --user, before the command | [Startup hooks][], [Extending the image][] |
| passes the command of docker run to the hooks as arguments                                                   | [Startup hooks][]                          |
| stops the startup when a hook fails, and names the hook                                                      | [Startup hooks][]                          |
| runs the hooks of a derived image as root in root mode                                                       | [Startup hooks][] (as which user)          |
| follows a symlinked /etc/entrypoint.d and hooks that link to files of root, in each privilege mode           | [Startup hooks][] (which, root mode)       |
| refuses in root mode the hooks of a directory that root does not own, links to files of root included        | [Startup hooks][] (root mode)              |
| runs a hook that links to a file another user can change, except in root mode                                | [Startup hooks][] (root mode)              |
| ships /etc/entrypoint.d empty and owned by root                                                              | [Startup hooks][], [Extending the image][] |

#### `labels.bats`: image labels

| Test                                                                                                          | Guarantee        | Flavors  |
| ------------------------------------------------------------------------------------------------------------- | ---------------- | -------- |
| carries the OCI title, description, source, documentation, licenses, vendor, version and base image labels    | [Image labels][] | all      |
| names its PHP version and variant under the io.github.yii2-extensions namespace and under the earlier keys    | [Image labels][] | `apache` |
| names its Apache and Debian versions under the io.github.yii2-extensions namespace and under the earlier keys | [Image labels][] | `apache` |
| names its flavor, PHP version, variant and Debian version under the io.github.yii2-extensions namespace       | [Image labels][] | all      |

#### `fpm.bats`: the `fpm` flavor behind a web server

Every test of this file applies to the `fpm` flavor only.

| Test                                                                                                                | Guarantee                                                      |
| ------------------------------------------------------------------------------------------------------------------- | -------------------------------------------------------------- |
| serves the application from /app/public to a web server in another container, through FastCGI on port 9000          | [Flavors][], [PHP-FPM behind nginx][]                          |
| passes YII_ENV and YII_DEBUG of the container to PHP                                                                | [PHP-FPM pool][] (`clear_env = no`)                            |
| reports healthy to Docker once PHP-FPM answers its ping page over FastCGI                                           | [Health checks][], [PHP-FPM health check][]                    |
| reports healthy to Docker within three seconds of answering, because it probes every second while starting          | [Health checks][] (start interval)                             |
| fails the healthcheck, and says why, when PHP-FPM does not run                                                      | [PHP-FPM health check][]                                       |
| answers the ping page to FastCGI clients, and the status page only when ENABLE_FPM_STATUS is true                   | [PHP-FPM status][]                                             |
| refuses to start when PHP_FPM_PING_PATH is empty or not an absolute URL path, and names the remedy                  | [PHP-FPM health check][]                                       |
| accepts a PHP_FPM_PING_PATH of up to 1024 characters for the health check, and refuses a longer one                 | [PHP-FPM health check][]                                       |
| runs PHP-FPM as www-data by default, and as any --user UID:GID, which needs no account in the image                 | [Users and privileges][]                                       |
| starts as root with --user root and runs the PHP-FPM workers as www-data                                            | [Users and privileges][]                                       |
| creates runtime/, public/assets/ and vendor/ owned by the --user in a project bind-mounted at /app, and no uploads/ | [PHP-FPM behind nginx][], [Startup sequence][], [Composer][]   |
| hands runtime/ and public/assets/ to www-data in root mode                                                          | [Startup sequence][]                                           |
| serves an application moved with APP_BASE_DIR and a nested APP_PUBLIC_DIR, and prepares it there                    | [Application directory][]                                      |
| writes the request log of PHP-FPM to standard error, without the health check's requests                            | [PHP-FPM behind a web server][], [PHP-FPM pool][]              |
| writes the PHP errors of web requests to standard error                                                             | [PHP][] (`PHP_ERROR_LOG`, `PHP_ERROR_REPORTING`)               |
| runs the startup hooks of /etc/entrypoint.d without arguments before PHP-FPM starts                                 | [Startup hooks][]                                              |
| declares SIGQUIT, on which PHP-FPM lets the requests in flight finish, as its stop signal                           | [Stopping][] (`fpm`)                                           |
| stops cleanly within the 10-second grace period of docker stop                                                      | [Stopping][] (`fpm`), README [Stopping](../README.md#stopping) |
| lets a request in flight finish before it stops, within the grace period, in each privilege mode                    | [Stopping][] (`fpm`), README [Stopping](../README.md#stopping) |
| stops within the grace period when a request outlasts PHP_FPM_PROCESS_CONTROL_TIMEOUT                               | [Stopping][] (`fpm`)                                           |
| refuses to start when PHP_FPM_PROCESS_CONTROL_TIMEOUT is not a number of seconds, and names the remedy              | [Stopping][] (`fpm`)                                           |

#### `cli.bats`: the `cli` flavor and its commands

Every test of this file applies to the `cli` flavor only.

| Test                                                                                                       | Guarantee                                                                 |
| ---------------------------------------------------------------------------------------------------------- | ------------------------------------------------------------------------- |
| runs the command given to docker run in /app and exits with its exit status                                | [Console commands and queue workers][]                                    |
| keeps standard output for the command, its own startup messages go to standard error                       | [Console commands and queue workers][], [Startup hooks][]                 |
| runs ./yii commands of the application as the container user                                               | [Console commands and queue workers][], [Composer and console commands][] |
| starts the interactive PHP shell by default, which ends at once without a terminal                         | [Console commands and queue workers][], [Composer and console commands][] |
| runs the command as www-data by default, as any --user UID:GID, and as root with --user root               | [Users and privileges][]                                                  |
| creates runtime/ and public/assets/ owned by the --user in a project bind-mounted at /app, and no uploads/ | [Startup sequence][], [Application directory][]                           |
| runs no composer install at startup in any variant unless SKIP_COMPOSER_INSTALL is false                   | [Composer][], [Configuration][]                                           |
| keeps every PHP function available to commands, whatever PHP_DISABLE_FUNCTIONS says                        | [PHP][]                                                                   |
| runs the command under tini, the container's main process, and declares SIGTERM as its stop signal         | [Stopping][] (`cli`), [Health checks][] (`cli`)                           |
| ends a long-running command on docker stop at once, passing SIGTERM on to it                               | [Stopping][] (`cli`), README [Stopping](../README.md#stopping)            |
| lets a command that handles SIGTERM, such as a queue worker, finish its work and exit with its own status  | [Stopping][] (`cli`), [Console commands and queue workers][]              |

#### `road-runner.bats`: the `road-runner` flavor and its RoadRunner worker

Every test of this file applies to the `road-runner` flavor only.

| Test                                                                                                          | Guarantee                                                              |
| ------------------------------------------------------------------------------------------------------------- | ---------------------------------------------------------------------- |
| serves the application from /app on port 8080 through a RoadRunner worker, as the --user                      | [Flavors][], [RoadRunner][]                                            |
| passes YII_ENV and YII_DEBUG of the container to the workers                                                  | [RoadRunner][]                                                         |
| serves the files of public/ itself, and passes .php and .htaccess paths to the worker instead of their source | [RoadRunner][] (the image's configuration)                             |
| loads the sockets extension, which the Composer packages of a RoadRunner worker require                       | [Flavors][], [RoadRunner][]                                            |
| names its RoadRunner version in a label, the version of the rr it ships                                       | [Image labels][], [RoadRunner][]                                       |
| runs the workers with OPcache and with PHP errors logged on standard error, never displayed                   | [RoadRunner][] (workers)                                               |
| dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to the workers and docker exec   | [Xdebug][], [RoadRunner][] (workers)                                   |
| keeps serving when the application raises a PHP warning before its worker starts, and logs the warning        | [RoadRunner][] (workers)                                               |
| reads the PHP settings of the requests in its workers, and keeps their errors on standard error, once         | [PHP][], [RoadRunner][] (workers)                                      |
| writes a log line per request and the PHP errors of requests to standard error                                | [RoadRunner][] (logs)                                                  |
| reports healthy to Docker once a worker is ready, asking RoadRunner's status plugin                           | [Health checks][], [RoadRunner][] (health check)                       |
| reports healthy to Docker within three seconds of serving, because it probes every second while starting      | [Health checks][] (start interval)                                     |
| asks RoadRunner's status plugin for HEALTHCHECK_PATH, and fails when the plugin does not serve it             | [Health checks][], [RoadRunner][] (health check)                       |
| fails the healthcheck, and says why, when RoadRunner does not run                                             | [RoadRunner][] (health check)                                          |
| fails the healthcheck while no worker can start, and passes it again once one can                             | [Health checks][], [RoadRunner][] (workers)                            |
| stops at startup, and says why, when its workers cannot start                                                 | [RoadRunner][] (workers)                                               |
| runs RoadRunner and its workers as www-data by default, and as any --user UID:GID                             | [Users and privileges][]                                               |
| starts as root with --user root and runs RoadRunner and its workers as www-data                               | [Users and privileges][]                                               |
| serves with a read-only root filesystem, writing nothing outside the application but /tmp and /run/yii2       | [Users and privileges][]                                               |
| runs the workers of a public directory whose name starts with a hyphen                                        | [RoadRunner][] (configuration file)                                    |
| uses the image's configuration without a .rr.yaml, listening where ROADRUNNER_HTTP_ADDRESS says               | [RoadRunner][] (configuration file)                                    |
| uses the application's .rr.yaml, which reads the image's variables, and logs which file it uses               | [RoadRunner][] (configuration file)                                    |
| uses an application's .rr.yaml as it is: a hardcoded address stays, and the healthcheck says why it fails     | [RoadRunner][] (configuration file, health check)                      |
| uses the file ROADRUNNER_CONFIG names, and refuses to start when it names no file                             | [RoadRunner][]                                                         |
| keeps the defaults of its variables when they are removed from the container environment                      | [RoadRunner][] (configuration file)                                    |
| serves its RPC on port 6001 of the loopback address and logs JSON lines, the defaults of its variables        | [RoadRunner][]                                                         |
| serves its RPC where ROADRUNNER_RPC_ADDRESS says and logs in the mode ROADRUNNER_LOG_MODE names               | [RoadRunner][]                                                         |
| refuses an invalid address, grace period, log mode or HEALTHCHECK_PATH at startup, and names the remedy       | [RoadRunner][]                                                         |
| bounds a stop at ROADRUNNER_GRACE_PERIOD plus two seconds unless ROADRUNNER_STOP_TIMEOUT says otherwise       | [RoadRunner][], [Stopping][] (`road-runner`)                           |
| refuses a ROADRUNNER_STOP_TIMEOUT that is not a number of seconds or shorter than ROADRUNNER_GRACE_PERIOD     | [RoadRunner][], [Stopping][] (`road-runner`)                           |
| derives the bound of the stop from the longest grace period it accepts                                        | [Stopping][] (`road-runner`)                                           |
| runs the startup hooks of /etc/entrypoint.d without arguments before RoadRunner starts                        | [Startup hooks][]                                                      |
| runs RoadRunner under tini, declares SIGTERM as its stop signal and probes its health every second at start   | [Stopping][] (`road-runner`), [Health checks][]                        |
| stops cleanly within the 10-second grace period of docker stop                                                | [Stopping][] (`road-runner`), README [Stopping](../README.md#stopping) |
| lets a request in flight finish before it stops, within the grace period, in each privilege mode              | [Stopping][] (`road-runner`), README [Stopping](../README.md#stopping) |
| lets a request that outlasts ROADRUNNER_GRACE_PERIOD, not ROADRUNNER_STOP_TIMEOUT, finish, then exits with 1  | [Stopping][] (`road-runner`)                                           |
| cuts a request that outlasts ROADRUNNER_STOP_TIMEOUT, says so and exits with 143, in each privilege mode      | [Stopping][] (`road-runner`), README [Stopping](../README.md#stopping) |
| waits for a running request however long it takes with ROADRUNNER_STOP_TIMEOUT=0, until docker stop kills it  | [Stopping][] (`road-runner`)                                           |
| runs a one-off command under tini, without the stop bound of RoadRunner, so SIGTERM ends it at once           | [Stopping][] (`road-runner`)                                           |

#### `frankenphp.bats`: the `frankenphp` flavor in its classic and worker modes

Every test of this file applies to the `frankenphp` flavor only.

| Test                                                                                                          | Guarantee                                          |
| ------------------------------------------------------------------------------------------------------------- | -------------------------------------------------- |
| serves the application from /app on port 8080 in the classic mode by default, as the --user                   | [Flavors][], [FrankenPHP][]                        |
| passes YII_ENV and YII_DEBUG of the container to PHP                                                          | [Flavors][], [FrankenPHP][]                        |
| serves the files of public/ itself and every other path through the entry script, with path info              | [FrankenPHP][] (what the image's Caddyfile serves) |
| refuses hidden files and every PHP file but the entry script, and serves /.well-known/                        | [FrankenPHP][] (what the image's Caddyfile serves) |
| sends the default security headers, no Server or X-Powered-By header, and compresses what clients accept      | [FrankenPHP][] (what the image's Caddyfile serves) |
| serves HTTP/2 without TLS to a client that asks for it with prior knowledge                                   | [FrankenPHP][] (what the image's Caddyfile serves) |
| serves on the port FRANKENPHP_HTTP_PORT names                                                                 | [Flavors][], [FrankenPHP][]                        |
| worker mode: boots the entry script once per worker and serves request after request with it                  | [FrankenPHP][] (worker mode)                       |
| worker mode, dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to the workers      | [Xdebug][], [FrankenPHP][] (worker mode)           |
| worker mode: starts twice as many workers as CPUs unless FRANKENPHP_WORKER_COUNT says otherwise               | [FrankenPHP][] (worker mode)                       |
| worker mode: answers a request that arrives while the workers boot, once they have booted                     | [FrankenPHP][] (worker mode)                       |
| worker mode: stops, and says why, when the workers cannot boot                                                | [FrankenPHP][] (worker mode)                       |
| worker mode: refuses to start without the entry script, and names the remedy                                  | [FrankenPHP][] (worker mode)                       |
| worker mode: restarts the workers through the admin API on the Unix socket FRANKENPHP_ADMIN_ADDRESS names     | [FrankenPHP][] (worker mode)                       |
| worker mode: restarts a worker after FRANKENPHP_MAX_REQUESTS requests                                         | [FrankenPHP][] (worker mode)                       |
| classic mode: a worker script answers 500, because frankenphp_handle_request() needs the worker mode          | [FrankenPHP][] (worker mode)                       |
| reports healthy to Docker, answering HEALTHCHECK_PATH to the container itself, without PHP                    | [Health checks][], [FrankenPHP][] (health check)   |
| reports healthy to Docker within three seconds of serving, because it probes every second while starting      | [Health checks][], [FrankenPHP][] (health check)   |
| answers the HEALTHCHECK_PATH it is given, and passes the path to the application for other clients            | [Health checks][], [FrankenPHP][] (health check)   |
| fails the healthcheck, and says why, when FrankenPHP does not run                                             | [Health checks][], [FrankenPHP][] (health check)   |
| runs FrankenPHP as www-data by default, and as any --user UID:GID, storing PHP sessions in /run/yii2/sessions | [Users and privileges][]                           |
| starts as root with --user root and runs FrankenPHP as www-data, storing PHP sessions in /run/yii2/sessions   | [Users and privileges][]                           |
| serves read-only as any user, logging no error, without capabilities and with no-new-privileges when not root | [Users and privileges][]                           |
| keeps the FrankenPHP binary free of file capabilities                                                         | [Users and privileges][]                           |
| uses the image's Caddyfile without one of the application, and says so                                        | [FrankenPHP][] (Caddyfile)                         |
| uses the application's Caddyfile, which reads the image's variables, and logs which file it uses              | [FrankenPHP][] (Caddyfile)                         |
| uses an application's Caddyfile as it is: a hardcoded port stays, and the healthcheck says why it fails       | [Health checks][], [FrankenPHP][] (health check)   |
| uses the Caddyfile FRANKENPHP_CADDYFILE names, and refuses to start when it names no file                     | [FrankenPHP][] (Caddyfile)                         |
| ignores the variables of the upstream image that its Caddyfile does not read, and says what to set instead    | [FrankenPHP][] (Caddyfile)                         |
| keeps the defaults of its variables when they are removed from the container environment                      | [FrankenPHP][] (Caddyfile)                         |
| restores the defaults of the image environment, the values its Caddyfile reads                                | [FrankenPHP][] (Caddyfile)                         |
| refuses an invalid port, mode, worker count, restart count, admin address, stop bound or HEALTHCHECK_PATH     | [Health checks][], [FrankenPHP][] (health check)   |
| keeps Caddy's admin API off by default and serves it on a loopback address FRANKENPHP_ADMIN_ADDRESS names     | [FrankenPHP][] (admin API)                         |
| runs the startup hooks of /etc/entrypoint.d without arguments before FrankenPHP starts                        | [Startup hooks][]                                  |
| names its FrankenPHP version and upstream image in labels, the version of the frankenphp it ships             | [FrankenPHP][] (Caddyfile)                         |
| runs a thread-safe PHP, and starts with no warning but the one that says the admin API is off                 | [FrankenPHP][] (admin API)                         |
| writes the PHP errors of requests to the log as JSON lines, not into the answer                               | [FrankenPHP][] (logs)                              |
| applies the PHP settings of the requests to FrankenPHP only, and keeps the variant's on the command line      | [FrankenPHP][] (PHP settings)                      |
| runs an Imagick operation in a request, with one ImageMagick thread                                           | [FrankenPHP][] (PHP settings)                      |
| runs FrankenPHP under tini, declares SIGTERM as its stop signal and probes its health every second at start   | [Stopping][] (`frankenphp`)                        |
| stops cleanly within the 10-second grace period of docker stop                                                | [Stopping][] (`frankenphp`)                        |
| lets a request in flight finish before it stops, in each privilege mode and in both modes                     | [Stopping][] (`frankenphp`)                        |
| lets a request that ends just before FRANKENPHP_STOP_TIMEOUT finish, and exits with 0                         | [Stopping][] (`frankenphp`)                        |
| cuts a request that outlasts FRANKENPHP_STOP_TIMEOUT, says so and exits with 143, in each privilege mode      | [Stopping][] (`frankenphp`)                        |
| waits for a running request however long it takes with FRANKENPHP_STOP_TIMEOUT=0, until docker stop kills it  | [Stopping][] (`frankenphp`)                        |
| runs a one-off command under tini, without the stop bound of FrankenPHP, so SIGTERM ends it at once           | [Stopping][] (`frankenphp`)                        |

### Write a test

- Put it in the file of its topic, name it with the behavior as a sentence, and keep its body to a few statements: start
  a container with the helpers, then assert.
- `start_app` starts the image as the README quick start does (host user, fixture mounted, ports published) and waits
  until it is ready; `start_container` starts the image as it is; `run_app` and `run_container` run a one-off command or
  a startup that must fail; `run_in_image` runs one command without the entrypoint. Arguments of the form `NAME=value`
  are container environment variables, anything else goes to `docker run`.
- The fixture is mounted at the image's default application directory (`APP_TARGET`: `/var/www/app` for `apache`, `/app`
  otherwise), with its public directory named after the image's default (`APP_PUBLIC`: `web/` for `apache`, `public/`
  otherwise); `APP_TARGET=/app start_app APP_BASE_DIR=/app` mounts it elsewhere. `share_app` makes the copy writable for
  the image's own `www-data`, and the test cleanup hands what it created back.
- For an `fpm` image, `start_app` and `start_container` also start the nginx web tier on a network of the test and set
  `HTTP_URL` to it, so the request helpers work the same for both web flavors. For a `road-runner` image they publish
  port 8080 (or the port of `ROADRUNNER_HTTP_ADDRESS`) only; the application needs the worker of `road-runner.bats`. For
  a `frankenphp` image they publish port 8080 (or `FRANKENPHP_HTTP_PORT`) only, and the fixture serves as it is.
- `start_slow_request` sends a slow request and returns once PHP runs it (the fixture's marker, not a fixed wait);
  `finish_slow_request` collects its answer, and `stop_during_slow_request` stops the container in between.
- Use `only_for_variants prod` (or `dev`) for a behavior of one variant only, and `only_for_flavors apache` (or
  `apache fpm`) for a behavior of some flavors only; a file whose every test belongs to one flavor calls it in `setup`.

### The fixture

[`tests/fixture/`](https://github.com/yii2-extensions/docker-images/tree/main/tests/fixture) is a minimal application
shaped like a Yii one, without dependencies, so Composer runs offline:

- `composer.json`: an empty project.
- `web/index.php` and `web/.htaccess`: the front controller and its rewrite rules. It answers every routed request with
  JSON describing the request, the user that ran it, `YII_ENV`, `YII_DEBUG` and the effective PHP settings; it runs
  `slow.php` for `/slow`, for a web server that executes the entry script only, raises a PHP warning with `?warn=NAME`,
  and turns `display_errors` off first with `?display_errors=0`, as Yii's error handler does. The tests of the `fpm`,
  `cli`, `road-runner` and `frankenphp` flavors rename `web/` to `public/`.
- `web/responses.php`: answers with an application error, cookies or its own Content-Security-Policy on request, for the
  checks that Apache passes them through.
- `web/slow.php`: answers after `?seconds=` (three by default) of sleeping, or of computing with `?busy=1`, which a
  signal cannot cut short; with `?marker=NAME` it first creates `/tmp/NAME.started`. It serves the checks that a request
  in flight finishes when the container or PHP-FPM stops.
- `fpm/nginx.conf` and `fpm/fastcgi.php`, next to the fixture: the web tier of the `fpm` tests and a FastCGI client for
  the pages it does not route.
- `road-runner/worker.php` and `road-runner/composer.json`, next to the fixture: the RoadRunner worker that replaces
  `public/index.php` in the `road-runner` tests, answering like the front controller (`/slow`, `?warn=NAME`, a warning
  before the worker loop with `FIXTURE_BOOT_WARNING=1`, a failing boot with `FIXTURE_WORKER_FAILS=1`), and its packages.
- `frankenphp/worker.php` and `frankenphp/slow.php`, next to the fixture: the FrankenPHP worker that replaces
  `public/index.php` in the worker-mode tests of `frankenphp.bats` and runs the fixture's front controller for each
  request, adding a header with the worker's boot id and the requests it has served (a failing boot with
  `FIXTURE_WORKER_FAILS=1`, a slow one with `FIXTURE_WORKER_BOOT_SECONDS`), and a copy of `slow.php` that accepts up to
  30 seconds, longer than the grace period of `docker stop`.
- `yii`: a stand-in for the Yii console script that prints the command it received and the user that ran it, and fails
  when `FIXTURE_MIGRATION_FAILS=1`.

## Registry cleanup

Every weekly rebuild leaves the previous digests of the rolling tags behind in each package. The `cleanup.yml` workflow
runs on Tuesdays, a day after the rebuild, and by hand, and handles every image repository of `docker-bake.hcl`, one
package per flavor, and the `buildcache` package (`.github/scripts/registry-cleanup.sh`). It does not handle the
`signatures` package: the signatures of removed digests stay there, a few kilobytes each.

- **Kept, whatever their age:** every tagged version (rolling tags, frozen `-vX.Y.Z` tags, `latest`, and the registry
  build cache tags `<php>-<arch>` of the `buildcache` package) and everything it reaches by digest: the platform image
  and attestation manifests of a manifest list and the entries of a nested index. A signature stored in the same package
  is kept with what it signs, both a cosign bundle that names it as its `subject` and the index under its referrers
  fallback tag `sha256-<hex>`, which GHCR uses as it has no referrers API. Frozen tags are never removed, so every
  release stays pullable.
- **Kept while young:** every version last updated within 14 days, with everything it reaches the same way. This
  protects a release in progress or being re-run (its lists are pushed by digest and tagged only after signing) and a
  recent digest someone pinned.
- **Removed:** every other version: the earlier digests of the rolling tags with their platform manifests and
  attestations, the per-platform indexes that CI pushes by digest before the merge (the published list copies their
  entries, not the indexes) and superseded build cache manifests. A digest that a rolling tag left can go at the first
  run after the tag moved when it was pushed more than 14 days before; pin the digest of a frozen tag for a fixed image.
- **Fails closed:** a package whose versions or manifests cannot all be read, or without any live tag, is left untouched
  and the run fails. A package the API does not find is reported with a warning: it is not published yet, or this
  repository's token cannot see it (GitHub answers 404 to both).

The workflow is a dry run: its `Plan` job lists, per package, the versions it would delete in the job summary (at most
500 rows per package; the job log lists all), with `packages: read`. Deletion is the `Delete` job, which does not run
while the `if:` line of that job in `.github/workflows/cleanup.yml` starts with `false &&`; remove `false &&` to switch
it on. It then runs from `main` only, on schedule and on manual runs started with dry-run unchecked, after a `Plan` job
that succeeded, with `packages: write`, and computes the list again before deleting. Every package needs this repository
in its "Manage Actions access" with the Admin role, which GitHub gives by default to the repository whose workflow
published the package. GitHub describes deletion through the REST API from a workflow as a public preview, and refuses
to delete a version of a public package downloaded more than 5,000 times; the run then stops with the API's error.

Before switching it on, read the summaries of a few weekly runs: no package may be left untouched or not found, the
count of versions reached by a live tag must grow with the tags (never zero), no listed version may carry a tag other
than `sha256-<hex>`, the build cache tags must not be listed, the `signatures` package must not appear, and a listed
list digest, checked with `docker buildx imagetools inspect`, must be one that no tag points to any more. Note how long
the `Plan` job took: the first run reads every manifest of every package.

## Run an isolated image check

From a source checkout, pull a verified release and run the skill's portable helper:

```bash
docker pull ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
bash skills/yii2-docker-environment/scripts/validate.sh \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

The helper checks the `apache` flavor and refuses an image of another flavor before it creates anything; use the image
contract tests for the other flavors.

Requirements: Bash, Docker with a reachable local rootful Linux daemon without user-namespace remapping, curl, Python 3,
and a non-root host user. The image must already exist locally. Rootless Docker and `userns-remap` change
[bind-mount UID/GID mapping](https://docs.docker.com/engine/security/rootless/uid-gid-mapping/); the helper rejects
those modes before creating a fixture or container. These are helper restrictions, not an image compatibility claim; use
application-specific mount ownership when running images with remapped UIDs. Do not change daemon configuration just to
run the helper. The helper uses a temporary dependency-free fixture, the host UID:GID, an exclusive container ID, and
dynamically allocated loopback HTTP/HTTPS ports. It checks application output, effective FPM memory settings, HTTPS, the
internal health command, blocked external access to `/__health`, CLI execution, expected tools, and host file ownership.
It removes its own container and fixture on success or failure, preserving images and all unrelated resources. It does
not run Composer scripts or application migrations.

The helper uses a private `:Z` bind label for its disposable fixture so Docker can relabel it on SELinux hosts. Only the
newly created fixture is relabeled; do not apply this option to system directories or shared application checkouts. See
Docker's [SELinux bind-mount guidance](https://docs.docker.com/engine/storage/bind-mounts/#configure-the-selinux-label).

Local image builds use the public image targets:

```bash
docker buildx bake image-apache-8-5-dev --load
bash skills/yii2-docker-environment/scripts/validate.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

Image builds may download dependencies. Avoid the `digest-*` Bake targets for local validation: they push to the
registry.

## Test an application

Install the application's locked dependencies, including its development tools, before running its own test command. The
image does not include PHPUnit, Codeception, a database server or a default test suite. From the quick-start container,
when the application actually defines the `tests` Composer script:

```bash
docker exec app composer install --no-interaction --prefer-dist
docker exec app composer run tests
```

For an application with PHPUnit installed at `vendor/bin/phpunit`, use `dev` for Xdebug coverage:

```bash
docker exec -e XDEBUG_MODE=coverage app php vendor/bin/phpunit --coverage-text
```

`XDEBUG_MODE=off` avoids debugger overhead for ordinary test runs. Configure dedicated test database credentials and
application state before tests that write data. `YII_ENV=test` enables entrypoint service waiting and skips startup
migrations; it does not select or isolate a database for your test suite.

Record the image tag/digest, architecture, user, commands, assertions and any skipped checks. Read
[configuration](configuration.md) when web and CLI PHP settings differ, and [agent setup](agents.md) for skill
installation and activation checks.

[Back to documentation](../README.md#documentation)

[Apache and HTTPS]: configuration.md#apache-and-https
[Application directory]: configuration.md#application-directory
[Composer]: configuration.md#composer
[Composer and console commands]: examples.md#composer-and-console-commands
[Configuration]: ../README.md#configuration
[Console commands and queue workers]: ../README.md#console-commands-and-queue-workers
[Flavors]: ../README.md#flavors
[FrankenPHP]: configuration.md#frankenphp
[Extending the image]: ../README.md#extending-the-image
[Health checks]: ../README.md#health-checks
[Health endpoints]: configuration.md#health-endpoints
[Image labels]: ../README.md#image-labels
[Match the document root]: installation.md#match-the-document-root
[Optional extensions]: ../README.md#optional-extensions
[PHP]: configuration.md#php
[PHP-FPM behind a web server]: examples.md#php-fpm-behind-a-web-server
[PHP-FPM behind nginx]: ../README.md#php-fpm-behind-nginx
[PHP-FPM health check]: configuration.md#php-fpm-health-check
[PHP-FPM pool]: configuration.md#php-fpm-pool
[PHP-FPM status]: configuration.md#php-fpm-status
[RoadRunner]: configuration.md#roadrunner
[Service wait]: configuration.md#service-wait
[Startup hooks]: configuration.md#startup-hooks
[Startup sequence]: configuration.md#startup-sequence
[Stopping]: configuration.md#stopping
[Upgrading from v1]: ../README.md#upgrading-from-v1
[Users and privileges]: ../README.md#users-and-privileges
[Variants]: ../README.md#variants
[Xdebug]: configuration.md#xdebug
[Yii migrations]: configuration.md#yii-migrations
