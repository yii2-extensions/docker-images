#!/usr/local/bin/php -n
<?php

declare(strict_types=1);

/*
 * Container health check of the road-runner flavor (Docker HEALTHCHECK).
 *
 * Asks RoadRunner's status plugin for HEALTHCHECK_PATH (default /health?plugin=http) and succeeds when it answers 200
 * within three seconds: with the default, RoadRunner runs and at least one HTTP worker is ready to serve a request; the
 * plugin answers 503 when none is. (/ready?plugin=http answers 503 whenever every worker is busy, which would mark a
 * loaded server unhealthy, so it is not the default.) The entrypoint checked HEALTHCHECK_PATH at startup; it is checked
 * again here, because the request is built from it.
 * It runs without php.ini (-n) and speaks HTTP over a plain socket, so neither the variant's settings
 * (allow_url_fopen) nor the application affect it. The address is ROADRUNNER_STATUS_ADDRESS (default
 * 127.0.0.1:2114), which the RoadRunner configuration file must read for status.address (the image's file does); a
 * wildcard host is asked on loopback.
 */

const DEFAULT_ADDRESS = '127.0.0.1:2114';
const DEFAULT_PATH = '/health?plugin=http';
// The pattern of the entrypoint (30-road-runner.sh): a path and an optional query, nothing that ends the request line
const PATH_PATTERN = '#^/[A-Za-z0-9/_.~-]*(\\?[A-Za-z0-9/_.~=&,%-]*)?$#';
const TIMEOUT_SECONDS = 3;
// The answer is a short JSON document; more than this is not RoadRunner's status plugin
const MAX_ANSWER_BYTES = 65536;

function fail(string $message): never
{
    fwrite(STDERR, "healthcheck: {$message}\n");
    exit(1);
}

$address = getenv('ROADRUNNER_STATUS_ADDRESS');

if ($address === false || $address === '') {
    $address = DEFAULT_ADDRESS;
}

if (preg_match('/^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]*):([0-9]{1,5})$/', $address, $matches) !== 1) {
    fail("ROADRUNNER_STATUS_ADDRESS is not an address such as " . DEFAULT_ADDRESS . ": {$address}");
}

$path = getenv('HEALTHCHECK_PATH');

if ($path === false || $path === '') {
    $path = DEFAULT_PATH;
}

if (preg_match(PATH_PATTERN, $path) !== 1) {
    fail("HEALTHCHECK_PATH is not an absolute URL path with an optional query: {$path}");
}

$host = match ($matches[1]) {
    '', '0.0.0.0' => '127.0.0.1',
    '[::]' => '[::1]',
    default => $matches[1],
};
$target = "{$host}:{$matches[2]}";

$deadline = microtime(true) + TIMEOUT_SECONDS;
$socket = @stream_socket_client("tcp://{$target}", $code, $error, TIMEOUT_SECONDS);

if ($socket === false) {
    fail(
        "RoadRunner's status plugin does not accept connections on {$target} ({$error}): RoadRunner is not running"
        . ' or still starting, or its configuration file does not set status.address to ${ROADRUNNER_STATUS_ADDRESS}',
    );
}

$request = "GET {$path} HTTP/1.0\r\nHost: {$target}\r\nConnection: close\r\n\r\n";

if (fwrite($socket, $request) !== strlen($request)) {
    fail("cannot send the request to RoadRunner's status plugin on {$target}");
}

$answer = '';

while (!feof($socket) && strlen($answer) < MAX_ANSWER_BYTES) {
    $left = $deadline - microtime(true);

    if ($left <= 0) {
        fail("RoadRunner's status plugin did not answer within " . TIMEOUT_SECONDS . ' seconds');
    }

    stream_set_timeout($socket, (int) $left, (int) (fmod($left, 1.0) * 1000000));
    $chunk = fread($socket, MAX_ANSWER_BYTES - strlen($answer));

    if ($chunk === false) {
        break;
    }

    $answer .= $chunk;
}

fclose($socket);

if (preg_match('#^HTTP/1\.[01] ([0-9]{3})#', $answer, $status) !== 1) {
    $excerpt = substr(str_replace(["\r", "\n"], ' ', $answer), 0, 200);

    fail("unexpected answer from RoadRunner's status plugin on {$target}: {$excerpt}");
}

if ($status[1] !== '200') {
    $separator = strpos($answer, "\r\n\r\n");
    $body = $separator === false ? '' : trim(substr($answer, $separator + 4));

    $excerpt = substr(str_replace(["\r", "\n"], ' ', $body), 0, 200);

    fail("RoadRunner's status plugin answered {$status[1]} for {$path}: {$excerpt}");
}
