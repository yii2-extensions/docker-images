#!/usr/local/bin/php -n
<?php

declare(strict_types=1);

/*
 * Container health check of the frankenphp flavor (Docker HEALTHCHECK).
 *
 * Asks FrankenPHP for HEALTHCHECK_PATH (default /.healthz) on 127.0.0.1, port FRANKENPHP_HTTP_PORT (default 8080), and
 * succeeds when it answers with a 2xx status within three seconds. The Caddyfile answers that path itself, without PHP
 * (the image's does, an application's should), so the check fails while FrankenPHP is down or not listening yet. Caddy
 * starts its HTTP server and FrankenPHP's workers in no fixed order: the check may pass while the workers still boot,
 * and a request that arrives then waits for one; workers that cannot boot end FrankenPHP and the container. The
 * entrypoint checked both variables at startup; they are checked again here, because the request is built from them.
 * It runs without php.ini (-n) and speaks HTTP over a plain socket, so neither the variant's settings (allow_url_fopen)
 * nor the application affect it.
 */

const DEFAULT_PORT = '8080';
const DEFAULT_PATH = '/.healthz';
// The pattern of the entrypoint (30-frankenphp.sh): a path without a query, nothing that ends the request line
const PATH_PATTERN = '#^/[A-Za-z0-9/_.~-]*$#';
// A . or .. segment, which Caddy removes from the request path but not from the path matcher (as the entrypoint)
const DOT_SEGMENT_PATTERN = '#/\.\.?(/|$)#';
const TIMEOUT_SECONDS = 3;
// The answer of the image's Caddyfile is two bytes; more than this is an application page, read only for the excerpt
const MAX_ANSWER_BYTES = 65536;

function fail(string $message): never
{
    fwrite(STDERR, "healthcheck: {$message}\n");
    exit(1);
}

$port = getenv('FRANKENPHP_HTTP_PORT');

if ($port === false || $port === '') {
    $port = DEFAULT_PORT;
}

if (preg_match('/^[0-9]{1,5}$/', $port) !== 1 || (int) $port < 1 || (int) $port > 65535) {
    fail("FRANKENPHP_HTTP_PORT is not a port from 1 to 65535: {$port}");
}

$path = getenv('HEALTHCHECK_PATH');

if ($path === false || $path === '') {
    $path = DEFAULT_PATH;
}

if (preg_match(PATH_PATTERN, $path) !== 1 || preg_match(DOT_SEGMENT_PATTERN, $path) === 1) {
    fail("HEALTHCHECK_PATH is not an absolute URL path without a query and without a . or .. segment: {$path}");
}

$target = '127.0.0.1:' . (int) $port;

$deadline = microtime(true) + TIMEOUT_SECONDS;
$socket = @stream_socket_client("tcp://{$target}", $code, $error, TIMEOUT_SECONDS);

if ($socket === false) {
    fail(
        "FrankenPHP does not accept connections on {$target} ({$error}): it is not running or still starting (the"
        . ' log says why, a worker that fails at boot among others), or the Caddyfile does not serve'
        . ' http://:{$FRANKENPHP_HTTP_PORT}',
    );
}

$request = "GET {$path} HTTP/1.0\r\nHost: localhost\r\nConnection: close\r\n\r\n";

if (fwrite($socket, $request) !== strlen($request)) {
    fail("cannot send the request to FrankenPHP on {$target}");
}

$answer = '';

while (!feof($socket) && strlen($answer) < MAX_ANSWER_BYTES) {
    $left = $deadline - microtime(true);

    if ($left <= 0) {
        fail("FrankenPHP did not answer {$path} within " . TIMEOUT_SECONDS . ' seconds');
    }

    stream_set_timeout($socket, (int) $left, (int) (fmod($left, 1.0) * 1000000));
    $chunk = fread($socket, MAX_ANSWER_BYTES - strlen($answer));

    if ($chunk === false || ($chunk === '' && stream_get_meta_data($socket)['timed_out'])) {
        break;
    }

    $answer .= $chunk;
}

fclose($socket);

if (preg_match('#^HTTP/[0-9.]+ ([0-9]{3})#', $answer, $status) !== 1) {
    $excerpt = substr(str_replace(["\r", "\n"], ' ', $answer), 0, 200);

    fail("unexpected answer from FrankenPHP on {$target} for {$path}: {$excerpt}");
}

if ($status[1][0] !== '2') {
    $separator = strpos($answer, "\r\n\r\n");
    $body = $separator === false ? '' : trim(substr($answer, $separator + 4));

    $excerpt = substr(str_replace(["\r", "\n"], ' ', $body), 0, 200);

    fail(
        "FrankenPHP answered {$status[1]} for {$path}, which the Caddyfile should answer itself to the loopback"
        . " address (the image's does, see docs/configuration.md): {$excerpt}",
    );
}
