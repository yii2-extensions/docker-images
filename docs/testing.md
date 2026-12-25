# Build, test and validate

This page is for contributors and for whoever validates an image: how the images are built, the checks CI runs, the
image contract tests, the registry cleanup, and how to test an image or an application in isolation. Validate the image
stack separately from the application. The portable helper checks Apache, PHP-FPM and filesystem behavior of the
`apache` flavor; it does not install Yii, connect to a database or replace application tests.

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

## Build the images

The commands below do not publish images. Never use the `digest-*` targets for local validation.

`docker-bake.hcl` is the single source of truth for flavors, PHP versions, the RoadRunner, FrankenPHP and Rapira
releases, variants and tags. Adding a PHP version is one entry in its `PHP` variable; an entry whose `base` differs from
`version` (a release candidate, such as `<version>-rc`) is experimental, excluded from the default group, built only by
naming its targets and never published. `latest` follows the `LATEST_PHP` variable, not the newest version. Targets are
named `image-<flavor>-<php>-<variant>`, such as `image-apache-8-5-dev`. One Dockerfile, `src/Dockerfile`, builds every
flavor from the same PHP and extension stages, which start from the upstream image of the server for `frankenphp` and
`rapira` (the `PHP_UPSTREAM` build argument that `docker-bake.hcl` passes). The `UNSUPPORTED` variable of
`docker-bake.hcl` names the flavors not built for a PHP version: `rapira` for 8.3.

```bash
# Build every stable image (every flavor, PHP 8.3 to 8.6, rapira from 8.4, all variants)
docker buildx bake

# Build one image and load it into the local image store
docker buildx bake image-fpm-8-5-dev --load

# Print every image target as JSON
docker buildx bake --print image

# Run the image contract tests against a local image (requires bats-core)
bash tests/run.sh ghcr.io/yii2-extensions/fpm:8.5-debian-dev
```

`SOURCE_DATE_EPOCH` in `docker-bake.hcl` is the fixed time that makes the layers reproducible (see
[Tags](tags.md#tags)); an environment variable of that name overrides it. Change it only on purpose: every layer of
every image then changes, and the next release uploads all of them again. The `digest-*` targets rewrite the file times
of the layers to it, and so does CI for the images it loads to test them; `--load` alone keeps the times of the build,
so the layers of such an image differ from the published ones in file times only. To load the layers a release
publishes, set the output instead:

```bash
docker buildx bake image-fpm-8-5-dev --set '*.output=type=docker,rewrite-timestamp=true'
```

The [image contract tests](#run-the-image-contract-tests) state the guarantees of the README and the guides, one
behavior per test, and run against every image before it is published: a release publishes only image digests that
passed them.

Continuous integration:

| Workflow       | Trigger                                    | Purpose                                                                                                                                                            |
| -------------- | ------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| `build.yml`    | Pull requests, pushes to `main`            | Builds every flavor for each PHP version it supports on both architectures and tests every image.                                                                  |
| `release.yml`  | Tags `vX.Y.Z`, weekly schedule, manual run | Publishes and signs a release; the weekly run rebuilds the latest one and moves the rolling tags.                                                                  |
| `cleanup.yml`  | Weekly schedule (Tuesdays), manual run     | Lists the image versions no tag reaches, older than 14 days; deletes them once switched on ([registry cleanup](#registry-cleanup)). Frozen tags are never removed. |
| `quality.yml`  | Pull requests, pushes                      | Organization quality checks, Hadolint and ShellCheck.                                                                                                              |
| `security.yml` | Pull requests, pushes                      | Organization security checks.                                                                                                                                      |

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
of a `frankenphp` or `rapira` image need no package.

Build an image and run the whole suite against it:

```bash
docker buildx bake image-apache-8-5-dev --load
bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

The same suite tests every flavor. `tests/run.sh` reads the flavor from the image's `io.github.yii2-extensions.flavor`
label (an image without it is an `apache` image of a release before the flavors) and every test that does not apply to
it is reported as skipped, as for the variants:

```bash
docker buildx bake image-fpm-8-5-dev image-cli-8-5-dev image-road-runner-8-5-dev image-frankenphp-8-5-dev \
    image-rapira-8-5-dev --load
bash tests/run.sh ghcr.io/yii2-extensions/fpm:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/cli:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/road-runner:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
bash tests/run.sh ghcr.io/yii2-extensions/rapira:8.5-debian-dev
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

Another server that reads the same server block can take the place of nginx: `CONTRACT_WEB_IMAGE` names its image and
`CONTRACT_WEB_CONFIG` the path it loads the block from. With [Angie](fpm.md#php-fpm-behind-angie):

```bash
CONTRACT_WEB_IMAGE=docker.angie.software/angie:minimal CONTRACT_WEB_CONFIG=/etc/angie/http.d/default.conf \
    bash tests/run.sh ghcr.io/yii2-extensions/fpm:8.5-debian-dev
```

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

The tests of a `rapira` image talk HTTP to Rapira on port 8080 in the same way: most serve the fixture as it is, in the
classic mode, and those of the other modes copy
[`tests/rapira/worker.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/rapira/worker.php) or
[`tests/rapira/dispatcher.php`](https://github.com/yii2-extensions/docker-images/blob/main/tests/rapira/dispatcher.php)
over its `public/index.php`. They use the functions of the server itself, without `yii2-extensions/rapira`.

The output has one line per test: `ok`, `not ok`, or `ok ... # skip` with the reason for a test that does not apply to
the flavor or the variant. Below a failing test bats prints the failing line, what was expected and what was observed,
and the last log lines of each container the test started. Every container, network and derived image is named
`image-contract-<run id>-...` and removed after its test; no other Docker resource is touched, apart from the build
cache that the derived build leaves, as any build does.

In CI, the build workflow builds every PHP version on `linux/amd64` and `linux/arm64`, one job per version and
architecture that builds the images of every flavor together (they share their extension stages), loads them on the
runner with their file times rewritten to `SOURCE_DATE_EPOCH` as a release pushes them (reproducible layers, see
[Tags](tags.md#tags)), and runs the suite against each flavor and variant; a failing test fails the build. The exception
is an experimental PHP version, a release candidate whose `base` in `docker-bake.hcl` differs from its version (there is
none at present): its jobs may fail without failing the workflow (`continue-on-error` in `bake.yml`) and its images are
never published, so a passing workflow says nothing about its tests; read its jobs. A version with its own extension
lists in `docker-bake.hcl`, such as PHP 8.6, is tested against those lists. Each run receives the flavor, PHP version
and variant of its bake target, and the label tests compare them with the image's labels. The release workflow pushes
each image by digest, into the package of its flavor, with its SBOM and provenance attestations (a layer the registry
already holds is not uploaded again), pulls that digest and runs the suite against it, and pushes manifest lists by
digest only from the digests that passed; it fails when a planned or pushed manifest list holds any image or attestation
other than those of the tested digests of its own target. It reads each list back by its digest right after pushing it;
GHCR has answered such a read with "not found" for a list that appeared seconds later, so that one read is made up to
`BAKE_READ_ATTEMPTS` times in all (default 4: the first read and three retries), the first retry after
`BAKE_READ_RETRY_DELAY` seconds (default 2) and each further retry after twice the previous delay, with a warning per
retry, and a list that never appears still fails the job. It then signs those manifest lists (see
[Verify an image](tags.md#verify-an-image)), storing the signatures in the `signatures` package, one list at a time,
trying a failed signature again and skipping a list that an earlier run already signed, and only then moves the tags to
them, so no tag points to an unsigned list. Before any tag moves, the tag job verifies every signature again without
credentials, as a user does. GHCR creates a package private, so the first release that creates the `signatures` package
fails there with nothing tagged: make the package public in its settings, then run the failed `Tag` job again. The
registry build cache lives in the `buildcache` package, one tag per PHP version and architecture. Neither is an image:
they are packages of their own so that the page of each image package lists image tags only. bats-core is checked out at
a pinned commit; the scripts are `.github/scripts/bake-test.sh`, `.github/scripts/bake-merge.sh`,
`.github/scripts/release-sign.sh` and `.github/scripts/release-tag.sh`.

### Test files

Each file of `tests/` covers one subject, and the name of each `@test` is the behavior it checks, so
`grep '^@test' tests/*.bats` lists the whole contract:

| File                 | Subject                                                              |
| -------------------- | -------------------------------------------------------------------- |
| `serving.bats`       | Serving the application over HTTP and HTTPS                          |
| `health.bats`        | Health checks and health endpoints                                   |
| `users.bats`         | Users, privileges and file ownership                                 |
| `startup.bats`       | Startup preparation: directories, Composer, migrations, service wait |
| `application.bats`   | The application directory                                            |
| `php.bats`           | PHP, its settings and the tools of each variant                      |
| `responses.bats`     | Responses pass through as the application sends them                 |
| `logs-and-stop.bats` | Logs and stopping                                                    |
| `extending.bats`     | Extending the image with `install-extensions`                        |
| `hooks.bats`         | Startup hooks of derived images                                      |
| `labels.bats`        | Image labels                                                         |
| `fpm.bats`           | The `fpm` flavor behind a web server                                 |
| `cli.bats`           | The `cli` flavor and its commands                                    |
| `road-runner.bats`   | The `road-runner` flavor and its RoadRunner worker                   |
| `frankenphp.bats`    | The `frankenphp` flavor in its classic and worker modes              |
| `rapira.bats`        | The `rapira` flavor in its classic, worker and dispatcher modes      |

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
  a `frankenphp` image they publish port 8080 (or `FRANKENPHP_HTTP_PORT`) only, and the fixture serves as it is; a
  `rapira` image works the same with `RAPIRA_HTTP_PORT`.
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
  `cli`, `road-runner`, `frankenphp` and `rapira` flavors rename `web/` to `public/`.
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
- `rapira/worker.php`, `rapira/dispatcher.php` and `rapira/slow.php`, next to the fixture: the same for the worker mode
  of `rapira.bats`, a dispatcher that answers with a JSON report of its own, and a copy of `slow.php` that accepts up to
  30 seconds.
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
docker pull ghcr.io/yii2-extensions/apache:8.5-debian-dev
bash skills/yii2-docker-environment/scripts/validate.sh \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev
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
