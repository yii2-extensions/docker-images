# Extensions and derived images

Every variant loads apcu, bcmath, gd, imagick, intl, opcache, pcntl, pdo_mysql, pdo_pgsql, redis, sockets and zip (see
[Variants](php.md#variants) for `dev` and for PHP 8.6). Anything else is added in a derived image.

## Install an extension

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

## Optional extensions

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

## Ghostscript and git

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

## Startup steps of a derived image

A derived image runs its own startup steps by copying shell scripts into `/etc/entrypoint.d`, which the image ships
empty:

```dockerfile
COPY --chmod=0755 docker/entrypoint.d/ /etc/entrypoint.d/
```

The entrypoint runs every `*.sh` file there in version order of the names (`9-a.sh` before `10-b.sh`), after its own
steps and before the stack (`supervisord`, PHP-FPM, RoadRunner, FrankenPHP, Rapira) or the command starts, as the
container user, with the command as arguments; a hook that fails stops the container. Symbolic links are followed, and
the file a hook resolves to is what runs. In root mode it runs a hook only when that file, the hook directory and every
directory above them belong to root and only root can write them. See [startup hooks](configuration.md#startup-hooks).

[Back to documentation](../README.md#documentation)
