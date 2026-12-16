# The `cli` flavor

`ghcr.io/yii2-extensions/cli` runs the PHP command line for the application in `/app`: console commands, queue workers
and CI jobs. It has no server, no port and no health check.

## Console commands

The `cli` flavor runs the command you give it in `/app`, as the container user, and exits with its status:

```bash
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev \
    ./yii migrate --interactive=0
```

Composer, the interactive PHP shell and test suites run the same way, beside a web container or in CI:

```bash
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev ./yii help
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev \
    composer install --no-interaction --prefer-dist
docker run --rm -it ghcr.io/yii2-extensions/cli:8.5-debian-dev
```

The last command opens the interactive PHP shell, the image's default command.

## Composer at startup

The `cli` flavor skips `composer install` at startup by default in every variant: its command is your own, often
Composer itself or a CI step that installs with its own flags, and a worker that starts beside a web service must not
install into the same `vendor/` at the same time. Set `SKIP_COMPOSER_INSTALL=false` to install before the command.

## Queue workers

A queue worker beside the `app` service of a Compose file:

```yaml
services:
  worker:
    image: ghcr.io/yii2-extensions/cli:8.5-debian-dev
    command: ["./yii", "queue/listen", "--verbose=1", "--color=0"]
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    volumes:
      - .:/app
    restart: unless-stopped
```

The command runs under `tini`, which passes the `SIGTERM` of `docker stop` on to it: a command that handles it, such as
the `queue/listen` command of yii2-queue with the `pcntl` extension that every variant loads, finishes its current job
and exits; any other command ends at once. A job that may take longer than ten seconds needs a longer grace period
(`stop_grace_period`).

See [Stopping](stopping.md#cli) for how `tini` passes the signal on and for the exit status.

## PHP settings

A command reads `PHP_MEMORY_LIMIT` and `PHP_DATE_TIMEZONE` and none of the other `PHP_*` variables, which belong to the
requests of a server: it keeps every PHP function and runs without a time limit. See
[PHP settings](php.md#php-settings).

[Back to documentation](../README.md#documentation)
