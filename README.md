<!-- markdownlint-disable MD041 -->
<p align="center">
    <picture>
        <source media="(prefers-color-scheme: dark)" srcset="https://www.yiiframework.com/image/design/logo/yii3_full_for_dark.svg">
        <source media="(prefers-color-scheme: light)" srcset="https://www.yiiframework.com/image/design/logo/yii3_full_for_light.svg">
        <img src="https://www.yiiframework.com/image/design/logo/yii3_full_for_light.svg" alt="Yii Framework" width="80%">
    </picture>
    <h1 align="center">Docker images</h1>
    <br>
</p>

<p align="center">
    <a href="https://github.com/yii2-extensions/docker-images/actions/workflows/build.yml" target="_blank">
        <img src="https://img.shields.io/github/actions/workflow/status/yii2-extensions/docker-images/build.yml?style=for-the-badge&label=Build&logo=github" alt="Build">
    </a>
</p>

<p align="center">
    <em>Debian Trixie images for Yii2 applications: Apache 2.4 with PHP-FPM and HTTP/2, PHP-FPM alone, the PHP command line, RoadRunner, FrankenPHP, and Rapira</em>
</p>
<!-- markdownlint-enable MD041 -->

These are container images, not Composer extensions. Use them to run an existing Yii application; they do not create an
application or install the Yii framework by themselves.

Six flavors cover the usual ways to run PHP. They share the same extensions, variants, user model and entrypoint, which
prepares the application at startup (directories, Composer, migrations, the startup hooks of a derived image) and is
configured with environment variables.

## Flavors

| Flavor                               | What runs                                                           | Choose it when                                                                  | Image (PHP 8.5 `prod`)                                                                                                               |
| ------------------------------------ | ------------------------------------------------------------------- | ------------------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------------------------------------------ |
| [`apache`](docs/apache.md)           | Apache 2.4 with HTTP/2 and HTTPS in front of PHP-FPM                | One container should serve the application                                      | [`ghcr.io/yii2-extensions/apache:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/apache)           |
| [`fpm`](docs/fpm.md)                 | PHP-FPM alone, FastCGI on port 9000                                 | nginx, Angie or another web server runs in its own container                    | [`ghcr.io/yii2-extensions/fpm:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/fpm)                 |
| [`road-runner`](docs/road-runner.md) | [RoadRunner](https://roadrunner.dev/) with long-running PHP workers | The application runs a RoadRunner worker loop                                   | [`ghcr.io/yii2-extensions/road-runner:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/road-runner) |
| [`frankenphp`](docs/frankenphp.md)   | [FrankenPHP](https://frankenphp.dev/), in classic or worker mode    | One process should serve HTTP and run PHP, with or without workers              | [`ghcr.io/yii2-extensions/frankenphp:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/frankenphp)   |
| [`rapira`](docs/rapira.md)           | [Rapira](https://rapira.rs/), in classic, worker or dispatcher mode | One process should serve HTTP and run PHP 8.4 or newer, with or without workers | [`ghcr.io/yii2-extensions/rapira:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/rapira)           |
| [`cli`](docs/cli.md)                 | The PHP command line                                                | Console commands, queue workers and CI jobs                                     | [`ghcr.io/yii2-extensions/cli:8.5-debian-prod`](https://github.com/yii2-extensions/docker-images/pkgs/container/cli)                 |

Every flavor is published for PHP 8.3, 8.4, 8.5 and 8.6 (`rapira` for 8.4 and newer), on `linux/amd64` and
`linux/arm64`, as `prod` and as `dev`, which is `prod` plus Xdebug, Node.js and npm. A tag is `<php>-debian-<variant>`,
rebuilt every week with the latest PHP and Debian patches, or `<php>-debian-<variant>-v<version>`, frozen at release;
see [tags](docs/tags.md).

## Quick start

Install [Docker Engine](https://docs.docker.com/engine/install/) or Docker Desktop and start in the root of an existing
application that has a `composer.json`. The commands use `dev`, which installs the Composer dependencies at startup when
`vendor/` is missing (`cli` runs your command only). On Linux, `--user` makes the files the container creates belong to
you. See [installation](docs/installation.md) for the complete setup, and the page of each flavor for its Compose file.

**`apache`** serves `web/` on `http://localhost:8080` and, with a generated self-signed certificate, on
`https://localhost:8443` (add `-e APP_PUBLIC_DIR=public` for an application with `public/index.php`):

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 \
    -v "$PWD":/var/www/app ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

**`frankenphp`** serves `public/` on `http://localhost:8080` and runs `public/index.php` for every request; with
`-e FRANKENPHP_MODE=worker` it boots an entry script written as a worker once and keeps it in memory:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:8080 -v "$PWD":/app \
    ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
```

**`rapira`** serves `public/` on `http://localhost:8080` and runs `public/index.php` for every request; its worker and
dispatcher modes keep a Yii application in memory with
[`yii2-extensions/rapira`](https://github.com/yii2-extensions/rapira):

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:8080 -v "$PWD":/app \
    ghcr.io/yii2-extensions/rapira:8.5-debian-dev
```

**`road-runner`** serves `public/` on `http://localhost:8080` through PHP workers; the application provides the worker,
an entry script `public/index.php` that runs the RoadRunner worker loop:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:8080 -v "$PWD":/app \
    ghcr.io/yii2-extensions/road-runner:8.5-debian-dev
```

**`fpm`** answers FastCGI on port 9000 to a web server in another container; its page has a
[Compose file with nginx](docs/fpm.md#php-fpm-behind-nginx) and the server block:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/fpm:8.5-debian-dev
```

**`cli`** runs the command you give it and exits with its status:

```bash
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev \
    ./yii migrate --interactive=0
```

For production, build an application image on top of `prod`, so the code and its dependencies are part of the image (see
[Build an application image](docs/installation.md#build-an-application-image)):

```dockerfile
FROM ghcr.io/yii2-extensions/frankenphp:8.5-debian-prod

COPY --chown=www-data:www-data . /app
RUN composer install --no-dev --optimize-autoloader --no-interaction --no-progress
```

## What every image gives you

- **No root.** The whole stack runs as `www-data`, or as any UID given with `--user`, also on a read-only root
  filesystem; see [users and privileges](docs/users.md).
- **Health checks and clean stops.** Every server flavor has a `HEALTHCHECK`, and `docker stop` lets the requests in
  flight finish within the default 10-second grace period; see [health checks and stopping](docs/stopping.md).
- **The same PHP everywhere.** apcu, bcmath, gd, imagick, intl, opcache, pcntl, `pdo_mysql`, `pdo_pgsql`, redis, sockets
  and zip in every flavor, and one set of `PHP_*` variables for every server; see [PHP](docs/php.md).
- **Small images you can extend.** No compiler toolchain in the image; `install-extensions` adds an extension to a
  derived image in one step, the Oracle and SQL Server drivers included; see [extensions](docs/extensions.md).
- **A verifiable supply chain.** Every published image is signed with cosign and carries an SBOM and a SLSA provenance
  attestation, and its layers are reproducible; see [tags, labels and verification](docs/tags.md).
- **A tested contract.** More than 240 tests state what the images guarantee, one behavior each, and those of its flavor
  run against every image before it is published; see [testing](docs/testing.md).

## Configuration

Every setting is an environment variable read when the container starts. These are the ones most projects touch; the
[configuration reference](docs/configuration.md) and the page of each flavor list them all.

| Variable                | Default                                           | Description                                                                |
| ----------------------- | ------------------------------------------------- | -------------------------------------------------------------------------- |
| `APP_BASE_DIR`          | `/var/www/app` (`apache`), `/app` (other flavors) | Application directory: startup steps, Composer, migrations.                |
| `APP_PUBLIC_DIR`        | `web` (`apache`), `public` (other flavors)        | Public directory, relative to `APP_BASE_DIR`.                              |
| `SKIP_COMPOSER_INSTALL` | `true` for `prod` and `cli`, `false` otherwise    | Skip `composer install` at startup.                                        |
| `YII_RUN_MIGRATIONS`    | `false`                                           | Run `yii migrate` at startup.                                              |
| `WAIT_FOR_SERVICES`     | `false`                                           | Wait for the `DB_*_HOST` services before starting.                         |
| `PHP_MEMORY_LIMIT`      | `256M`                                            | PHP memory limit of requests and commands.                                 |
| `PHP_DATE_TIMEZONE`     | `UTC`                                             | PHP time zone of requests and commands.                                    |
| `APACHE_SSL_ENABLED`    | `true`                                            | `apache`: HTTPS with HTTP/2 on `APACHE_HTTPS_PORT`.                        |
| `FRANKENPHP_MODE`       | `classic`                                         | `frankenphp`: `worker` boots the entry script once per worker.             |
| `RAPIRA_MODE`           | `classic`                                         | `rapira`: `worker` or `dispatcher` boots the entry script once per worker. |
| `XDEBUG_MODE`           | unset                                             | `dev`: the standard Xdebug variable, such as `debug` or `coverage`.        |

## Documentation

- 📚 [Installation](https://github.com/yii2-extensions/docker-images/blob/main/docs/installation.md): requirements,
  choosing an image, the document root, the first start and the application image.
- 🏷️ [Tags, labels and verification](https://github.com/yii2-extensions/docker-images/blob/main/docs/tags.md): rolling
  and frozen tags, signatures, SBOM and provenance.
- 🧩 Flavors: [`apache`](https://github.com/yii2-extensions/docker-images/blob/main/docs/apache.md),
  [`fpm`](https://github.com/yii2-extensions/docker-images/blob/main/docs/fpm.md),
  [`road-runner`](https://github.com/yii2-extensions/docker-images/blob/main/docs/road-runner.md),
  [`frankenphp`](https://github.com/yii2-extensions/docker-images/blob/main/docs/frankenphp.md),
  [`rapira`](https://github.com/yii2-extensions/docker-images/blob/main/docs/rapira.md),
  [`cli`](https://github.com/yii2-extensions/docker-images/blob/main/docs/cli.md).
- 🐘 [PHP](https://github.com/yii2-extensions/docker-images/blob/main/docs/php.md): variants, the `PHP_*` settings and
  Xdebug.
- 🧱 [Extensions](https://github.com/yii2-extensions/docker-images/blob/main/docs/extensions.md): `install-extensions`,
  optional drivers and derived images.
- ⚙️ [Configuration](https://github.com/yii2-extensions/docker-images/blob/main/docs/configuration.md): startup
  sequence, application directory, Composer, migrations, hooks.
- 🔐 [Users and privileges](https://github.com/yii2-extensions/docker-images/blob/main/docs/users.md): the container
  user, runtime state, read-only root filesystem.
- 🩺 [Health checks and stopping](https://github.com/yii2-extensions/docker-images/blob/main/docs/stopping.md): what
  each flavor probes and how it stops.
- 💡 [Usage examples](https://github.com/yii2-extensions/docker-images/blob/main/docs/examples.md): commands, mounts,
  diagnostics and cleanup.
- 🔄 [Upgrade guide](https://github.com/yii2-extensions/docker-images/blob/main/UPGRADE.md): from v2 to v3 and from v1
  to v2.
- 🧪 [Testing](https://github.com/yii2-extensions/docker-images/blob/main/docs/testing.md): building the images, the
  image contract tests and application validation.

The guides are published at <https://yii2-framework.github.io/docs/development-tools/docker/>.

## AI assistance

AI agents: read the [documentation index](https://yii2-framework.github.io/docs/llms.txt) and fetch the Markdown version
of a page by appending `index.md` to its URL. The
[AI agents guide](https://yii2-framework.github.io/docs/project/ai-agents/) covers skill installation, client setup and
verification.

- 🤖 [`yii2-docker-environment` skill](https://github.com/yii2-extensions/docker-images/blob/main/docs/agents.md): image
  selection, host UID permissions, HTTP/HTTPS and health checks, debugging, and isolated validation and cleanup of a
  local Yii environment that runs these images.
- 🧭 [`yii2-framework` skill](https://yii2-framework.github.io/docs/guide/skills/yii2-framework/): Yii 22.0 application
  conventions.

The hosted documentation covers Yii 22.0. If it does not match the installed revision or is unavailable, use the
[repository guides](#documentation), the [skill source](skills/yii2-docker-environment/SKILL.md), the source
configuration and the [changelog](CHANGELOG.md).

## Package information

[![GitHub Release](https://img.shields.io/github/v/release/yii2-extensions/docker-images?style=for-the-badge&logo=git&logoColor=white&label=Release)](https://github.com/yii2-extensions/docker-images/releases)

## Project status

[![Quality](https://img.shields.io/github/actions/workflow/status/yii2-extensions/docker-images/quality.yml?style=for-the-badge&label=Quality&logo=github)](https://github.com/yii2-extensions/docker-images/actions/workflows/quality.yml)

## Security

[![OpenSSF Scorecard](https://api.scorecard.dev/projects/github.com/yii2-extensions/docker-images/badge?style=for-the-badge)](https://scorecard.dev/viewer/?uri=github.com/yii2-extensions/docker-images)
[![Zizmor](https://img.shields.io/github/actions/workflow/status/yii2-extensions/docker-images/security.yml?style=for-the-badge&label=Zizmor&logo=github)](https://github.com/yii2-extensions/docker-images/actions/workflows/security.yml)

## Built with AI

[![Built with Claude Code](https://img.shields.io/badge/Built%20with-Claude%20Code-D97757.svg?style=for-the-badge&logo=claude&logoColor=white)](https://claude.com/claude-code)
[![Built with Codex](https://img.shields.io/badge/Built%20with-Codex-10A37F.svg?style=for-the-badge&logo=openaigym&logoColor=white)](https://openai.com/codex)
[![Reviewed by CodeRabbit](https://img.shields.io/badge/Reviewed%20by-CodeRabbit-FF570A.svg?style=for-the-badge&logo=coderabbit&logoColor=white)](https://www.coderabbit.ai)

## Our social networks

[![Follow on X](https://img.shields.io/badge/-Follow%20on%20X-1DA1F2.svg?style=for-the-badge&logo=x&logoColor=white&labelColor=000000)](https://x.com/Terabytesoftw)
[![Follow on Facebook](https://img.shields.io/badge/-Follow%20on%20Facebook-1877F2.svg?style=for-the-badge&logo=facebook&logoColor=white&labelColor=000000)](https://www.facebook.com/wilmer.arambula.9)
[![Join our Subreddit](https://img.shields.io/badge/-Join%20our%20Subreddit-FF4500.svg?style=for-the-badge&logo=reddit&logoColor=white&labelColor=000000)](https://www.reddit.com/r/Yii2/)
[![Join on Telegram](https://img.shields.io/badge/-Join%20on%20Telegram-26A5E4.svg?style=for-the-badge&logo=telegram&logoColor=white&labelColor=000000)](https://t.me/yii_framework_in_english)

## License

[![License](https://img.shields.io/badge/License-BSD--3--Clause-brightgreen.svg?style=for-the-badge&logo=opensourceinitiative&logoColor=white&labelColor=555555)](LICENSE)
