# The `fpm` flavor

`ghcr.io/yii2-extensions/fpm` runs PHP-FPM alone, for the application in `/app` with its public directory `public/`. It
answers FastCGI on port 9000 and nothing over HTTP: a web server in another container serves the files and passes the
entry script to it.

## PHP-FPM behind nginx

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
export APP_UID="$(id -u)" APP_GID="$(id -g)"
docker compose up -d --wait
curl --fail http://127.0.0.1:8080/
```

nginx and PHP-FPM must see the application at the same path, here the default `APP_BASE_DIR`, `/app`, because nginx
names the script file to run: when you move it with `APP_BASE_DIR` or `APP_PUBLIC_DIR`, change the mounts and `root`
with it. Keep port 9000 on the Compose network and never publish it: FastCGI runs any PHP file its client names. The
server block passes the entry script only, so PHP-FPM's ping and status pages stay out of reach over HTTP. Composer
installs the dependencies at startup in `dev` as in the `apache` flavor, and `/app/runtime` and `/app/public/assets`
belong to the `user:` you set.

The server block is written for `nginx/nginx-unprivileged`, which runs without root on port 8080. The official `nginx`
image works with the same server block and the same port mapping (`8080` inside the container); to serve on port 80
inside the container, change both the `listen` directive and the container side of the mapping (`127.0.0.1:8080:80`).

```bash
docker compose exec app php -v
docker compose exec app healthcheck
docker compose logs app
```

`healthcheck` asks PHP-FPM for its ping page, as the Docker health check does. PHP-FPM writes its request log, without
the health check's requests, to standard error, as the official image does; the web server keeps its own access log.

## PHP-FPM behind Angie

[Angie](https://en.angie.software/) is a fork of nginx that reads the same configuration, so the server block of
[PHP-FPM behind nginx](#php-fpm-behind-nginx) works unchanged. Save it as `docker/angie/default.conf` and replace the
`web` service of that Compose file with this one:

```yaml
web:
  image: docker.angie.software/angie:minimal
  depends_on:
    app:
      condition: service_healthy
  ports:
    - "127.0.0.1:8080:8080"
  stop_signal: SIGQUIT
  volumes:
    - ./public:/app/public:ro
    - ./docker/angie/default.conf:/etc/angie/http.d/default.conf:ro
```

What differs from nginx:

- The image comes from the registry of Angie, `docker.angie.software`. The tag `minimal` holds the server alone;
  `alpine-latest` adds the loadable modules, such as Brotli, and the Console Light web interface.
- Angie loads the server blocks of `/etc/angie/http.d/`, not `/etc/nginx/conf.d/`.
- The image declares no stop signal, and on the `SIGTERM` of `docker stop` Angie closes a request in flight without an
  answer. `stop_signal: SIGQUIT` makes it finish the request first, as the nginx images do by themselves, for as long as
  the grace period of the runtime lasts: Docker ends the container ten seconds after the signal, so a request that takes
  longer needs a longer Compose `stop_grace_period` (see [Stopping](stopping.md#fpm)).
- There is no unprivileged image: the main process of Angie runs as `root` and its workers as `angie`.
- `include fastcgi_params` reads the file of Angie, which sends `SERVER_SOFTWARE` as `Angie/<version>`.

## PHP-FPM health check

The `fpm` flavor has no HTTP endpoint of its own. Its `healthcheck` command, which the Docker `HEALTHCHECK` runs with
the [timing of every flavor](stopping.md#health-checks), asks PHP-FPM for its ping page over FastCGI on
`127.0.0.1:9000`, as the web server in front of it talks to it, and fails unless a worker answers `pong` within three
seconds: PHP-FPM accepts connections and a worker is free to serve a request. It is a small PHP script run without
`php.ini`, so it needs no extra package and neither the variant's settings nor the application affect it.

| Variable            | Default     | Description                                                                                                            |
| ------------------- | ----------- | ---------------------------------------------------------------------------------------------------------------------- |
| `PHP_FPM_PING_PATH` | `/fpm-ping` | Ping page the health check asks for: an absolute path of the characters PHP-FPM accepts, at most 1024 characters long. |

The entrypoint stops with a remedy when `PHP_FPM_PING_PATH` is empty or not such a path, because the health check
depends on it (the length bound keeps the health check's FastCGI request, which names the path three times, well within
one record). Its default is an image variable, which the health check reads too, so a variable removed from the
container environment (`-e PHP_FPM_PING_PATH` while it is unset on the host) is empty and stops the start. The `cli`
flavor has no `HEALTHCHECK`: a command has nothing to probe.

## PHP-FPM pool

| Variable                  | Default                                |
| ------------------------- | -------------------------------------- |
| `PHP_FPM_ACCESS_LOG`      | `/dev/null`, `/proc/self/fd/2` (`fpm`) |
| `PHP_FPM_CATCH_OUTPUT`    | `yes`                                  |
| `PHP_FPM_IDLE_TIMEOUT`    | `10s`                                  |
| `PHP_FPM_LOG_LEVEL`       | `warning`                              |
| `PHP_FPM_MAX_CHILDREN`    | `50`                                   |
| `PHP_FPM_MAX_REQUESTS`    | `500`                                  |
| `PHP_FPM_MAX_SPARE`       | `35`                                   |
| `PHP_FPM_MIN_SPARE`       | `5`                                    |
| `PHP_FPM_PM`              | `dynamic`                              |
| `PHP_FPM_REQUEST_TIMEOUT` | `30`                                   |
| `PHP_FPM_RLIMIT_FILES`    | `131072`                               |
| `PHP_FPM_SLOWLOG_TIMEOUT` | `5s`                                   |
| `PHP_FPM_START_SERVERS`   | `5`                                    |

Each variable maps to the [pool directive](https://www.php.net/manual/en/install.fpm.configuration.php) of the same role
(`pm`, `pm.max_children`, `request_terminate_timeout`, `rlimit_files` and so on). The `apache` and `fpm` flavors share
the pool and its defaults; the `fpm` flavor listens on TCP port 9000 instead of the socket of the `apache` flavor and
adds `PHP_FPM_PROCESS_CONTROL_TIMEOUT` (see [Stopping](stopping.md#stopping)). A variable removed from the container
environment (`-e PHP_FPM_PM` or Compose `environment: [PHP_FPM_PM]` while it is unset on the host) gives its directive
the default of this table, and so do the variables of [PHP](php.md#php-settings); an empty value stays empty, and a
value PHP-FPM does not accept stops PHP-FPM at startup with the name of the directive. The pool keeps the container
environment (`clear_env = no`), so PHP code reads every variable passed to the container, `YII_ENV` and `YII_DEBUG`
included.

`PHP_FPM_ACCESS_LOG` is the file of PHP-FPM's request log, one line per request:

- `/dev/null`, the default of `apache`: no request log from PHP-FPM; Apache logs every request (see
  [Apache and HTTPS](apache.md#apache-and-https)).
- `/proc/self/fd/2`, the default of `fpm`: the container log, as in the official image. In `fpm` it leaves out the
  health check's requests for `PHP_FPM_PING_PATH`; in `apache` each request is then logged twice, by Apache and by
  PHP-FPM.
- Another path: a file PHP-FPM appends to, which the user PHP-FPM runs as (`root` in root mode) must be able to create.

PHP-FPM points its own standard output to `/dev/null`, so `/proc/self/fd/1` also discards the request log.

## PHP-FPM status

| Variable              | Default       | Description                                                                                                                                                          |
| --------------------- | ------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `ENABLE_FPM_STATUS`   | `false`       | `apache`: `true` serves the PHP-FPM status and ping pages to loopback only. `fpm`: `true` configures the status page, which PHP-FPM answers to every FastCGI client. |
| `PHP_FPM_STATUS_PATH` | `/fpm-status` | Status page path. Append `?full` for the per-process status.                                                                                                         |
| `PHP_FPM_PING_PATH`   | `/fpm-ping`   | Ping path; answers `pong`.                                                                                                                                           |

The two paths are image variables (`docker inspect` lists them), because the health check and the Apache routes read
them too; an empty value, or a variable removed from the container environment, disables the page in `apache` (PHP-FPM
and Apache) and, for the ping page, stops the start of `fpm`. To disable the Apache status and ping routes, set
`ENABLE_FPM_STATUS=false`.

In the `apache` flavor, query them from inside the container, where Apache answers HTTP on loopback:

```bash
docker exec app curl -s 'http://127.0.0.1/fpm-status?full'
```

In the `fpm` flavor there is no loopback restriction: PHP-FPM answers both pages to every FastCGI client that reaches
port 9000, the web server in front of it and any other container on its network. The image publishes no port, and the
web server decides whether HTTP clients reach the pages; the [nginx configuration](#php-fpm-behind-nginx) above passes
the entry script only and routes neither. The status page exists only with `ENABLE_FPM_STATUS=true` (otherwise the
entrypoint empties `PHP_FPM_STATUS_PATH`); the ping page always exists, whatever `ENABLE_FPM_STATUS` says, because the
[health check](#php-fpm-health-check) asks for it.

The `fpm` image answers FastCGI only, so the `curl` command of the `apache` flavor does not reach it. Its own health
check asks for the ping page and exits with 0 when a worker answers `pong`: `docker compose exec app healthcheck`. To
read the status page, route both pages in the web server to trusted clients only, for example to loopback in the nginx
container above, by adding this block to its `server`:

```nginx
# PHP-FPM's status and ping pages, for requests from inside this container only
location ~ ^/(fpm-status|fpm-ping)$ {
    allow 127.0.0.1;
    deny all;
    include fastcgi_params;
    fastcgi_param SCRIPT_FILENAME $fastcgi_script_name;
    fastcgi_pass app:9000;
}
```

and query them from that container:

```bash
docker compose exec web curl -s 'http://127.0.0.1:8080/fpm-status?full'
```

Change the two paths of the `location` when you change `PHP_FPM_STATUS_PATH` or `PHP_FPM_PING_PATH`.

## Stopping

`docker stop` sends `SIGQUIT`, on which PHP-FPM lets a request in flight finish for up to
`PHP_FPM_PROCESS_CONTROL_TIMEOUT` seconds (default `5`); see [Stopping](stopping.md#fpm).

[Back to documentation](../README.md#documentation)
