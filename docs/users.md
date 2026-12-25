# Users and privileges

The whole stack runs as the container user: the entrypoint, then `supervisord`, Apache and PHP-FPM (`apache`), PHP-FPM
(`fpm`), RoadRunner and its workers (`road-runner`), FrankenPHP (`frankenphp`), Rapira (`rapira`) or the command
(`cli`). The default and arbitrary-UID modes run without root; root mode is an explicit choice:

- **`www-data`** (default, the image declares `USER www-data`).
- **Any UID**, with `--user <uid>:<gid>` or Compose `user:`. The UID needs no account in the image, so files created in
  a bind-mounted project belong to the host user. The entrypoint cannot change ownership in this mode; when the
  application directory is not writable it says so and names the remedy.
- **Root**, as an explicit opt-in with `--user root`: the entrypoint initializes as root (directories, `FIX_PERMS`
  before a Composer install), then Apache and PHP-FPM drop their workers to `www-data`, as in v1, and RoadRunner starts
  as `www-data` with its workers, as do FrankenPHP and Rapira; a `cli` command runs as root. Nothing root sources,
  executes or loads may be written by `www-data`, and the generated private key is readable by root only.

Runtime state (pid files, sockets, the Apache runtime environment, generated certificates, PHP sessions and temporary
files) lives under `/run/yii2` and is created at every start for the running user. In the two non-root modes no process
can gain root, so the class of privilege escalation that the root mode must guard against does not exist.

`supervisord` cannot assign programs to another user unless it is root, so custom programs in `/etc/supervisor/conf.d`
of the `apache` flavor only keep `user=` lines in root mode.

## Runtime state

| Path                   | Content                                                                        | Flavors         |
| ---------------------- | ------------------------------------------------------------------------------ | --------------- |
| `/run/yii2/apache`     | `runtime.env` (defines, ports, certificate paths), pid file, locks, SSL caches | `apache`        |
| `/run/yii2/php`        | PHP-FPM socket                                                                 | `apache`        |
| `/run/yii2/supervisor` | `supervisord` pid file and control socket                                      | `apache`        |
| `/run/yii2/ssl`        | Generated self-signed certificate and key                                      | `apache`        |
| `/run/yii2/sessions`   | PHP sessions (`PHP_SESSION_PATH`)                                              | every server    |
| `/run/yii2/rapira`     | Rapira configuration file the entrypoint writes                                | `rapira`        |
| `/run/yii2/tmp`        | PHP upload and temporary files                                                 | `apache`, `fpm` |
| `/run/yii2/home/<uid>` | Home of one user for `composer`, `npm` and `npx` (see below)                   | every flavor    |

The entrypoint creates the directories of its flavor at every start for the running user; in root mode they belong to
root, except `sessions` and `tmp`, which belong to `www-data`, and `home`, which every user can add its own directory
to. The private homes are created on first use (see below). Apart from them, the sessions of `road-runner`, `frankenphp`
and `rapira`, and the configuration file of `rapira`, the `cli`, `road-runner`, `frankenphp` and `rapira` flavors keep
no state there: the command line uses `/tmp`, RoadRunner talks to its workers through pipes, FrankenPHP keeps Caddy's
state and PHP's temporary files in `/tmp`, and Rapira PHP's temporary files. `/etc/apache2/envvars` sources
`runtime.env` only when the calling user owns it, so run `docker exec` as the container user (the default) to get the
same Apache configuration. In root mode nothing that root sources, executes or loads as configuration is writable by
`www-data`; in the non-root modes no process can become root.

In the `apache` flavor `supervisord` logs one `CRIT` line at startup,
`Server 'unix_http_server' running without any HTTP authentication checking`: its control socket,
`/run/yii2/supervisor/supervisor.sock`, is private to the container user (mode 0700), so it needs none.

## Home of the container user

`composer`, and in `dev` `npm` and `npx`, run through a small wrapper. A user that cannot write its home, which is every
user but root (`www-data` has `/var/www`, owned by root, and a UID without an account in the image has `/`), gets the
private home `/run/yii2/home/<uid>`, created with mode 0700, for npm's cache and configuration; the wrapper refuses one
that belongs to another user. When that user cannot write `COMPOSER_HOME` either (any UID but `www-data`), the Composer
home and its cache move there too. Root and `www-data` keep `/var/www/.composer`, and an explicit writable `HOME` or
`COMPOSER_HOME` wins. The same applies under the entrypoint, in a hook and in `docker exec`, so
`composer config --global` and `npm config set` work for every user. The home lasts as long as the container; with a
read-only `/run/yii2` the tools keep the home they have.

## Read-only root filesystem

A read-only root filesystem works with tmpfs mounts for the runtime state and the temporary directory, plus writable
application directories when the application is part of the image (`/app/runtime` and `/app/public/assets` in the other
flavors):

```bash
docker run -d --read-only --tmpfs /run/yii2:mode=1777 --tmpfs /tmp:mode=1777 \
    --tmpfs /var/www/app/runtime:uid=33,gid=33 --tmpfs /var/www/app/web/assets:uid=33,gid=33 \
    -p 127.0.0.1:8080:80 -p 127.0.0.1:8443:443 my-app
```

## Ports and capabilities

Ports 80 and 443 of the `apache` flavor can be bound by a non-root user under `docker run` (Docker sets
`net.ipv4.ip_unprivileged_port_start=0`). Kubernetes and `--network host` usually keep the 1024 limit: set
`APACHE_HTTP_PORT=8080` and `APACHE_HTTPS_PORT=8443` and map or expose those ports. The entrypoint stops with this
remedy when a configured port is privileged for the running user. PHP-FPM of the `fpm` flavor listens on port 9000 on
every address of the container, for the web server on the same network; never publish that port. RoadRunner of the
`road-runner` flavor serves HTTP on `ROADRUNNER_HTTP_ADDRESS` (port 8080 on every address by default) and its status
plugin on loopback port 2114. FrankenPHP of the `frankenphp` flavor serves HTTP on `FRANKENPHP_HTTP_PORT` (8080) on
every address, its admin API nowhere by default. Rapira of the `rapira` flavor serves HTTP on `RAPIRA_HTTP_PORT` (8080)
on every IPv4 address and its probes on loopback port 2114.

The `frankenphp` flavor runs as any user with no capability and with `no-new-privileges`
(`--cap-drop ALL --security-opt no-new-privileges`), because the image removes the file capability that upstream gives
the FrankenPHP binary to bind ports below 1024; with a read-only root filesystem it needs `--tmpfs /tmp` and
`--tmpfs /run/yii2:mode=1777` (the PHP sessions), as the other servers do. Root mode needs the capabilities that let
root hand FrankenPHP to `www-data`. The same holds for the `rapira` flavor, whose upstream binary has no file
capability.

[Back to documentation](../README.md#documentation)
