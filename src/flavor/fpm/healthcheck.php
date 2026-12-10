#!/usr/local/bin/php -n
<?php

declare(strict_types=1);

/*
 * Container health check of the fpm flavor (Docker HEALTHCHECK).
 *
 * Asks PHP-FPM itself for its ping page over FastCGI on port 9000, as the web server in front of it talks to it, and
 * succeeds when a worker answers "pong" within three seconds: the master accepts connections and a worker is free to
 * serve a request. It runs without php.ini (-n) and needs nothing but PHP, so neither the variant's settings nor the
 * application affect it. The page is PHP_FPM_PING_PATH (default /fpm-ping), which the entrypoint checked at startup.
 */

const ADDRESS = 'tcp://127.0.0.1:9000';
const TIMEOUT_SECONDS = 3;

// FastCGI record types (FastCGI specification, section 8)
const FCGI_BEGIN_REQUEST = 1;
const FCGI_END_REQUEST = 3;
const FCGI_PARAMS = 4;
const FCGI_STDIN = 5;
const FCGI_STDOUT = 6;
const FCGI_RESPONDER = 1;
// Largest content of one record: its length field has 16 bits
const FCGI_MAX_CONTENT = 0xFFFF;

function fail(string $message): never
{
    fwrite(STDERR, "healthcheck: {$message}\n");
    exit(1);
}

// One record of request 1, without padding; the content must fit its 16-bit length field.
function record(int $type, string $content): string
{
    if (strlen($content) > FCGI_MAX_CONTENT) {
        fail('a FastCGI record cannot hold ' . strlen($content) . ' bytes');
    }

    return pack('CCnnCx', 1, $type, 1, strlen($content), 0) . $content;
}

// The FCGI_PARAMS stream of the pairs, then its empty end record. A stream may span several records; PHP-FPM reads the
// pairs of each record on their own, so the records are split between pairs, never inside one.
function params_stream(array $pairs): string
{
    $stream = '';
    $content = '';

    foreach ($pairs as $pair) {
        if ($content !== '' && strlen($content) + strlen($pair) > FCGI_MAX_CONTENT) {
            $stream .= record(FCGI_PARAMS, $content);
            $content = '';
        }

        $content .= $pair;
    }

    if ($content !== '') {
        $stream .= record(FCGI_PARAMS, $content);
    }

    return $stream . record(FCGI_PARAMS, '');
}

// One name-value pair of a FastCGI_PARAMS record.
function pair(string $name, string $value): string
{
    $length = static fn (string $text): string => strlen($text) < 128
        ? chr(strlen($text))
        : pack('N', strlen($text) | 0x80000000);

    return $length($name) . $length($value) . $name . $value;
}

// Reads exactly $bytes bytes before the deadline, or fails.
function read_exactly($socket, int $bytes, float $deadline): string
{
    $data = '';

    while (strlen($data) < $bytes) {
        $left = $deadline - microtime(true);

        if ($left <= 0) {
            fail('PHP-FPM did not answer within ' . TIMEOUT_SECONDS . ' seconds');
        }

        stream_set_timeout($socket, (int) $left, (int) (fmod($left, 1.0) * 1000000));
        $chunk = fread($socket, $bytes - strlen($data));

        if ($chunk === false || $chunk === '') {
            if (feof($socket)) {
                fail('PHP-FPM closed the connection before its answer was complete');
            }

            continue;
        }

        $data .= $chunk;
    }

    return $data;
}

$path = getenv('PHP_FPM_PING_PATH');

if ($path === false || $path === '') {
    $path = '/fpm-ping';
}

$deadline = microtime(true) + TIMEOUT_SECONDS;
$socket = @stream_socket_client(ADDRESS, $code, $error, TIMEOUT_SECONDS);

if ($socket === false) {
    fail('PHP-FPM does not accept connections on ' . ADDRESS . ": {$error}");
}

$pairs = [];

foreach (
    [
        'GATEWAY_INTERFACE' => 'CGI/1.1',
        'QUERY_STRING' => '',
        'REQUEST_METHOD' => 'GET',
        'REQUEST_URI' => $path,
        'SCRIPT_FILENAME' => $path,
        'SCRIPT_NAME' => $path,
        'SERVER_PROTOCOL' => 'HTTP/1.1',
    ] as $name => $value
) {
    $pairs[] = pair($name, $value);
}

$request = record(FCGI_BEGIN_REQUEST, pack('nCx5', FCGI_RESPONDER, 0))
    . params_stream($pairs)
    . record(FCGI_STDIN, '');

if (fwrite($socket, $request) !== strlen($request)) {
    fail('cannot send the request to PHP-FPM');
}

$stdout = '';

do {
    $header = unpack('Cversion/Ctype/nrequest/nlength/Cpadding', read_exactly($socket, 8, $deadline));
    $content = $header['length'] > 0 ? read_exactly($socket, $header['length'], $deadline) : '';

    if ($header['padding'] > 0) {
        read_exactly($socket, $header['padding'], $deadline);
    }

    if ($header['type'] === FCGI_STDOUT) {
        $stdout .= $content;
    }
} while ($header['type'] !== FCGI_END_REQUEST);

fclose($socket);

$separator = strpos($stdout, "\r\n\r\n");
$body = $separator === false ? '' : substr($stdout, $separator + 4);

if ($body !== 'pong') {
    fail("unexpected answer from PHP-FPM for {$path}: " . substr(str_replace(["\r", "\n"], ' ', $stdout), 0, 200));
}
