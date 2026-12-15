# Install a Docker environment

These images provide PHP, Composer and optional development tools for an existing Yii application, in five flavors:
Apache in front of PHP-FPM (`apache`), PHP-FPM alone behind a web server of your choice (`fpm`), the PHP command line
(`cli`), RoadRunner serving HTTP through PHP worker processes (`road-runner`), and FrankenPHP serving HTTP with PHP in
its own threads (`frankenphp`). They are not PHP extensions and are not installed with `composer require`.

## Requirements

- A running [Docker Engine](https://docs.docker.com/engine/install/) or Docker Desktop, with access to its daemon.
- A Linux container platform: `linux/amd64` or `linux/arm64` for the published stable images.
- An application with `composer.json`, preferably `composer.lock`, and a Web entry point such as `web/index.php` or
  `public/index.php`.
- For the `fpm` flavor, a web server container that talks FastCGI, such as nginx.
- For the `road-runner` flavor, an application that runs the RoadRunner worker loop, with the Composer packages
  `roadrunner/http` and a PSR-7 implementation such as `nyholm/psr7`.
- For the worker mode of the `frankenphp` flavor, an entry script that runs the FrankenPHP worker loop
  (`frankenphp_handle_request()`); its default classic mode runs any entry script.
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

Read the [flavor](../README.md#flavors), [tag](../README.md#tags) and [variant](../README.md#variants) tables. Each
flavor is its own package with the same tags: `ghcr.io/yii2-extensions/apache`, `ghcr.io/yii2-extensions/fpm`,
`ghcr.io/yii2-extensions/cli`, `ghcr.io/yii2-extensions/road-runner` and `ghcr.io/yii2-extensions/frankenphp`. PHP 8.3,
8.4, 8.5 and 8.6 have `prod`, `dev` and `full` variants; the PHP 8.6 images, published from v2.7.0, are thread-safe
(ZTS) and have fewer extensions, without Xdebug (see the variant table), and the `frankenphp` images are thread-safe in
every PHP version. `latest` currently selects PHP 8.5 `prod`, which skips Composer at startup and is not the development
default. The `fpm` and `cli` packages exist from v2.6.0, the `road-runner` package from v2.8.0, the `frankenphp` package
from v2.10.0.

```bash
docker buildx imagetools inspect ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
docker pull ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

Use the exact tag or digest you inspected. A successful local Bake build does not prove that a tag is published. A
missing or denied manifest can mean a wrong tag or registry access problem; do not substitute an invented tag. Rolling
tags require a pull and container recreation to adopt updates.

To confirm that a digest was published by this repository's release workflow, verify its cosign signature and read its
SBOM and provenance as shown in [Verify an image](../README.md#verify-an-image). Frozen tags are signed from v2.7.0;
those of v2.6.0 and earlier releases are not.

Frozen tags are kept for ever, with everything they reference; their signatures are kept in the `signatures` package. A
weekly [registry cleanup](testing.md#registry-cleanup) lists, and once the maintainers switch deletion on removes, every
image version that no tag reaches and that is more than 14 days old, such as the digests a rolling tag left behind. To
pin a digest for longer, pin the digest of a frozen tag.

## Match the document root

The `fpm`, `cli`, `road-runner` and `frankenphp` flavors default to `/app` with its `public/` directory, which the Yii
22.0 basic template uses; this section concerns the `apache` flavor, which defaults to `/var/www/app/web`. The
[Yii 22.0 basic template on branch `22`](https://github.com/yiisoft/yii2-app-basic/tree/22/public) uses `public/`
instead; templates with `web/index.php` use the image default. From the Yii 22.0 application's root, prepare its
writable directories and pass its actual document root:

```bash
mkdir -p runtime public/assets
docker run -d --name yii22-app --user "$(id -u):$(id -g)" \
    -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 \
    -e APACHE_DOCUMENT_ROOT=/var/www/app/public \
    --mount type=bind,src="$PWD",dst=/var/www/app \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.5.0
```

`APACHE_DOCUMENT_ROOT` is all the image needs from `v2.5.0`: Apache reads the `.htaccess` front-controller rules of that
directory and serves the assets published under it. The `v2.0.0` image also needed its virtual-host configuration
(`/etc/apache2/conf-available/vhost-common.conf`) copied out, adapted to the directory and mounted back; use a newer tag
instead.

With Compose, add `APACHE_DOCUMENT_ROOT: /var/www/app/public` to the service environment. The entrypoint's generic
`web/assets` setup does not prepare every custom document root; ensure the application's own public assets path is
writable. Advanced templates similarly need the correct `frontend/web` or `backend/web` and their own runtime paths.

Images from `v2.6.0` accept `APP_PUBLIC_DIR=public` instead of `APACHE_DOCUMENT_ROOT`: it sets the document root and the
entrypoint also creates `public/assets` and `public/uploads`. `APP_BASE_DIR` moves the whole application, for example to
`/app`; see the [application directory](configuration.md#application-directory). See the
[Yii installation guide](https://yii2-framework.github.io/docs/guide/start-installation/) for application creation; keep
that separate from pulling a runtime image.

## Start the application

Use the [README quick start](../README.md#quick-start) for `docker run` or Compose, and its
[nginx](../README.md#php-fpm-behind-nginx), [RoadRunner](../README.md#roadrunner), [FrankenPHP](../README.md#frankenphp)
and [command line](../README.md#console-commands-and-queue-workers) sections for the `fpm`, `road-runner`, `frankenphp`
and `cli` flavors. On Linux, run as your host UID:GID and grant that user access to the mounted project. The entrypoint
creates `runtime/` and the `assets/` and `uploads/` directories of the public directory (`web/` in `apache`, `public/`
in the other flavors); Composer also needs write access when it installs dependencies. Avoid root startup on a developer
checkout: its Composer permission repair can recursively change project ownership.

An arbitrary UID has a temporary Composer home during automatic installation. For a manual Composer command, set a
writable cache explicitly as shown in [usage examples](examples.md#composer-and-console-commands).

Compose reads `.env` for interpolation; it does not automatically pass every value to the container. To use the
repository's [.env.example](../.env.example), copy it to an application-specific file, review its development values,
and reference it using `env_file:` or `docker run --env-file`. It is an example, not the image defaults: notably it
disables automatic certificate generation and enables displayed PHP errors.

Check container logs, `/health`, and an application route. A healthy PHP stack does not prove the application's routes,
database credentials or migrations work. [Configuration](configuration.md) describes startup behavior and
[testing](testing.md) explains isolated validation.

[Back to documentation](../README.md#documentation)
