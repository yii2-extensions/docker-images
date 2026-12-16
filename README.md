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
    <em>Debian Trixie images for Yii2 applications: Apache 2.4 with PHP-FPM and HTTP/2, PHP-FPM alone, the PHP command line, RoadRunner, and FrankenPHP</em>
</p>
<!-- markdownlint-enable MD041 -->

These are container images, not Composer extensions. Use them to run an existing Yii application; they do not create an
application or install the Yii framework by themselves.

The images come in five flavors that share the same extensions, variants, user model and entrypoint: each prepares the
application at startup (directories, Composer, migrations, the startup hooks of a derived image) through an entrypoint
configured with environment variables.

- **`apache`** runs Apache (event MPM, HTTP/2, HTTPS) in front of PHP-FPM under `supervisord` and serves the application
  from `/var/www/app/web` (or the directories set by `APP_BASE_DIR` and `APP_PUBLIC_DIR`).
- **`fpm`** runs PHP-FPM alone, answering FastCGI on port 9000 to a web server in another container, such as
  [nginx](#php-fpm-behind-nginx), for the application in `/app` with its public directory `public/`.
- **`cli`** runs the PHP command line: console commands, [queue workers](#console-commands-and-queue-workers) and CI
  jobs, for the application in `/app`.
- **`road-runner`** runs [RoadRunner](https://roadrunner.dev/), which answers HTTP on port 8080 itself, serving the
  files of `public/` and passing every other request to long-running PHP [worker processes](#roadrunner) of the
  application in `/app`.
- **`frankenphp`** runs [FrankenPHP](https://frankenphp.dev/), a PHP application server built on Caddy, which answers
  HTTP on port 8080 itself, serving the files of `public/` and running the entry script of the application in `/app` for
  every request (classic mode) or in long-running [workers](#frankenphp) (worker mode).

## Flavors

| Flavor        | Image                                 | Main process                      | Application        | Port               | Stop signal | Health check             |
| ------------- | ------------------------------------- | --------------------------------- | ------------------ | ------------------ | ----------- | ------------------------ |
| `apache`      | `ghcr.io/yii2-extensions/apache`      | `supervisord`: Apache and PHP-FPM | `/var/www/app/web` | HTTP 80, HTTPS 443 | `SIGTERM`   | HTTP request to PHP-FPM  |
| `fpm`         | `ghcr.io/yii2-extensions/fpm`         | PHP-FPM                           | `/app/public`      | FastCGI 9000       | `SIGQUIT`   | FastCGI ping to PHP-FPM  |
| `cli`         | `ghcr.io/yii2-extensions/cli`         | the command, under `tini`         | `/app`             | none               | `SIGTERM`   | none                     |
| `road-runner` | `ghcr.io/yii2-extensions/road-runner` | RoadRunner, under `tini`          | `/app/public`      | HTTP 8080          | `SIGTERM`   | RoadRunner status plugin |
| `frankenphp`  | `ghcr.io/yii2-extensions/frankenphp`  | FrankenPHP, under `tini`          | `/app/public`      | HTTP 8080          | `SIGTERM`   | HTTP request to Caddy    |

The `fpm`, `cli`, `road-runner` and `frankenphp` flavors use `/app`, `public/` and unprivileged ports. The `apache`
flavor keeps `/var/www/app`, `web/` and ports 80 and 443 until a major release; `APP_BASE_DIR`, `APP_PUBLIC_DIR`,
`APACHE_HTTP_PORT` and `APACHE_HTTPS_PORT` move them. The `fpm`, `cli` and `road-runner` images of one release share
their root filesystem layer, so a host that runs two of them pulls and stores it once; the `cli` and `road-runner`
images therefore also contain the PHP-FPM binary, which they never start, and the `road-runner` image adds the `rr`
binary in a second layer. The `frankenphp` image is built on the upstream
[`dunglas/frankenphp`](https://hub.docker.com/r/dunglas/frankenphp) image, whose FrankenPHP binary is linked against a
thread-safe (ZTS) PHP of the same version: its root filesystem layer holds that PHP, the same extensions and the binary.

## Tags

Images are published for `linux/amd64` and `linux/arm64` to one package per flavor, `ghcr.io/yii2-extensions/apache`,
`ghcr.io/yii2-extensions/fpm`, `ghcr.io/yii2-extensions/cli`, `ghcr.io/yii2-extensions/road-runner` and
`ghcr.io/yii2-extensions/frankenphp`, with the same tags in each.

| Tag                                 | Example                  | Lifecycle                                                                                   |
| ----------------------------------- | ------------------------ | ------------------------------------------------------------------------------------------- |
| `<php>-debian-<variant>`            | `8.5-debian-prod`        | Rolling: rebuilt weekly from the latest release to pick up PHP and Debian security patches. |
| `<php>-debian-<variant>-v<version>` | `8.5-debian-prod-v2.0.0` | Frozen at release time.                                                                     |
| `latest`                            | `latest`                 | Rolling: the `prod` variant of PHP 8.5.                                                     |

The `fpm` and `cli` packages start with v2.6.0; their frozen tags exist from that release on. PHP 8.6 tags exist from
v2.7.0. The `road-runner` package starts with v2.8.0, the `frankenphp` package with v2.10.0.

- PHP versions: `8.3`, `8.4`, `8.5`, `8.6`. The PHP 8.6 images are thread-safe (ZTS), as upstream builds every PHP 8.6
  image, and have fewer extensions (see [Variants](#variants)); PHP 8.3 to 8.5 are not thread-safe (NTS), except in the
  `frankenphp` flavor, which is thread-safe in every version.
- Variants: `prod`, `dev`.

Rolling tags move when the release workflow rebuilds them; an existing container does not update itself. Pull the
selected tag and recreate your container to use a newer image. Use a frozen release tag, or pin the registry digest of a
frozen tag, when you need a fixed image: once the
[registry cleanup](https://github.com/yii2-extensions/docker-images/blob/main/docs/testing.md#registry-cleanup) is
switched on, a digest that no tag points to any more is removed when it is more than 14 days old. Verify availability
before changing versions:

```bash
docker buildx imagetools inspect ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

The release workflow publishes stable versions only. Locally generated Bake tags are not evidence that those images
exist in the registry.

Image layers are reproducible: two builds of the same sources from the same upstream images, Debian packages and
extension releases give the same layers, so a rebuild whose content did not change uploads no layer again, and pulling a
rolling tag after it moved downloads only the layers whose content changed (an update of a Debian package, of PHP or of
an extension changes the root filesystem layer, which holds them all). For that, every file time in an image that is
newer than a fixed date, `SOURCE_DATE_EPOCH` in `docker-bake.hcl` (2026-12-11), is set to that date, and the image's own
creation time (`docker image inspect --format '{{.Created}}'`) is that date as well; the time of the build is the
`org.opencontainers.image.created` label.

## Verify an image

The release workflow signs every manifest list it publishes with
[cosign](https://docs.sigstore.dev/cosign/system_config/installation/) keyless signing, and every platform image carries
an SPDX SBOM and a SLSA provenance attestation, in every package. The signatures live in a package of their own,
`ghcr.io/yii2-extensions/signatures`, so that each image package lists image tags only; `COSIGN_REPOSITORY` tells cosign
to look there. Frozen tags are signed from v2.7.0; those of v2.6.0 carry the attestations only, and those of v2.5.0 and
earlier releases neither. The weekly rebuild signs the rolling tags. Resolve the tag to a digest, verify that digest,
then use it (set `image` to the package of your flavor):

```bash
image=ghcr.io/yii2-extensions/apache
digest="$(docker buildx imagetools inspect "$image:8.5-debian-prod" --format '{{.Manifest.Digest}}')"

COSIGN_REPOSITORY=ghcr.io/yii2-extensions/signatures cosign verify "$image@$digest" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-identity-regexp '^https://github\.com/yii2-extensions/docker-images/\.github/workflows/release\.yml@refs/(heads/main|tags/v[0-9]+\.[0-9]+\.[0-9]+)$'

docker buildx imagetools inspect "$image@$digest" --format '{{json .Provenance}}'
docker buildx imagetools inspect "$image@$digest" --format '{{json (index .SBOM "linux/amd64").SPDX}}'
```

The signature covers the manifest list, which names each platform image and its attestations by digest, so
`docker pull "$image@$digest"` gets the verified image. The provenance of each platform records the source commit
(`runDetails.metadata.buildkit_metadata.vcs`), the build arguments and the base image digests.

## Image labels

The images carry these labels, readable with `docker image inspect --format '{{json .Config.Labels}}' IMAGE`:

| Label                                                              | Value                                                                                     |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------- |
| `org.opencontainers.image.title`, `description`, `documentation`   | Name of the flavor, PHP version and variant, link to this README.                         |
| `org.opencontainers.image.source`, `licenses`, `vendor`, `authors` | This repository, `BSD-3-Clause`, `yii2-extensions`.                                       |
| `org.opencontainers.image.version`                                 | Release the image was built from (`X.Y.Z`), also on weekly rebuilds; `dev` otherwise.     |
| `org.opencontainers.image.created`, `revision`                     | Build time and source commit, on every image built by CI.                                 |
| `org.opencontainers.image.base.name`                               | Upstream image the build starts from, such as `php:8.5-fpm-trixie`.                       |
| `io.github.yii2-extensions.flavor`                                 | `apache`, `fpm`, `cli`, `road-runner` or `frankenphp`.                                    |
| `io.github.yii2-extensions.php.version`, `build.type`              | PHP version (`8.5`) and variant (`prod`, `dev`).                                          |
| `io.github.yii2-extensions.debian.version`                         | `trixie`.                                                                                 |
| `io.github.yii2-extensions.apache.version`                         | `2.4`, in the `apache` flavor only.                                                       |
| `io.github.yii2-extensions.roadrunner.version`                     | RoadRunner release of the `rr` binary, such as `3.4.0`, in the `road-runner` flavor only. |
| `io.github.yii2-extensions.frankenphp.version`                     | FrankenPHP release, such as `1.14.1`, in the `frankenphp` flavor only.                    |

In the `apache` flavor, the labels `php.version`, `build.type`, `apache.version`, `debian.version` and `maintainer`,
without a namespace, keep their values for compatibility; a future major release may remove them, so read the
`io.github.yii2-extensions.*` keys instead. The other flavors carry the namespaced keys only; the `base.name` of the
`frankenphp` flavor is the upstream FrankenPHP image, such as `dunglas/frankenphp:1.14.1-php8.5-trixie`. Images of
v2.5.0 and earlier lack the `io.github.yii2-extensions.*` keys, and their rolling tags lack `version`; images built
before the flavors lack `io.github.yii2-extensions.flavor` and are all `apache` images. The digest of the base image is
recorded in the provenance attestation rather than in a label. The image's own creation time
(`docker image inspect --format '{{.Created}}'`) is a fixed date (see [Tags](#tags)); the `created` label is the time of
the build.

## Quick start

First install [Docker Engine](https://docs.docker.com/engine/install/) or Docker Desktop and confirm `docker info`
succeeds. Docker Compose v2 or newer is needed only for Compose examples; Buildx is needed to build these images. Start
in an existing application root containing `composer.json` and a Web entry point. The default document root is `web/`;
the [Yii 22.0 basic template on branch `22`](https://github.com/yiisoft/yii2-app-basic/tree/22/public) uses `public/`
and needs the setting described in the installation guide. Match the application's own framework and PHP version
constraints. See [installation](docs/installation.md) for the complete setup.

Run the `dev` variant against that application in the current directory. On Linux, pass your own user so the files the
container creates (`vendor/`, `runtime/`, `web/assets/`) belong to you:

```bash
docker run -d --name app --user "$(id -u):$(id -g)" -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 -v "$PWD":/var/www/app \
    ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

The application answers on `http://localhost:8080` and, with a generated self-signed certificate, on
`https://localhost:8443`. Composer installs the dependencies at startup when `vendor/` is missing, as the container
user, so the project directory must be writable by it. Without `--user` the stack runs as `www-data` (UID 33), which can
suit Docker Desktop. A named volume must also have suitable ownership; mounting one does not grant UID 33 write access
automatically. On runtimes that keep ports below 1024 privileged (Kubernetes, `--network host`), set
`APACHE_HTTP_PORT=8080` and `APACHE_HTTPS_PORT=8443` and map `-p 8080:8080 -p 8443:8443` instead.

With Docker Compose, save this as `compose.yaml` in the application root:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    ports:
      - "127.0.0.1:8080:80"
      - "127.0.0.1:8443:443"
    volumes:
      - .:/var/www/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"
      FAIL_ON_COMPOSER_ERROR: "true"
```

```bash
APP_UID="$(id -u)" APP_GID="$(id -g)" docker compose up -d
docker compose logs app
curl --fail http://127.0.0.1:8080/health
```

`YII_ENV` and `YII_DEBUG` are available to PHP, but your application entry scripts must read them; setting container
variables does not override constants already defined by the application. The health endpoint checks the stack, so also
request an application route. [Usage examples](docs/examples.md) cover CLI commands and cleanup.

For production, build an application image on top of `prod` so the code and its dependencies are part of the image:

```dockerfile
FROM ghcr.io/yii2-extensions/apache:8.5-debian-prod-v2.0.0

COPY --chown=www-data:www-data . /var/www/app
RUN composer install --no-dev --optimize-autoloader --no-interaction --no-progress
```

Keep credentials, `.env`, `.git`, local `vendor/`, `node_modules/`, runtime files, and uploads out of the build context
with an application `.dockerignore`. Include `composer.lock`; decide which application Composer scripts and plugins may
run during the build. The image does not configure your database or persist uploaded files.

### PHP-FPM behind nginx

The `fpm` flavor answers FastCGI only; a web server in another container serves the files of `public/` and passes the
entry script to it. With Docker Compose, from an application whose entry script is `public/index.php` (as in the Yii
22.0 basic template), save this as `compose.yaml`:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/fpm:8.5-debian-dev
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    volumes:
      - .:/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"

  web:
    image: nginx/nginx-unprivileged:1.30-alpine
    depends_on:
      app:
        condition: service_healthy
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - ./public:/app/public:ro
      - ./docker/nginx/default.conf:/etc/nginx/conf.d/default.conf:ro
```

and this as `docker/nginx/default.conf`:

```nginx
server {
    listen 8080;
    root /app/public;

    # serve a file that exists; send every other request to the entry script
    location / {
        try_files $uri /index.php$is_args$args;
    }

    location = /index.php {
        include fastcgi_params;
        fastcgi_param SCRIPT_FILENAME $document_root$fastcgi_script_name;
        fastcgi_pass app:9000;
    }

    # refuse hidden files, and every PHP file but the entry script
    location ~ /\.(?!well-known(/|$)) {
        deny all;
    }

    location ~ \.php$ {
        deny all;
    }
}
```

```bash
APP_UID="$(id -u)" APP_GID="$(id -g)" docker compose up -d --wait
curl --fail http://127.0.0.1:8080/
```

nginx and PHP-FPM must see the application at the same path, here the default `APP_BASE_DIR`, `/app`, because nginx
names the script file to run: when you move it with `APP_BASE_DIR` or `APP_PUBLIC_DIR`, change the mounts and `root`
with it. Keep port 9000 on the Compose network and never publish it: FastCGI runs any PHP file its client names. The
server block passes the entry script only, so PHP-FPM's ping and status pages stay out of reach over HTTP. Composer
installs the dependencies at startup in `dev` as in the `apache` flavor, and `/app/runtime`, `/app/public/assets` and
`/app/public/uploads` belong to the `user:` you set.

### RoadRunner

The `road-runner` flavor runs [RoadRunner](https://roadrunner.dev/) in `/app`: it answers HTTP on port 8080, serves the
files of `public/` itself and passes every other request to PHP worker processes that start once and serve request after
request. The application provides the worker: its entry script runs the RoadRunner worker loop, with the Composer
packages `roadrunner/http` and a PSR-7 implementation such as `nyholm/psr7` (they require the `sockets` extension, which
every flavor loads). With Docker Compose, from an application whose entry script `public/index.php` is such a worker:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/road-runner:8.5-debian-dev
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - .:/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"
```

```bash
APP_UID="$(id -u)" APP_GID="$(id -g)" docker compose up -d --wait
curl --fail http://127.0.0.1:8080/
```

RoadRunner reads the application's `.rr.yaml` as it is, or the image's `/etc/rr.yaml` when the application has none. The
image and the configuration agree through environment variables that the file reads, such as
`address: "${ROADRUNNER_HTTP_ADDRESS}"`: the image's file reads all of them, and an application's own file should too,
otherwise the server listens where the file says and the health check, which asks the status plugin on
`ROADRUNNER_STATUS_ADDRESS`, fails. The entrypoint logs which file is used and which of those variables it does not
read. See [RoadRunner](docs/configuration.md#roadrunner) for the variables and a complete `.rr.yaml`. A worker's
standard output is its protocol with RoadRunner, so the image displays PHP errors on standard error, where RoadRunner
logs them. The workers keep the application in memory: restart the container to load code changes.

### FrankenPHP

The `frankenphp` flavor runs [FrankenPHP](https://frankenphp.dev/) in `/app`: it answers HTTP on port 8080, serves the
files of `public/` itself and runs the entry script `public/index.php` inside its own threads. In the default classic
mode every request runs the entry script from the start, so any application works as it is; with
`FRANKENPHP_MODE=worker` the entry script boots once per worker and serves request after request, which needs a worker
script that calls `frankenphp_handle_request()` (see [FrankenPHP](docs/configuration.md#frankenphp)). With Docker
Compose, from an application whose entry script is `public/index.php`:

```yaml
services:
  app:
    image: ghcr.io/yii2-extensions/frankenphp:8.5-debian-dev
    user: "${APP_UID:?Set APP_UID}:${APP_GID:?Set APP_GID}"
    ports:
      - "127.0.0.1:8080:8080"
    volumes:
      - .:/app
    environment:
      YII_ENV: dev
      YII_DEBUG: "1"
```

```bash
APP_UID="$(id -u)" APP_GID="$(id -g)" docker compose up -d --wait
curl --fail http://127.0.0.1:8080/
```

FrankenPHP reads the application's `Caddyfile` as it is, or the image's `/etc/frankenphp/Caddyfile` when the application
has none. The image and the Caddyfile agree through environment variables that the file reads, such as
`http://:{$FRANKENPHP_HTTP_PORT}`: the image's file reads all of them, and an application's own file should too,
otherwise the server listens where the file says and the health check, which asks for `HEALTHCHECK_PATH` on
`FRANKENPHP_HTTP_PORT`, fails. The entrypoint logs which file is used and which of those variables it does not read. The
image's file serves the files of `public/`, refuses hidden files and every PHP file but the entry script, and sends a
few security headers; see [FrankenPHP](docs/configuration.md#frankenphp) for the variables, the rules and a complete
`Caddyfile`. The upstream image's variables, such as `SERVER_NAME`, are not read by the image's file; the entrypoint
warns when one is set.

### Console commands and queue workers

The `cli` flavor runs the command you give it in `/app`, as the container user, and exits with its status:

```bash
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/app ghcr.io/yii2-extensions/cli:8.5-debian-dev \
    ./yii migrate --interactive=0
```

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
(`stop_grace_period`). The `cli` image installs no Composer dependencies at startup, in any variant, unless
`SKIP_COMPOSER_INSTALL=false`; without a command, `docker run -it` opens the interactive PHP shell.

## Variants

Every flavor has the two variants, with the same extensions, tools and PHP settings. `dev` loads the extensions of
`prod` and adds Xdebug, Node.js and npm, with the development PHP settings. Other extensions, such as the Oracle and SQL
Server drivers, are [optional](#optional-extensions).

| Variant | PHP extensions                                                                             | Tools                     |
| ------- | ------------------------------------------------------------------------------------------ | ------------------------- |
| `prod`  | apcu, bcmath, gd, imagick, intl, opcache, pcntl, pdo_mysql, pdo_pgsql, redis, sockets, zip | Composer                  |
| `dev`   | `prod` plus xdebug                                                                         | Composer, Node.js 24, npm |

- `prod`: OPcache without timestamp validation and with the tracing JIT, session cookies restricted to HTTPS
  (`session.cookie_secure`) and `SameSite=Strict`, `assert()` calls compiled out (`zend.assertions=-1`), no Composer
  install at startup by default.
- `dev`: OPcache revalidates files on every request, JIT disabled, Xdebug loaded, `assert()` calls executed
  (`zend.assertions=1`).

The `frankenphp` flavor serves its requests without the JIT in every variant, and with Xdebug a worker of its worker
mode is debugged at its boot only; see [FrankenPHP](docs/configuration.md#frankenphp).

The PHP 8.6 images add mbstring, which PHP 8.6 no longer bundles, and leave out the extensions whose latest release does
not build on PHP 8.6 yet: apcu, imagick, redis and xdebug. Their 8.6 `dev` images therefore have no Xdebug. Each one
returns when its release supports PHP 8.6; `docker-bake.hcl` names the release and the upstream issue of each.

Compressed size of the PHP 8.5 images:

| Variant | v1.1.0    | v2.0.0    |
| ------- | --------- | --------- |
| `prod`  | 232.9 MiB | 125.1 MiB |
| `dev`   | 235.3 MiB | 175.4 MiB |

## Configuration

The most common settings are listed below. See the [configuration reference](docs/configuration.md) for every variable,
its default, the flavors it applies to and the startup sequence. The `APACHE_*`, `SSL_*` and health endpoint rows
configure Apache, in the `apache` flavor only. The `PHP_*` variables apply to the requests of every server (PHP-FPM,
FrankenPHP, the RoadRunner workers); commands, and so the `cli` flavor, read `PHP_MEMORY_LIMIT` and `PHP_DATE_TIMEZONE`
only. The `fpm` flavor reads `ENABLE_FPM_STATUS` with another meaning (below). The `ROADRUNNER_*` rows apply to the
`road-runner` flavor only, the `FRANKENPHP_*` rows to the `frankenphp` flavor only.

| Variable                    | Default                                          | Description                                                                                                             |
| --------------------------- | ------------------------------------------------ | ----------------------------------------------------------------------------------------------------------------------- |
| `APP_BASE_DIR`              | `/var/www/app`, `/app` (other flavors)           | Application directory: startup steps, Composer, migrations.                                                             |
| `APP_PUBLIC_DIR`            | `web`, `public` (other flavors)                  | Public directory, relative to `APP_BASE_DIR`.                                                                           |
| `APACHE_DOCUMENT_ROOT`      | `/var/www/app/web`                               | Document root; any other value wins over `APP_PUBLIC_DIR`.                                                              |
| `APACHE_HTTP_PORT`          | `80`                                             | HTTP port inside the container.                                                                                         |
| `APACHE_HTTPS_PORT`         | `443`                                            | HTTPS port inside the container.                                                                                        |
| `APACHE_SSL_ENABLED`        | `true`                                           | HTTPS with HTTP/2 on `APACHE_HTTPS_PORT`.                                                                               |
| `APACHE_SSL_REDIRECT`       | `false`                                          | Redirect HTTP to HTTPS.                                                                                                 |
| `SSL_AUTO_GENERATE`         | `true`                                           | Generate a self-signed certificate when none is mounted.                                                                |
| `SSL_CERT_FILE`             | `/etc/apache2/ssl/cert.pem`                      | Mounted certificate, readable by the container user.                                                                    |
| `SSL_KEY_FILE`              | `/etc/apache2/ssl/key.pem`                       | Mounted private key, readable by the container user.                                                                    |
| `SKIP_COMPOSER_INSTALL`     | `true` for `prod` and `cli`, `false` otherwise   | Skip `composer install` at startup.                                                                                     |
| `YII_RUN_MIGRATIONS`        | `false`                                          | Run `yii migrate` at startup.                                                                                           |
| `WAIT_FOR_SERVICES`         | `false`                                          | Wait for the `DB_*_HOST` services before starting.                                                                      |
| `ENABLE_HEALTH_ENDPOINT`    | `true`                                           | Serve the public health endpoint at `HEALTHCHECK_PATH`.                                                                 |
| `ENABLE_FPM_STATUS`         | `false`                                          | `apache`: serve the PHP-FPM status and ping pages to loopback only. `fpm`: enable the status page.                      |
| `PHP_MEMORY_LIMIT`          | `256M`                                           | PHP memory limit of requests and commands; every `PHP_*` setting is listed in the docs.                                 |
| `ROADRUNNER_HTTP_ADDRESS`   | `0.0.0.0:8080`                                   | Address of RoadRunner's HTTP server, which the configuration file reads.                                                |
| `ROADRUNNER_STATUS_ADDRESS` | `127.0.0.1:2114`                                 | Address of RoadRunner's status plugin, which the configuration file reads and the health check asks.                    |
| `ROADRUNNER_CONFIG`         | unset                                            | RoadRunner configuration file instead of `.rr.yaml` in `APP_BASE_DIR`, absolute or relative to it.                      |
| `FRANKENPHP_MODE`           | `classic`                                        | `worker` boots the entry script once per worker; `classic` runs it for every request.                                   |
| `FRANKENPHP_HTTP_PORT`      | `8080`                                           | Port of FrankenPHP's HTTP server, which the Caddyfile reads.                                                            |
| `FRANKENPHP_CADDYFILE`      | unset                                            | Caddyfile instead of `Caddyfile` in `APP_BASE_DIR`, absolute or relative to it.                                         |
| `HEALTHCHECK_PATH`          | `/health`, `/health?plugin=http` (`road-runner`) | `apache`: path of the public health endpoint. `road-runner`: what the health check asks RoadRunner's status plugin for. |

In the `frankenphp` flavor, `HEALTHCHECK_PATH` (default `/.healthz`) is the path that its Caddyfile answers itself to
the loopback address and that the health check asks for.

In the `apache` flavor, `APP_BASE_DIR` and `APP_PUBLIC_DIR` default to the paths of earlier releases, so a container
that sets neither behaves as before. To mount the application at `/app` with its `public/` directory, the defaults of
the other flavors, set both and the working directory:
`-e APP_BASE_DIR=/app -e APP_PUBLIC_DIR=public -w /app -v "$PWD":/app` (see the
[application directory](docs/configuration.md#application-directory) for how they relate to `APACHE_DOCUMENT_ROOT`).

The `apache` flavor sends images, CSS, JavaScript and fonts with a browser cache lifetime of one year, which suits file
names that change with their content. When a changed file keeps its name, set `APACHE_STATIC_CACHE_MAX_AGE=0` (seconds)
so that browsers revalidate those files on every use; see [Apache and HTTPS](docs/configuration.md#apache-and-https).

The loopback-only guarantee belongs to Apache. In the `fpm` flavor, PHP-FPM answers its ping page, always configured for
the health check, and its status page, configured only with `ENABLE_FPM_STATUS=true`, to every FastCGI client that
reaches port 9000; the image publishes no port, and the web server in front of it decides whether HTTP clients reach
them (the [nginx example](#php-fpm-behind-nginx) routes neither). See
[PHP-FPM status](docs/configuration.md#php-fpm-status).

To use your own certificate, mount it and point the entrypoint at it:

```bash
docker run -d -p 80:80 -p 443:443 \
    -v /path/to/certs:/run/certs:ro \
    -e SSL_AUTO_GENERATE=false \
    -e SSL_CERT_FILE=/run/certs/fullchain.pem \
    -e SSL_KEY_FILE=/run/certs/privkey.pem \
    -e APACHE_SSL_REDIRECT=true \
    my-app
```

## Users and privileges

The whole stack runs as the container user: the entrypoint, then `supervisord`, Apache and PHP-FPM (`apache`), PHP-FPM
(`fpm`), RoadRunner and its workers (`road-runner`), FrankenPHP (`frankenphp`) or the command (`cli`). The default and
arbitrary-UID modes run without root; root mode is an explicit choice:

- **`www-data`** (default, the image declares `USER www-data`).
- **Any UID**, with `--user <uid>:<gid>` or Compose `user:`. The UID needs no account in the image, so files created in
  a bind-mounted project belong to the host user. The entrypoint cannot change ownership in this mode; when the
  application directory is not writable it says so and names the remedy.
- **Root**, as an explicit opt-in with `--user root`: the entrypoint initializes as root (directories, `FIX_PERMS`
  before a Composer install), then Apache and PHP-FPM drop their workers to `www-data`, as in v1, and RoadRunner starts
  as `www-data` with its workers, as does FrankenPHP; a `cli` command runs as root. Nothing root sources, executes or
  loads may be written by `www-data`, and the generated private key is readable by root only.

Runtime state (pid files, sockets, the Apache runtime environment, generated certificates, PHP sessions and temporary
files) lives under `/run/yii2` and is created at every start for the running user. In the two non-root modes no process
can gain root, so the class of privilege escalation that the root mode must guard against does not exist.

Ports 80 and 443 of the `apache` flavor work as a non-root user under `docker run`, because Docker allows unprivileged
processes to bind every port. Kubernetes, `--network host` and other runtimes that keep ports below 1024 privileged need
`APACHE_HTTP_PORT` and `APACHE_HTTPS_PORT` (for example `8080` and `8443`); the entrypoint stops with that remedy when
the configured port cannot be bound. The container side of the port mappings changes with them: `-p 8080:80` becomes
`-p 8080:8080`. Port 9000 of the `fpm` flavor and port 8080 of the `road-runner` and `frankenphp` flavors are
unprivileged; the `frankenphp` image also runs with `--cap-drop ALL` and `--security-opt no-new-privileges`, because it
removes the file capability that the upstream FrankenPHP binary carries. See the
[configuration reference](docs/configuration.md#users-and-privileges) for the read-only root filesystem flags.

## Health checks

- `apache`: `GET /health` returns a JSON status document produced by PHP-FPM. Change the path with `HEALTHCHECK_PATH` or
  disable it with `ENABLE_HEALTH_ENDPOINT=false`. The Docker `HEALTHCHECK` runs the `healthcheck` command, which
  requests the reserved, loopback-only `/__health` path through Apache and PHP-FPM. The container becomes unhealthy when
  either of them stops answering.
- `fpm`: the `healthcheck` command asks PHP-FPM itself for its ping page over FastCGI on port 9000, as the web server
  talks to it, and fails when no worker answers `pong` within three seconds. The ping page is `PHP_FPM_PING_PATH`; the
  web server does not route it.
- `cli`: no `HEALTHCHECK`; a command has nothing to probe, and a worker's health is the application's to define.
- `road-runner`: the `healthcheck` command asks RoadRunner's status plugin on `ROADRUNNER_STATUS_ADDRESS` for
  `HEALTHCHECK_PATH`, by default `/health?plugin=http`, which answers 200 while at least one HTTP worker is ready, and
  says why when it fails: no answer (RoadRunner not running, or a configuration file that does not enable the plugin on
  that address) or the status of the answer (503 while no worker is ready, for example while every worker fails at
  boot). A layer that wants a stricter probe sets `HEALTHCHECK_PATH=/ready?plugin=http`, which also fails while every
  worker is busy.
- `frankenphp`: the `healthcheck` command asks FrankenPHP on `FRANKENPHP_HTTP_PORT` for `HEALTHCHECK_PATH`, by default
  `/.healthz`, which the Caddyfile answers itself, without PHP, to the loopback address only, and says why when it
  fails: no answer (FrankenPHP not running, or a Caddyfile that listens elsewhere) or the status of the answer (a
  Caddyfile that does not answer the path). Workers that cannot boot end the container.
- While the container starts, the `HEALTHCHECK` probes every second (`--start-interval=1s`, Docker Engine 25 or newer),
  so Docker reports it healthy about a second after it answers; then every 30 seconds.

## Stopping

`docker stop` stops every flavor within Docker's and Compose's default 10-second grace period, in every user mode; the
`apache`, `fpm`, `road-runner` and `frankenphp` flavors let the requests in flight finish and exit with status 0:

- `apache`: `supervisord` stops Apache gracefully, giving those requests up to `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT`
  seconds (default `4`), then PHP-FPM.
- `fpm`: PHP-FPM receives `SIGQUIT`, the image's stop signal, and gives a request in flight up to
  `PHP_FPM_PROCESS_CONTROL_TIMEOUT` seconds (default `5`).
- `cli`: `tini` passes `SIGTERM` on to the command, which ends at once unless it handles the signal itself, as a queue
  worker does; the container then exits with the command's status (`143` when the signal ended it).
- `road-runner`: `tini` passes `SIGTERM` on to RoadRunner, which stops accepting requests, lets those in flight finish
  and stops its workers. A request that outlasts `ROADRUNNER_GRACE_PERIOD` (default `5`) still gets its answer, then
  RoadRunner exits with status 1; one still running after `ROADRUNNER_STOP_TIMEOUT` seconds (default: the grace period
  plus `2`) is cut, and the container exits with status 143.
- `frankenphp`: `tini` passes `SIGTERM` on to FrankenPHP, which stops accepting requests and lets those in flight
  finish, in both modes; one still running after `FRANKENPHP_STOP_TIMEOUT` seconds (default `7`) is cut, and the
  container exits with status 143.

See [Stopping](docs/configuration.md#stopping) for the sequences and for longer grace periods.

## Extending the image

The images of every flavor contain neither the compiler toolchain nor the PHP source tarball. The included
`install-extensions` command compiles extensions in a derived image in one step:

```dockerfile
FROM ghcr.io/yii2-extensions/apache:8.5-debian-prod

USER root
RUN install-extensions amqp
USER www-data
```

The image runs as `www-data`, so every step that installs packages or extensions needs `USER root` first, and the image
should switch back to `USER www-data` afterwards; `install-extensions` stops with that hint when it is not root.

It accepts the extension names and version syntax of
[`install-php-extensions`](https://github.com/mlocati/docker-php-extension-installer) (PECL and bundled extensions). It
downloads the exact PHP source the image was built from and verifies its SHA-256 checksum, installs the toolchain,
builds the extensions, then removes the toolchain, the source and the build-only packages while keeping the shared
libraries the new extensions load. The build fails when a library is left unresolved or PHP reports a startup warning.
The added size depends on the extensions and their runtime libraries.

### Optional extensions

memcached, mongodb, soap, tidy, yaml and the Oracle (oci8, pdo_oci) and SQL Server (pdo_sqlsrv, sqlsrv) drivers are in
neither variant. A project that needs them installs them in a derived image of the variant it uses:

```dockerfile
FROM ghcr.io/yii2-extensions/apache:8.5-debian-dev

USER root
RUN install-extensions memcached mongodb soap yaml
USER www-data
```

For oci8 and pdo_oci the installer downloads the Oracle Instant Client from `download.oracle.com`; for pdo_sqlsrv and
sqlsrv it adds the Microsoft package repository and installs the Microsoft ODBC Driver 18, accepting its license
(`ACCEPT_EULA=Y`), and leaves that repository configured, so a later `apt-get update` in the image contacts it too. Both
downloads come from those vendors at build time, so they fail when the vendor refuses the request. The SQL Server
drivers turn warnings into errors by default (`sqlsrv.WarningsReturnAsErrors=1`); to keep the setting of the earlier
`full` variant, add it with the drivers:

```dockerfile
USER root
RUN install-extensions pdo_sqlsrv sqlsrv \
    && echo 'sqlsrv.WarningsReturnAsErrors = 0' >"$PHP_INI_DIR/conf.d/zz-sqlsrv.ini"
USER www-data
```

The other settings of `full` for these drivers were their defaults. On PHP 8.6, memcached 3.4.0, yaml 2.3.0, pdo_oci
1.2.0 and pdo_sqlsrv and sqlsrv 5.13.3 do not build yet; mongodb, oci8, soap and tidy do.

Ghostscript is not included, so Imagick reads and writes raster formats (JPEG, PNG, WebP, GIF and others) but not PDF,
PS or EPS. Add it in a derived image when you need them:

```dockerfile
USER root
RUN apt-get update && apt-get install -y --no-install-recommends ghostscript && rm -rf /var/lib/apt/lists/*
USER www-data
```

git is not included either. Composer needs it for packages from VCS repositories (`"type": "vcs"`) and for
`--prefer-source`; add it the same way:

```dockerfile
USER root
RUN apt-get update && apt-get install -y --no-install-recommends git && rm -rf /var/lib/apt/lists/*
USER www-data
```

A derived image runs its own startup steps by copying shell scripts into `/etc/entrypoint.d`, which the image ships
empty:

```dockerfile
COPY --chmod=0755 docker/entrypoint.d/ /etc/entrypoint.d/
```

The entrypoint runs every `*.sh` file there in version order of the names (`9-a.sh` before `10-b.sh`), after its own
steps and before the stack (`supervisord`, PHP-FPM, RoadRunner, FrankenPHP) or the command starts, as the container
user, with the command as arguments; a hook that fails stops the container. Symbolic links are followed, and the file a
hook resolves to is what runs. In root mode it runs a hook only when that file, the hook directory and every directory
above them belong to root and only root can write them. See [startup hooks](docs/configuration.md#startup-hooks).

## Upgrading from v2

Version 3 contains breaking changes. Review each item before switching tags.

- **No `full` variant.** Its `-full` tags are no longer published and are removed from the registry. Use `dev` and add
  the extensions your tests need in a derived image (see [Optional extensions](#optional-extensions)):

  ```dockerfile
  FROM ghcr.io/yii2-extensions/apache:8.5-debian-dev

  USER root
  RUN install-extensions memcached mongodb oci8 pdo_oci pdo_sqlsrv soap sqlsrv tidy yaml
  USER www-data
  ```

  `full` also set `sqlsrv.WarningsReturnAsErrors = 0` (see [Optional extensions](#optional-extensions)), 512 MB of
  OPcache memory and 32 MB of interned strings; `dev` keeps 256 MB and 16 MB.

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
  (see [Users and privileges](docs/configuration.md#users-and-privileges)); `/var/www/.npm` is gone, so a volume mounted
  there no longer holds npm's cache, and the `-e COMPOSER_HOME=...` of earlier examples is no longer needed.
- **One source for the PHP settings.** The `PHP_*` variables are read from `server.ini`, which PHP-FPM, FrankenPHP and
  the RoadRunner workers load, and no longer appear in `docker inspect`; their defaults are unchanged and listed in the
  [configuration reference](docs/configuration.md#php). PHP-FPM no longer locks them with `php_admin_value`: the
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
  use the included `install-extensions` command (see [Extending the image](#extending-the-image)).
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
  (see the [configuration reference](docs/configuration.md#xdebug)).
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
to `4` since the container stops Apache gracefully (see [Stopping](#stopping)); v1 and earlier v2 releases set `10`
without ever using it.

## Development

See [testing](docs/testing.md) for isolated runtime validation and the distinction between the fixture and a real
application test. No build command below publishes images; never use the `digest-*` targets for local validation.

`docker-bake.hcl` is the single source of truth for flavors, PHP versions, the RoadRunner and FrankenPHP releases,
variants and tags. Adding a PHP version is one entry in its `PHP` variable; an entry whose `base` differs from `version`
(a release candidate, such as `<version>-rc`) is experimental, excluded from the default group, built only by naming its
targets and never published. `latest` follows the `LATEST_PHP` variable, not the newest version. Targets are named
`image-<flavor>-<php>-<variant>`, such as `image-apache-8-5-dev`. One Dockerfile, `src/Dockerfile`, builds every flavor
from the same PHP and extension stages, which start from the upstream FrankenPHP image for `frankenphp` (the
`PHP_UPSTREAM` build argument that `docker-bake.hcl` passes).

```bash
# Build every stable image (every flavor, PHP 8.3 to 8.6, all variants)
docker buildx bake

# Build one image and load it into the local image store
docker buildx bake image-fpm-8-5-dev --load

# Print every image target as JSON
docker buildx bake --print image

# Run the image contract tests against a local image (requires bats-core)
bash tests/run.sh ghcr.io/yii2-extensions/fpm:8.5-debian-dev
```

`SOURCE_DATE_EPOCH` in `docker-bake.hcl` is the fixed time that makes the layers reproducible (see [Tags](#tags)); an
environment variable of that name overrides it. Change it only on purpose: every layer of every image then changes, and
the next release uploads all of them again. The `digest-*` targets rewrite the file times of the layers to it, and so
does CI for the images it loads to test them; `--load` alone keeps the times of the build, so the layers of such an
image differ from the published ones in file times only. To load the layers a release publishes, set the output instead:

```bash
docker buildx bake image-fpm-8-5-dev --set '*.output=type=docker,rewrite-timestamp=true'
```

The [image contract tests](docs/testing.md#run-the-image-contract-tests) state the guarantees of this README and the
guides, one behavior per test, and run against every image before it is published: a release publishes only image
digests that passed them.

Continuous integration:

| Workflow       | Trigger                                    | Purpose                                                                                                                                                                                                                                      |
| -------------- | ------------------------------------------ | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `build.yml`    | Pull requests, pushes to `main`            | Builds every flavor and PHP version on both architectures and tests every image.                                                                                                                                                             |
| `release.yml`  | Tags `vX.Y.Z`, weekly schedule, manual run | Publishes and signs a release; the weekly run rebuilds the latest one and moves the rolling tags.                                                                                                                                            |
| `cleanup.yml`  | Weekly schedule (Tuesdays), manual run     | Lists the image versions no tag reaches, older than 14 days; deletes them once switched on ([registry cleanup](https://github.com/yii2-extensions/docker-images/blob/main/docs/testing.md#registry-cleanup)). Frozen tags are never removed. |
| `quality.yml`  | Pull requests, pushes                      | Organization quality checks, Hadolint and ShellCheck.                                                                                                                                                                                        |
| `security.yml` | Pull requests, pushes                      | Organization security checks.                                                                                                                                                                                                                |

## Documentation

Practical guides for selecting images, running Yii applications, and validating containers.

- 📚 [Installation Guide](https://github.com/yii2-extensions/docker-images/blob/main/docs/installation.md): image tags,
  application mounts, and startup.
- ⚙️ [Configuration Guide](https://github.com/yii2-extensions/docker-images/blob/main/docs/configuration.md):
  environment variables, ports, and permissions.
- 💡 [Usage Examples](https://github.com/yii2-extensions/docker-images/blob/main/docs/examples.md): Compose, CLI
  commands, and application images.
- 🔄 [Upgrading from v2](#upgrading-from-v2)
- 🔄 [Upgrading from v1](#upgrading-from-v1)
- 🧪 [Testing Guide](https://github.com/yii2-extensions/docker-images/blob/main/docs/testing.md): image contract tests,
  isolated image checks and application validation.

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
