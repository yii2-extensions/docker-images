---
name: yii2-docker-environment
description: Set up or validate a local Yii application environment using yii2-extensions/docker-images, including image selection, UID permissions, HTTP/HTTPS checks, debugging and isolated cleanup. Use for these container images, not PHP extension installation or image publication.
license: BSD-3-Clause
metadata:
  guide: https://github.com/yii2-extensions/docker-images
---

# Run and validate a Yii Docker environment

Use the application's instructions and actual PHP/Composer constraints. These are PHP images in six flavors, not a Yii
installer or Composer package: `apache` (Apache in front of PHP-FPM), `fpm` (PHP-FPM alone, FastCGI on port 9000 behind
a web server in another container), `cli` (the PHP command line), `road-runner` (RoadRunner serving HTTP on port 8080
through PHP worker processes), `frankenphp` (FrankenPHP serving HTTP on port 8080, in classic or worker mode) and
`rapira` (Rapira serving HTTP on port 8080, in classic, worker or dispatcher mode, for PHP 8.4 and newer), each its own
package (`ghcr.io/yii2-extensions/<flavor>`) with the same tags; the `io.github.yii2-extensions.flavor` label names it,
and an image without that label is an `apache` image. Do not change Dockerfiles, daemon configuration or release
workflows just to make a local validation pass.

## Consult the canonical guides

Identify the image actually used by the container, or the selected local image, with Docker inspect. Record its image
ID, registry digest when available, platform and tag. Tags can move; an image digest is not a Git commit. For a
container, take the registry digest from the image it runs (`RepoDigests` of the image ID that
`docker inspect --format '{{.Image}}'` reports), never from the digest its tag points to now, which a rebuild may have
moved. Verify that digest and read its build provenance as the README section "Verify an image" shows, using that digest
instead of resolving the tag (images published before signing have none), or use `org.opencontainers.image.revision`, to
locate matching source documentation in <https://github.com/yii2-extensions/docker-images>. If no registry digest (a
locally built or loaded image) or no source revision can be established, report that gap. When the task targets a source
checkout, inspect its current `HEAD` and files even when clean. Uncommitted files have no matching SHA; the checkout
alone does not establish the running image's source revision.

Read the matching `README.md` and only the relevant guide:

- `docs/installation.md`: requirements, image selection, document root, setup.
- `docs/tags.md`: tags, signatures, labels.
- `docs/apache.md`, `docs/fpm.md`, `docs/road-runner.md`, `docs/frankenphp.md`, `docs/rapira.md`, `docs/cli.md`: the
  flavor in use.
- `docs/configuration.md`: startup sequence, application directory, Composer, migrations, hooks.
- `docs/php.md`: variants, PHP settings and Xdebug; `docs/extensions.md`: adding extensions.
- `docs/users.md`: permissions and runtime state; `docs/stopping.md`: health checks and stops.
- `docs/examples.md`: mounts, console commands, diagnostics.
- `docs/testing.md`: image contract tests, stack checks and application checks.

Use hosted pages or snapshots only when their source revision matches. If matching guides are unavailable or offline,
inspect available local guides, Dockerfiles, scripts and image configuration, and state the limits. Do not substitute
another Yii Docker project's tags or configuration.

## Select and prepare

1. Check `docker info`, daemon locality and the host architecture. The fixture helper requires rootful Docker without
   user-namespace remapping; report unsupported modes without changing daemon configuration or permissions. Compose is
   optional; Buildx is needed for Bake builds only.
2. Inspect the requested registry manifest before pulling a new tag. Match the application's PHP constraints and
   required tools to the README variant table, and its web server to the flavor: `apache` serves HTTP itself, `fpm`
   needs a web server container that passes the entry script over FastCGI, `road-runner` serves HTTP itself through the
   application's RoadRunner worker, `frankenphp` serves HTTP itself and runs the entry script (a worker script in its
   worker mode), `rapira` does the same (a Yii application needs `yii2-extensions/rapira` for its worker and dispatcher
   modes), `cli` serves nothing. Experimental Bake targets do not imply a published registry tag.
3. Inspect the application's bootstrap, lockfile, mounts and test commands before starting it. Determine what reads
   `YII_ENV`/`YII_DEBUG`; do not assume environment variables override PHP constants.
4. Use the host UID:GID for Linux bind mounts. Account for hidden image files under a project mount and for the
   ownership of new named volumes. Avoid root initialization and broad ownership changes on user checkouts.
5. For an application run, choose an exclusive Compose project/container name and loopback ports. Use dedicated test
   state for data-writing commands. Disable automatic Composer, migrations and service waits for fixture-only checks.

## Validate with evidence

For a stack check of an `apache` image without application dependencies, use the bundled helper after pulling the
selected image (it refuses the other flavors; their checks are the image contract tests of `docs/testing.md`):

```bash
bash <skill-directory>/scripts/validate.sh <verified-local-image>
```

It requires Bash, Docker, curl, Python 3, a non-root host user and a local rootful Linux daemon without user-namespace
remapping. It rejects unsupported daemon modes before creating resources. It creates a temporary PHP fixture with a
private SELinux `:Z` bind label, publishes dynamic loopback ports and removes its own resources on exit. It never pulls
or builds an image. Inspect the helper if adapting the assertions. It tests the selected local image's defaults. It does
not verify stable-image provenance or exclude derived images.

For an actual application, follow the usage and testing guides: request an application route as well as `/health`,
verify writable state, then run only the application's defined checks. `/health` can pass without a working Yii
application or database. `PHP_*` pool settings need a Web request check; CLI PHP has its own INI. Xdebug coverage
requires `dev` plus the application's test runner. Separate direct helper results from native skill activation.

## Intended behavior

These defaults look like faults but are image contracts; report them instead of working around them:

- `/__health` answers loopback requests only, so a request through a published port gets 403. The public endpoint is
  `HEALTHCHECK_PATH` (default `/health`) unless `ENABLE_HEALTH_ENDPOINT=false`.
- Web requests cannot call `exec`, `passthru`, `shell_exec`, `system`, `proc_open` or `popen`: `PHP_DISABLE_FUNCTIONS`
  applies to the PHP-FPM master. CLI PHP is not restricted by it.
- `prod` skips `composer install` at startup unless `SKIP_COMPOSER_INSTALL=false`; an existing `vendor/` is kept unless
  `FORCE_COMPOSER_INSTALL=true`.
- A failed Composer install or an unreachable service is logged and startup continues, because `FAIL_ON_COMPOSER_ERROR`
  and `FAIL_ON_SERVICE_TIMEOUT` default to `false`; `FAIL_ON_MIGRATION_ERROR` defaults to `true`.
- The image runs as `www-data`. With another UID the entrypoint cannot change ownership, so the application directory
  must already be writable by that user; root initialization is an explicit `--user root` choice.
- The application lives at `APP_BASE_DIR` (default `/var/www/app` in `apache`, `/app` in the other flavors) with its
  public directory `APP_PUBLIC_DIR` (default `web` in `apache`, `public` otherwise); a mount elsewhere needs both
  variables and a matching working directory, and in `apache` an `APACHE_DOCUMENT_ROOT` other than `/var/www/app/web`
  overrides `APP_PUBLIC_DIR`. Files named `*.sh` directly in `/etc/entrypoint.d` run before every command, one-off
  commands included, and a failing one stops the container; other files there, such as an extensionless `10-setup`, are
  ignored. As root, hooks run only from a directory and files that root owns and only root can write.
- `docker stop` waits for requests in flight up to `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` (default 4 seconds); with that
  default a stop takes up to about six seconds. A larger timeout makes the stop longer by the same amount, and the
  runtime's grace period must exceed it by at least five seconds. That is a graceful stop, not a hang. The `fpm` flavor
  waits up to `PHP_FPM_PROCESS_CONTROL_TIMEOUT` (default 5 seconds) on `SIGQUIT`.
- The `fpm` flavor answers no HTTP: requests reach it through the web server's FastCGI on port 9000, which must stay
  unpublished, and that web server must see the application at the same path as PHP-FPM, `APP_BASE_DIR` (default
  `/app`), and serve `APP_PUBLIC_DIR` under it; a web server configured for `/app` sends script paths PHP-FPM cannot
  find once `APP_BASE_DIR` moves. Its `healthcheck` asks PHP-FPM for `PHP_FPM_PING_PATH`; PHP-FPM answers the ping page,
  and the status page with `ENABLE_FPM_STATUS=true`, to every FastCGI client, so the web server must not route them.
- The `cli` flavor runs the command under `tini`, installs no Composer dependencies at startup unless
  `SKIP_COMPOSER_INSTALL=false`, has no health check, and keeps every PHP function (`PHP_DISABLE_FUNCTIONS` applies to
  PHP-FPM only). On `docker stop` a command without a `SIGTERM` handler ends with status 143.
- The `road-runner` flavor needs an application that runs the RoadRunner worker loop (`roadrunner/http`), and uses its
  `.rr.yaml` (or `ROADRUNNER_CONFIG`, or the image's `/etc/rr.yaml`) as it is: the file must read
  `${ROADRUNNER_HTTP_ADDRESS}`, `${ROADRUNNER_STATUS_ADDRESS}` and `${ROADRUNNER_GRACE_PERIOD}`, otherwise the server
  listens where the file says and the health check, which asks the status plugin on `ROADRUNNER_STATUS_ADDRESS` for
  `HEALTHCHECK_PATH` (default `/health?plugin=http`), fails; the entrypoint logs which file it uses and which variables
  it does not read. On `docker stop` RoadRunner lets a request in flight finish even after `ROADRUNNER_GRACE_PERIOD`,
  then exits with status 1, up to `ROADRUNNER_STOP_TIMEOUT` (default the grace period plus 2 seconds): a request still
  running then is cut, a warning names the bound, and the container exits with status 143. The workers keep the code in
  memory.
- The `frankenphp` flavor uses the application's `Caddyfile` (or `FRANKENPHP_CADDYFILE`, or the image's
  `/etc/frankenphp/Caddyfile`) as it is: the file must serve `http://:{$FRANKENPHP_HTTP_PORT}` and answer
  `{$HEALTHCHECK_PATH}` (default `/.healthz`) to the loopback address itself, otherwise the health check fails; the
  entrypoint logs which file it uses, which variables it does not read, and each upstream variable (`SERVER_NAME`,
  `FRANKENPHP_CONFIG`) that is set but ignored. `FRANKENPHP_MODE=worker` needs an entry script that calls
  `frankenphp_handle_request()`; such a script answers 500 in the default classic mode. A request still running
  `FRANKENPHP_STOP_TIMEOUT` seconds (default 7) after `docker stop` is cut and the container exits with status 143.
- The `rapira` flavor uses the application's `rapira.toml` (or `RAPIRA_CONFIG`) as it is, and otherwise writes
  `/run/yii2/rapira/rapira.toml` at every start from the `RAPIRA_*` variables, which Rapira itself does not read: they
  change nothing in an application's own file. That file must listen on `0.0.0.0` and serve `[observability.probes]` on
  `RAPIRA_STATUS_ADDRESS` (default `127.0.0.1:2114`), otherwise a published port does not reach it or the health check
  fails. Rapira writes no access log and refuses no path: hidden files and other `.php` files reach the entry script. A
  request still running `RAPIRA_STOP_TIMEOUT` seconds (default 7) after `docker stop` is cut and the container exits
  with status 143.

## Clean up and report

Track every resource created for the task. Stop and remove only those containers and any explicitly disposable
volumes/networks you created. Preserve images, dependency caches and unrelated resources; never use `prune` or bulk
removal. On failure, capture relevant logs and inspect the cause before cleanup; do not run unrestricted retries. Report
the image ID/digest, platform, user, endpoints and assertions, application checks performed or skipped, and remaining
prerequisites. Do not publish images or deploy services as part of this workflow.
