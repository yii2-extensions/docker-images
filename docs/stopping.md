# Health checks and stopping

How Docker learns that a container is ready, and what happens to the requests in flight when it stops.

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
- `rapira`: the `healthcheck` command asks Rapira's readiness probe, `/readyz` on `RAPIRA_STATUS_ADDRESS`, which answers
  200, without PHP, while at least one worker serves or waits for a request, and says why when it fails: no answer
  (Rapira not running, or a configuration file that does not serve the probes on that address) or the status of the
  answer (503 while no worker is ready). Workers that cannot boot end the container.

The `HEALTHCHECK` probes every 30 seconds with a 5-second timeout and reports unhealthy after 3 failures in a row.
During the first 40 seconds (the start period) failures do not count and it probes every second (the start interval), so
Docker reports the container healthy about a second after it answers. The start interval needs Docker Engine 25 or
newer; older engines ignore it and probe first after 30 seconds. A Compose `healthcheck:` entry overrides these values
one by one and keeps the probe when it sets no `test`.

## Stopping

`docker stop` stops every flavor within Docker's and Compose's default 10-second grace period, in every user mode; the
`apache`, `fpm`, `road-runner`, `frankenphp` and `rapira` flavors let the requests in flight finish and exit with
status 0.

`docker stop`, `docker compose stop` and `docker compose down` send the image's `STOPSIGNAL` to the container's main
process, which differs by flavor.

### `apache`

The stop signal is `SIGTERM`, to `supervisord`, the container's main process. `supervisord` stops the programs one after
the other:

1. Apache with `SIGWINCH`, a graceful stop: it stops accepting connections and lets the requests in flight finish for up
   to `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` seconds (default `4`). `supervisord` kills Apache when that time is up, within
   about a second, if a request is still running.
2. PHP-FPM with `SIGQUIT`, a graceful stop: it has served those requests until then; with Apache gone, a worker still
   running a request that Apache gave up on gets one more second.

The container then exits with status 0, in every user mode. Without requests in flight a stop takes one to three
seconds, as in earlier releases. In the worst case, a request that does not end, it takes about six seconds, inside the
10-second grace period of `docker stop` and Compose. Earlier releases stopped Apache with `SIGTERM`, which ended the
requests in flight without an answer.

To give requests more time, raise `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT` together with the grace period of the runtime,
keeping the grace period at least five seconds longer: for example `APACHE_GRACEFUL_SHUTDOWN_TIMEOUT=25` with
`docker stop --time 30`, Compose `stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`. `0` lets
Apache wait until the runtime kills the container. Programs added to `/etc/supervisor/conf.d` with a higher `priority`
stop before Apache, one after the other, and each `stopwaitsecs` adds to the time a stop may take.

Stopping PHP-FPM alone while Apache serves, with `supervisorctl stop php-fpm` or `restart php-fpm`, keeps the grace of
earlier releases: a running request gets up to 10 seconds (`process_control_timeout`) before PHP-FPM terminates it. The
one-second limit applies only once Apache has exited.

A command given to `docker run` runs as the main process instead of `supervisord` and receives `SIGTERM` itself.

### `fpm`

The stop signal is `SIGQUIT`, to PHP-FPM, the container's main process: a graceful stop. Idle workers exit at once; a
worker running a request finishes it, for up to `PHP_FPM_PROCESS_CONTROL_TIMEOUT` seconds (default `5`), after which
PHP-FPM terminates it. The container then exits with status 0, in every user mode. Without requests in flight a stop
takes well under a second; in the worst case, a request that does not end, five to six seconds, inside the 10-second
grace period of `docker stop` and Compose.

| Variable                          | Default | Description                                                                     |
| --------------------------------- | ------- | ------------------------------------------------------------------------------- |
| `PHP_FPM_PROCESS_CONTROL_TIMEOUT` | `5`     | Seconds a request in flight gets on a stop (PHP-FPM `process_control_timeout`). |

To give requests more time, raise it together with the grace period of the runtime, keeping the grace period at least
three seconds longer, for example `PHP_FPM_PROCESS_CONTROL_TIMEOUT=25` with Compose `stop_grace_period: 30s`. The
entrypoint stops with a remedy when the value is not a number of seconds; removed from the container environment, it
takes the default of the pool file.

The web server in front of PHP-FPM stops on its own. `docker compose down` stops it first when it `depends_on` the
PHP-FPM service, so nginx, which also stops gracefully on `SIGQUIT`, lets its requests finish while PHP-FPM still serves
them. Angie does the same once its service sets `stop_signal: SIGQUIT`, which its image does not declare (see
[PHP-FPM behind Angie](fpm.md#php-fpm-behind-angie)). A command given to `docker run` runs as the main process instead
of PHP-FPM and receives `SIGQUIT` itself.

### `cli`

The stop signal is `SIGTERM`. The command runs as a child of `tini`, the container's main process, which passes the
signal on to the command, reaps the processes the command leaves behind and exits with the command's status: `143` (128
plus the signal number) when the signal ended the command. A PHP command that installs no signal handler ends at once;
one that handles `SIGTERM`, such as yii2-queue's `queue/listen` with the `pcntl` extension that every variant loads,
finishes its current job and exits with its own status. Run as the main process without `tini`, a PHP command without a
handler would ignore `SIGTERM` until the runtime kills it at the end of its grace period. Give a worker whose jobs may
last longer than the grace period a longer one (`docker stop --time`, Compose `stop_grace_period`).

### `road-runner`

The stop signal is `SIGTERM`. RoadRunner runs under `tini`, the container's main process, which passes the signal on and
reaps the processes the workers leave behind (RoadRunner itself handles `SIGTERM` but does not reap orphaned processes);
between the two, the image's `yii2-roadrunner` script passes the signal on to RoadRunner and bounds the stop. RoadRunner
stops accepting connections, lets the requests in flight finish, stops its workers and exits with status 0, in every
user mode: without requests in flight a stop takes about one second, with a three-second request in flight about one
second more than the request.

RoadRunner does not end a running request when its grace period, `ROADRUNNER_GRACE_PERIOD` seconds (default `5`), is up:
the request still gets its whole answer, RoadRunner logs `context deadline exceeded` and exits with status 1 right after
the request. The grace period bounds the stop of RoadRunner's other plugins. The image bounds the stop instead: when
RoadRunner still runs `ROADRUNNER_STOP_TIMEOUT` seconds after the stop signal, by default the grace period plus `2`, so
`7`, `yii2-roadrunner` logs a warning (`RoadRunner was still running 7 seconds after the stop signal`, naming the
variable) and sends `SIGTERM` again, on which RoadRunner exits at once (`exit forced`). The requests still running are
cut: their clients get no answer, the connection closes. Their workers end with the container, which exits with status
143 within a second of the bound, about seven seconds after the stop signal by default, inside the 10-second grace
period of `docker stop` and Compose, in every user mode.

| Status | Stop                                                                                                       |
| ------ | ---------------------------------------------------------------------------------------------------------- |
| `0`    | Every request ended, and RoadRunner stopped, within `ROADRUNNER_GRACE_PERIOD`.                             |
| `1`    | The stop outlasted `ROADRUNNER_GRACE_PERIOD`; every request ended before the bound, with its whole answer. |
| `143`  | A request still ran at `ROADRUNNER_STOP_TIMEOUT` and was cut.                                              |
| `137`  | The runtime killed the container: its grace period ended first, or `ROADRUNNER_STOP_TIMEOUT` is `0`.       |

RoadRunner also exits with status 1 when it cannot start, for example when a worker fails at startup.

To give requests more time, raise `ROADRUNNER_GRACE_PERIOD`, which moves the default of `ROADRUNNER_STOP_TIMEOUT` with
it, or `ROADRUNNER_STOP_TIMEOUT` alone, together with the grace period of the runtime, keeping the latter at least two
seconds longer than `ROADRUNNER_STOP_TIMEOUT`: for example `ROADRUNNER_GRACE_PERIOD=25` (the bound is then 27 seconds)
with `docker stop --time 30`, Compose `stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`.
`ROADRUNNER_STOP_TIMEOUT=0` sets no bound: RoadRunner waits for the requests however long they take, until the runtime
kills the container, as earlier releases did. The entrypoint stops with a remedy when `ROADRUNNER_STOP_TIMEOUT` is not a
number of seconds or is shorter than `ROADRUNNER_GRACE_PERIOD`, takes the default when it is empty or removed from the
container environment, and logs the bound at every start.

A command given to `docker run` runs under `tini` instead of RoadRunner, without `yii2-roadrunner`, and receives
`SIGTERM` itself.

### `frankenphp`

The stop signal is `SIGTERM`. FrankenPHP runs under `tini`, the container's main process, which passes the signal on and
reaps the processes that PHP code leaves behind; between the two, the image's `yii2-frankenphp` script passes the signal
on to FrankenPHP and bounds the stop. Caddy stops accepting connections, lets the requests in flight finish, in the
classic and the worker mode, stops the PHP threads and exits with status 0, in every user mode: without requests in
flight a stop takes well under a second, with a three-second request in flight about as long as the request.

Neither FrankenPHP nor Caddy ends a running request on a stop: Caddy's own `grace_period` would close the client's
connection, but PHP would still run the request to its end, so the image sets none. The image bounds the stop instead:
when FrankenPHP still runs `FRANKENPHP_STOP_TIMEOUT` seconds after the stop signal (default `7`), `yii2-frankenphp` logs
a warning (`FrankenPHP was still running 7 seconds after the stop signal`, naming the variable) and ends FrankenPHP with
`SIGKILL`: once its graceful stop has begun, Caddy acts on no other signal until it ends, `SIGQUIT` included. The
requests still running are cut: their clients get no answer, the connection closes. The container exits with status 143
within a second of the bound, inside the 10-second grace period of `docker stop` and Compose, in every user mode.

| Status | Stop                                                                                                 |
| ------ | ---------------------------------------------------------------------------------------------------- |
| `0`    | Every request ended before `FRANKENPHP_STOP_TIMEOUT`, with its whole answer.                         |
| `143`  | A request still ran at `FRANKENPHP_STOP_TIMEOUT` and was cut.                                        |
| `137`  | The runtime killed the container: its grace period ended first, or `FRANKENPHP_STOP_TIMEOUT` is `0`. |

FrankenPHP exits with status 1 when it cannot start, for example when the Caddyfile is invalid or the workers cannot
boot. `SIGQUIT` as the first signal, or a second `SIGINT` after a first one, ends Caddy at once with status 2; after a
`SIGTERM` they wait for the graceful stop, like a second `SIGTERM`.

To give requests more time, raise `FRANKENPHP_STOP_TIMEOUT` together with the grace period of the runtime, keeping the
latter at least two seconds longer: for example `FRANKENPHP_STOP_TIMEOUT=25` with `docker stop --time 30`, Compose
`stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`. `FRANKENPHP_STOP_TIMEOUT=0` sets no bound:
FrankenPHP waits for the requests however long they take, until the runtime kills the container. The entrypoint stops
with a remedy when the value is not a number of seconds, takes the default when it is empty or removed from the
container environment, and logs the bound at every start. `max_execution_time` (`PHP_MAX_EXECUTION_TIME`, default `30`)
still ends a request that runs longer, stop or not.

A command given to `docker run` runs under `tini` instead of FrankenPHP, without `yii2-frankenphp`, and receives
`SIGTERM` itself.

### `rapira`

The stop signal is `SIGTERM`. Rapira runs under `tini`, the container's main process, which passes the signal on and
reaps the processes that PHP code leaves behind; between the two, the image's `yii2-rapira` script passes the signal on
to Rapira and bounds the stop. Rapira stops accepting connections, lets the requests in flight finish, in every mode,
and exits with status 0, in every user mode: without requests in flight a stop takes well under a second, with a
three-second request in flight about as long as the request.

When Rapira still runs `RAPIRA_STOP_TIMEOUT` seconds after the stop signal (default `7`), `yii2-rapira` logs a warning
(`Rapira was still running 7 seconds after the stop signal`, naming the variable) and sends `SIGTERM` again, on which
Rapira exits at once. The requests still running are cut: their clients get no answer, the connection closes. The
container exits with status 143 within a second of the bound, inside the 10-second grace period of `docker stop` and
Compose, in every user mode. A second stop signal from outside, such as a second `docker kill --signal TERM`, cuts the
requests at once in the same way.

| Status | Stop                                                                                             |
| ------ | ------------------------------------------------------------------------------------------------ |
| `0`    | Every request ended before `RAPIRA_STOP_TIMEOUT`, with its whole answer.                         |
| `143`  | A request still ran at `RAPIRA_STOP_TIMEOUT`, or at a second stop signal, and was cut.           |
| `137`  | The runtime killed the container: its grace period ended first, or `RAPIRA_STOP_TIMEOUT` is `0`. |

Rapira has a deadline of its own, `server.stop_timeout_secs`: it cuts the requests five seconds before it and exits with
status 0. The file the entrypoint writes sets it 10 seconds later than `RAPIRA_STOP_TIMEOUT`, so it never comes first;
an application's own `rapira.toml` must do the same, or a cut request ends with status 0 (see
[An application's own file](rapira.md#an-applications-own-file)). Rapira exits with status 1 when its configuration file
is invalid and with status 70 when the workers cannot boot.

To give requests more time, raise `RAPIRA_STOP_TIMEOUT` together with the grace period of the runtime, keeping the
latter at least two seconds longer: for example `RAPIRA_STOP_TIMEOUT=25` with `docker stop --time 30`, Compose
`stop_grace_period: 30s` or Kubernetes `terminationGracePeriodSeconds: 30`. `RAPIRA_STOP_TIMEOUT=0` sets no bound:
Rapira waits for the requests until the runtime kills the container, or until its own deadline, which the entrypoint
then sets to its maximum, 24 hours. The entrypoint stops with a remedy when the value is not a number of seconds up to
86390, takes the default when it is empty or removed from the container environment, and logs the bound at every start.
`max_execution_time` (`PHP_MAX_EXECUTION_TIME`, default `30`) still ends a request that runs longer, stop or not.

A command given to `docker run` runs under `tini` instead of Rapira, without `yii2-rapira`, and receives `SIGTERM`
itself.

[Back to documentation](../README.md#documentation)
