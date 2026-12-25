# Install a Docker environment

These images provide PHP, Composer and optional development tools for an existing Yii application, in six flavors:
Apache in front of PHP-FPM (`apache`), PHP-FPM alone behind a web server of your choice (`fpm`), the PHP command line
(`cli`), RoadRunner serving HTTP through PHP worker processes (`road-runner`), and FrankenPHP (`frankenphp`) and Rapira
(`rapira`), each serving HTTP with PHP in its own threads. They are not PHP extensions and are not installed with
`composer require`.

## Requirements

- A running [Docker Engine](https://docs.docker.com/engine/install/) or Docker Desktop, with access to its daemon.
- A Linux container platform: `linux/amd64` or `linux/arm64` for the published stable images.
- An application with `composer.json`, preferably `composer.lock`, and a Web entry point such as `web/index.php` or
  `public/index.php`.
- For the `fpm` flavor, a web server container that talks FastCGI, such as nginx or Angie.
- For the `road-runner` flavor, an application that runs the RoadRunner worker loop, with the Composer packages
  `roadrunner/http` and a PSR-7 implementation such as `nyholm/psr7`.
- For the worker mode of the `frankenphp` flavor, an entry script that runs the FrankenPHP worker loop
  (`frankenphp_handle_request()`); its default classic mode runs any entry script.
- For the `rapira` flavor, PHP 8.4 or newer; for its worker and dispatcher modes, the Composer package
  [`yii2-extensions/rapira`](https://github.com/yii2-extensions/rapira) and its entry script. Its default classic mode
  runs any entry script.
- A PHP version compatible with that application's Composer constraints. The image does not select a Yii version.
- Network access to GHCR for pulls and to dependency sources if Composer must install packages.

Docker Compose v2 or newer is optional. Building the image repository requires Docker Buildx with Bake support. Do not
change daemon permissions or use privileged containers to work around an inaccessible Docker service.

```bash
docker info
docker compose version
docker buildx version
```

## Select and pull an image

Choose the flavor first, then the PHP version and the variant:

| Flavor        | Image                                 | Main process                      | Application        | Port               | Stop signal | Health check             |
| ------------- | ------------------------------------- | --------------------------------- | ------------------ | ------------------ | ----------- | ------------------------ |
| `apache`      | `ghcr.io/yii2-extensions/apache`      | `supervisord`: Apache and PHP-FPM | `/var/www/app/web` | HTTP 80, HTTPS 443 | `SIGTERM`   | HTTP request to PHP-FPM  |
| `fpm`         | `ghcr.io/yii2-extensions/fpm`         | PHP-FPM                           | `/app/public`      | FastCGI 9000       | `SIGQUIT`   | FastCGI ping to PHP-FPM  |
| `cli`         | `ghcr.io/yii2-extensions/cli`         | the command, under `tini`         | `/app`             | none               | `SIGTERM`   | none                     |
| `road-runner` | `ghcr.io/yii2-extensions/road-runner` | RoadRunner, under `tini`          | `/app/public`      | HTTP 8080          | `SIGTERM`   | RoadRunner status plugin |
| `frankenphp`  | `ghcr.io/yii2-extensions/frankenphp`  | FrankenPHP, under `tini`          | `/app/public`      | HTTP 8080          | `SIGTERM`   | HTTP request to Caddy    |
| `rapira`      | `ghcr.io/yii2-extensions/rapira`      | Rapira, under `tini`              | `/app/public`      | HTTP 8080          | `SIGTERM`   | Rapira readiness probe   |

Each flavor is its own package with the same [tags](tags.md): `<php>-debian-<variant>`, rebuilt every week, and
`<php>-debian-<variant>-v<version>`, frozen at release. PHP 8.3 (except in `rapira`), 8.4, 8.5 and 8.6 have a `prod` and
a `dev` [variant](php.md#variants); `dev` is `prod` plus Xdebug, Node.js and npm. The PHP 8.6 images are thread-safe
(ZTS) and have fewer extensions, without Xdebug, and the `frankenphp` and `rapira` images are thread-safe in every PHP
version. `latest` selects PHP 8.5 `prod`, which skips Composer at startup and is not the development default.

```bash
docker buildx imagetools inspect ghcr.io/yii2-extensions/apache:8.5-debian-dev
docker pull ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

Use the exact tag or digest you inspected. A successful local Bake build does not prove that a tag is published. A
missing or denied manifest can mean a wrong tag or registry access problem; do not substitute an invented tag. Rolling
tags require a pull and container recreation to adopt updates.

To confirm that a digest was published by this repository's release workflow, verify its cosign signature and read its
SBOM and provenance as shown in [Verify an image](tags.md#verify-an-image).

The `fpm`, `cli`, `road-runner`, `frankenphp` and `rapira` flavors use `/app`, `public/` and unprivileged ports. The
`apache` flavor keeps `/var/www/app`, `web/` and ports 80 and 443 until a major release; `APP_BASE_DIR`,
`APP_PUBLIC_DIR`, `APACHE_HTTP_PORT` and `APACHE_HTTPS_PORT` move them. The `fpm`, `cli` and `road-runner` images of one
release share their root filesystem layer, so a host that runs two of them pulls and stores it once; the `cli` and
`road-runner` images therefore also contain the PHP-FPM binary, which they never start, and the `road-runner` image adds
the `rr` binary in a second layer. The `frankenphp` image is built on the upstream
[`dunglas/frankenphp`](https://hub.docker.com/r/dunglas/frankenphp) image, whose FrankenPHP binary is linked against a
thread-safe (ZTS) PHP of the same version: its root filesystem layer holds that PHP, the same extensions and the binary.
The `rapira` image is built the same way on the upstream `ghcr.io/rapira-rs/rapira` image.

## Match the document root

The `fpm`, `cli`, `road-runner`, `frankenphp` and `rapira` flavors default to `/app` with its `public/` directory, which
the [Yii 22.0 basic template on branch `22`](https://github.com/yiisoft/yii2-app-basic/tree/22/public) uses. The
`apache` flavor defaults to `/var/www/app` and `web/`, as the templates with `web/index.php` have it. To serve an
application whose entry script is `public/index.php` with the `apache` flavor, name its public directory:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 \
    -e APP_PUBLIC_DIR=public -v "$PWD":/var/www/app ghcr.io/yii2-extensions/apache:8.5-debian-dev
```

`APP_PUBLIC_DIR` sets the document root, and the entrypoint creates its `assets` directory. `APP_BASE_DIR` moves the
whole application, for example to `/app`, the default of the other flavors; see the
[application directory](configuration.md#application-directory), also for `APACHE_DOCUMENT_ROOT`, which serves a
directory outside the application. An advanced template names `frontend/web` or `backend/web` the same way and prepares
its own runtime directories. See the
[Yii installation guide](https://yii2-framework.github.io/docs/guide/start-installation/) for application creation; keep
that separate from pulling a runtime image.

## Start the application

Start from the quick start of your flavor: [`apache`](apache.md#quick-start), [`fpm`](fpm.md#php-fpm-behind-nginx),
[`road-runner`](road-runner.md#quick-start), [`frankenphp`](frankenphp.md#quick-start),
[`rapira`](rapira.md#quick-start) or [`cli`](cli.md#console-commands). On Linux, run as your host UID:GID and grant that
user access to the mounted project. The entrypoint creates `runtime/` and the `assets/` directory of the public
directory (`web/` in `apache`, `public/` in the other flavors), and the directories of `CUSTOM_DIRECTORIES`; Composer
also needs write access when it installs dependencies. Avoid root startup on a developer checkout: its Composer
permission repair can recursively change project ownership. A UID without an account in the image gets a private home
for Composer and npm; see [Users and privileges](users.md#home-of-the-container-user).

Compose reads `.env` for interpolation; it does not automatically pass every value to the container. To use the
repository's [.env.example](../.env.example), copy it to an application-specific file, review its development values,
and reference it using `env_file:` or `docker run --env-file`. It is an example, not the image defaults: notably it
disables automatic certificate generation and enables displayed PHP errors.

Check container logs, `/health`, and an application route. A healthy PHP stack does not prove the application's routes,
database credentials or migrations work. [Configuration](configuration.md) describes startup behavior and
[testing](testing.md) explains isolated validation.

## Build an application image

For production, build an application image on top of `prod` so the code and its dependencies are part of the image:

```dockerfile
FROM ghcr.io/yii2-extensions/apache:8.5-debian-prod

COPY --chown=www-data:www-data . /var/www/app
RUN composer install --no-dev --optimize-autoloader --no-interaction --no-progress
```

Keep credentials, `.env`, `.git`, local `vendor/`, `node_modules/`, runtime files, and uploads out of the build context
with an application `.dockerignore`. Include `composer.lock`; decide which application Composer scripts and plugins may
run during the build. The image does not configure your database or persist uploaded files.

[Back to documentation](../README.md#documentation)
