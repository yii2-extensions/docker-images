# Validate a Docker environment

Validate the image stack separately from the application. The portable helper checks Apache, PHP-FPM and filesystem
behavior; it does not install Yii, connect to a database or replace application tests.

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
for the health start interval), curl, jq and bats-core 1.5 or newer (package `bats` on Debian, Ubuntu and Arch Linux,
`bats-core` on Homebrew). Run them as a non-root user: they compare the owners of the files a container creates in a
bind-mounted project with that user. The image must exist locally; nothing is pulled, pushed or published.

Build an image and run the whole suite against it:

```bash
docker buildx bake image-8-5-dev --load
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

Run one file, or the tests whose name matches a pattern:

```bash
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev tests/health.bats
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev --filter 'HTTP/2'
```

A published image works the same way once pulled, for example `ghcr.io/yii2-extensions/apache:8.5-debian-prod`. The
variant and the PHP version come from the image labels; `tests/run.sh` documents the variables that override them. A run
takes about four minutes per image. The test in `extending.bats` that builds a derived image downloads Debian packages
and the PHP source, so it needs network access.

The output has one line per test: `ok`, `not ok`, or `ok ... # skip` with the reason for a test that does not apply to
the variant or is a [known failure](#known-failures). Below a failing test bats prints the failing line, what was
expected and what was observed, and the last log lines of each container the test started. Every container and derived
image is named `image-contract-<run id>-...` and removed after its test; no other Docker resource is touched, apart from
the build cache that the derived build leaves, as any build does.

In CI, the build workflow builds every PHP version on `linux/amd64` and `linux/arm64`, loads the images on the runner
and runs the suite against each variant; a failing test fails the build. The release workflow pushes each image by
digest with its SBOM and provenance attestations, pulls that digest and runs the suite against it, and pushes manifest
lists by digest only from the digests that passed; it fails when a planned or pushed manifest list holds any image or
attestation other than those of the tested digests. It then signs those manifest lists (see
[Verify an image](../README.md#verify-an-image)) and only then moves the tags to them, so no tag points to an unsigned
list. bats-core is checked out at a pinned commit; the scripts are `.github/scripts/bake-test.sh`,
`.github/scripts/bake-merge.sh`, `.github/scripts/release-sign.sh` and `.github/scripts/release-tag.sh`.

### What each test checks

#### `serving.bats`: serving the application over HTTP and HTTPS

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

#### `health.bats`: health checks

| Test                                                                                                       | Guarantee                                                 |
| ---------------------------------------------------------------------------------------------------------- | --------------------------------------------------------- |
| reports healthy to Docker once Apache and PHP-FPM answer                                                   | [Health checks][]                                         |
| reports healthy to Docker within three seconds of answering, because it probes every second while starting | [Health checks][], [Health endpoints][] (start interval)  |
| answers /health with a JSON status document, with or without a trailing slash                              | [Health checks][], [Health endpoints][]                   |
| moves the public health endpoint to HEALTHCHECK_PATH                                                       | [Health endpoints][]                                      |
| refuses to start when HEALTHCHECK_PATH is not an absolute URL path                                         | [Health endpoints][]                                      |
| hands /health to the application when ENABLE_HEALTH_ENDPOINT is false                                      | [Health endpoints][]                                      |
| refuses the internal /\_\_health endpoint to clients outside the container                                 | [Health checks][], [Health endpoints][]                   |
| fails the healthcheck while PHP-FPM is stopped and passes it again once PHP-FPM is back                    | [Health checks][]                                         |
| serves the PHP-FPM status and ping pages to loopback only when ENABLE_FPM_STATUS is true                   | [PHP-FPM status](../docs/configuration.md#php-fpm-status) |

#### `users.bats`: users, privileges and file ownership

| Test                                                                                    | Guarantee                                                                      |
| --------------------------------------------------------------------------------------- | ------------------------------------------------------------------------------ |
| runs the whole stack as www-data by default                                             | [Users and privileges][]                                                       |
| runs the whole stack as any --user UID:GID, which needs no account in the image         | [Users and privileges][]                                                       |
| creates runtime/, web/assets/ and vendor/ owned by the --user in a bind-mounted project | [Quick start](../README.md#quick-start)                                        |
| names the remedy when the --user cannot write the application directory                 | [Users and privileges][]                                                       |
| starts as root with --user root and runs the Apache and PHP-FPM workers as www-data     | [Users and privileges][]                                                       |
| hands runtime/ and web/assets/ to www-data in root mode                                 | [Startup sequence][]                                                           |
| keeps the generated private key readable by root only in root mode                      | [Users and privileges][]                                                       |
| stops with the remedy when a non-root user cannot bind the configured port              | [Users and privileges][]                                                       |
| ships without sudo or gosu                                                              | [Upgrading from v1][] ("No `sudo`, `gosu`")                                    |
| keeps everything under /etc/apache2 owned by root                                       | [Upgrading from v1][] ("`/etc/apache2` and `/etc/apache2/ssl` belong to root") |

#### `startup.bats`: startup preparation

| Test                                                                                                    | Guarantee                                               |
| ------------------------------------------------------------------------------------------------------- | ------------------------------------------------------- |
| creates runtime/, web/assets/ and web/uploads/ before it runs a command                                 | [Startup sequence][], [Composer and console commands][] |
| dev and full: run composer install at startup when vendor/ is missing                                   | [Composer][], [Quick start](../README.md#quick-start)   |
| prod: skips composer install at startup unless SKIP_COMPOSER_INSTALL is false                           | [Variants][], [Composer][]                              |
| continues after a failed composer install unless FAIL_ON_COMPOSER_ERROR is true                         | [Composer][], [Upgrading from v1][]                     |
| runs no migrations unless YII_RUN_MIGRATIONS is true                                                    | [Yii migrations][]                                      |
| runs yii migrate as the container user when YII_RUN_MIGRATIONS is true                                  | [Yii migrations][]                                      |
| runs yii migrate as www-data in root mode                                                               | [Yii migrations][]                                      |
| stops when a migration fails, because FAIL_ON_MIGRATION_ERROR defaults to true                          | [Yii migrations][], [Upgrading from v1][]               |
| waits for a DB\_\*\_HOST service and continues after the timeout unless FAIL_ON_SERVICE_TIMEOUT is true | [Service wait][]                                        |

#### `application.bats`: the application directory

| Test                                                                                                                 | Guarantee                                                                         |
| -------------------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------------------- |
| serves the application from APP_PUBLIC_DIR under APP_BASE_DIR, with its published assets                             | [Application directory][], [Configuration][]                                      |
| serves the application from APP_PUBLIC_DIR under APP_BASE_DIR as www-data by default                                 | [Application directory][]                                                         |
| prepares APP_BASE_DIR as the --user: runtime/, assets/ and uploads/ of APP_PUBLIC_DIR, Composer, migrations          | [Application directory][], [Startup sequence][], [Composer][], [Yii migrations][] |
| prepares APP_BASE_DIR as www-data by default: runtime/, assets/ and uploads/ of APP_PUBLIC_DIR, Composer, migrations | [Application directory][], [Startup sequence][], [Composer][], [Yii migrations][] |
| keeps /var/www/app and web/ when APP_BASE_DIR and APP_PUBLIC_DIR are removed from the container environment          | [Application directory][] (accepted values)                                       |
| serves APACHE_DOCUMENT_ROOT instead of APP_PUBLIC_DIR when it is set to another directory                            | [Application directory][] (document root), [Apache and HTTPS][]                   |
| refuses to start when APP_BASE_DIR is not an absolute path, and names the remedy                                     | [Application directory][] (accepted values)                                       |
| refuses to start when APP_PUBLIC_DIR leads outside APP_BASE_DIR, and names the remedy                                | [Application directory][] (accepted values)                                       |
| serves an application whose paths use dots, underscores, hyphens and a nested public directory                       | [Application directory][] (accepted values)                                       |
| refuses to start when APP_BASE_DIR or APP_PUBLIC_DIR has a character other than letters, digits, . \_ - and /        | [Application directory][] (accepted values)                                       |

#### `php.bats`: PHP and the tools of each variant

| Test                                                                                                        | Guarantee                                                             |
| ----------------------------------------------------------------------------------------------------------- | --------------------------------------------------------------------- |
| runs the PHP version the image is built for                                                                 | [Tags](../README.md#tags)                                             |
| loads every PHP extension of its variant                                                                    | [Variants][]                                                          |
| prod: does not load Xdebug                                                                                  | [Variants][]                                                          |
| prod: compiles assert() calls out, so they cost nothing and never fail a request                            | [Variants][]                                                          |
| dev and full: execute assert() calls and throw AssertionError when one fails                                | [Variants][]                                                          |
| prod: serves requests without OPcache timestamp checks, with the tracing JIT and HTTPS-only session cookies | [Variants][]                                                          |
| dev and full: serve requests with OPcache revalidating every file and the JIT disabled                      | [Variants][]                                                          |
| reads and writes PNG, JPEG, WebP and GIF with Imagick, and ships without Ghostscript                        | [Extending the image][] (Ghostscript is not included)                 |
| applies PHP_MEMORY_LIMIT to web requests                                                                    | [Configuration][], [PHP][]                                            |
| blocks the shell functions of PHP_DISABLE_FUNCTIONS in web requests, not in the CLI                         | [PHP][]                                                               |
| applies a custom PHP_DISABLE_FUNCTIONS to web requests                                                      | [PHP][]                                                               |
| keeps the default PHP_DISABLE_FUNCTIONS when the variable is removed from the container environment         | [PHP][]                                                               |
| starts PHP and PHP-FPM without startup warnings                                                             | Intended; derived images get the same check ([Extending the image][]) |
| includes Composer                                                                                           | [Variants][]                                                          |
| dev and full: include Node.js 24 and npm                                                                    | [Variants][]                                                          |
| prod: ships without Node.js and npm                                                                         | [Variants][], [Upgrading from v1][]                                   |
| ships without a compiler toolchain or the PHP source                                                        | [Extending the image][]                                               |

#### `responses.bats`: responses pass through as the application sends them

| Test                                                                                  | Guarantee                                                  |
| ------------------------------------------------------------------------------------- | ---------------------------------------------------------- |
| passes an application error status and its body through unchanged                     | [Apache and HTTPS][] (error response bodies)               |
| keeps the cookies the application sets, with their attributes                         | [Apache and HTTPS][] (cookie attributes)                   |
| keeps the Content-Security-Policy the application sends                               | [Apache and HTTPS][] (an application CSP takes precedence) |
| adds upgrade-insecure-requests to the default Content-Security-Policy over HTTPS only | [Apache and HTTPS][] (default CSP)                         |
| adds no cache lifetime to dynamic responses                                           | [Apache and HTTPS][] (dynamic JSON cache policy)           |
| serves static CSS with a cache lifetime of one year                                   | [Apache and HTTPS][] (static cache lifetimes)              |

#### `logs-and-stop.bats`: logs and stopping

| Test                                                                                             | Guarantee                                                                 |
| ------------------------------------------------------------------------------------------------ | ------------------------------------------------------------------------- |
| writes every request to standard output as one JSON access log line                              | [Apache and HTTPS][] (`APACHE_ACCESS_LOG`, JSON access logs)              |
| keeps served health requests out of the access log                                               | [Health endpoints][]                                                      |
| writes no log files inside the container, even as root                                           | [Upgrading from v1][] ("nothing is logged to files inside the container") |
| stops cleanly within the 10-second grace period of docker stop                                   | [Stopping][], README [Stopping](../README.md#stopping)                    |
| lets a request in flight finish before it stops, within the grace period, in each privilege mode | [Stopping][], README [Stopping](../README.md#stopping)                    |
| stops within the grace period when a request outlasts APACHE_GRACEFUL_SHUTDOWN_TIMEOUT           | [Stopping][]                                                              |
| lets a running request finish when PHP-FPM alone is stopped while Apache serves                  | [Stopping][] (PHP-FPM alone)                                              |
| declares SIGTERM, on which supervisord stops Apache and PHP-FPM gracefully, as its stop signal   | [Stopping][]                                                              |

#### `extending.bats`: extending the image

| Test                                                                                    | Guarantee               |
| --------------------------------------------------------------------------------------- | ----------------------- |
| install-extensions adds an extension in a derived image and removes the toolchain again | [Extending the image][] |
| install-extensions refuses to run without root and says what to add to the Dockerfile   | [Extending the image][] |

#### `hooks.bats`: startup hooks of derived images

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

| Test                                                                                                          | Guarantee        |
| ------------------------------------------------------------------------------------------------------------- | ---------------- |
| carries the OCI title, description, source, documentation, licenses, vendor, version and base image labels    | [Image labels][] |
| names its PHP version and variant under the io.github.yii2-extensions namespace and under the earlier keys    | [Image labels][] |
| names its Apache and Debian versions under the io.github.yii2-extensions namespace and under the earlier keys | [Image labels][] |

### Known failures

None at the moment. A test that shows the image does not meet a documented behavior is marked with `known_failure` and
listed here with what was observed, until the image is fixed.

### Write a test

- Put it in the file of its topic, name it with the behavior as a sentence, and keep its body to a few statements: start
  a container with the helpers, then assert.
- `start_app` starts the image as the README quick start does (host user, fixture mounted, ports published) and waits
  until it is ready; `start_container` starts the image as it is; `run_app` and `run_container` run a one-off command or
  a startup that must fail; `run_in_image` runs one command without the entrypoint. Arguments of the form `NAME=value`
  are container environment variables, anything else goes to `docker run`.
- The fixture is mounted at `/var/www/app`; `APP_TARGET=/app start_app APP_BASE_DIR=/app` mounts it elsewhere.
  `share_app` makes the copy writable for the image's own `www-data`, and the test cleanup hands what it created back.
- `start_slow_request` sends a slow request and returns once PHP runs it (the fixture's marker, not a fixed wait);
  `finish_slow_request` collects its answer, and `stop_during_slow_request` stops the container in between.
- Use `only_for_variants prod` (or `dev full`) for a behavior of some variants only.
- When a test shows that the image does not meet a documented behavior, report the defect and mark the test with
  `known_failure "reason"` until the image is fixed; it is then reported as skipped with that reason.

### The fixture

[`tests/fixture/`](https://github.com/yii2-extensions/docker-images/tree/main/tests/fixture) is a minimal application
shaped like a Yii one, without dependencies, so Composer runs offline:

- `composer.json`: an empty project.
- `web/index.php` and `web/.htaccess`: the front controller and its rewrite rules. It answers every routed request with
  JSON describing the request, the user that ran it and the effective PHP settings.
- `web/responses.php`: answers with an application error, cookies or its own Content-Security-Policy on request, for the
  checks that Apache passes them through.
- `web/slow.php`: answers after `?seconds=` (three by default) of sleeping, or of computing with `?busy=1`, which a
  signal cannot cut short; with `?marker=NAME` it first creates `/tmp/NAME.started`. It serves the checks that a request
  in flight finishes when the container or PHP-FPM stops.
- `yii`: a stand-in for the Yii console script that prints the command it received and the user that ran it, and fails
  when `FIXTURE_MIGRATION_FAILS=1`.

## Run an isolated image check

From a source checkout, pull a verified release and run the skill's portable helper:

```bash
docker pull ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
bash skills/yii2-docker-environment/scripts/validate.sh \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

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
docker buildx bake image-8-5-dev --load
bash skills/yii2-docker-environment/scripts/validate.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

Image builds may download dependencies. Avoid the `digest-*` Bake targets for local validation: they push to the
registry.

## Test an application

Install the application's locked dependencies, including its development tools, before running its own test command. The
image does not include PHPUnit, Codeception, a database server or a default test suite. From the quick-start container,
when the application actually defines the `tests` Composer script:

```bash
docker exec -e COMPOSER_HOME=/tmp/app-composer app composer install --no-interaction --prefer-dist
docker exec app composer run tests
```

For an application with PHPUnit installed at `vendor/bin/phpunit`, use `dev` or `full` for Xdebug coverage:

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
[Extending the image]: ../README.md#extending-the-image
[Health checks]: ../README.md#health-checks
[Health endpoints]: configuration.md#health-endpoints
[Image labels]: ../README.md#image-labels
[Match the document root]: installation.md#match-the-document-root
[PHP]: configuration.md#php
[Service wait]: configuration.md#service-wait
[Startup hooks]: configuration.md#startup-hooks
[Startup sequence]: configuration.md#startup-sequence
[Stopping]: configuration.md#stopping
[Upgrading from v1]: ../README.md#upgrading-from-v1
[Users and privileges]: ../README.md#users-and-privileges
[Variants]: ../README.md#variants
[Yii migrations]: configuration.md#yii-migrations
