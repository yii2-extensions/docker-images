#!/usr/local/bin/php -n
<?php

declare(strict_types=1);

/*
 * Container health check of the rapira flavor (Docker HEALTHCHECK).
 *
 * Asks Rapira's readiness probe, GET /readyz, and succeeds when it answers 200 within three seconds: Rapira runs and at
 * least one worker serves or waits for a request. Rapira answers 503 while none does: the workers still boot, or fail
 * to boot. The probe runs no PHP, so an application that answers with errors is still healthy.
 * It runs without php.ini (-n) and speaks HTTP over a plain socket, so neither the variant's settings
 * (allow_url_fopen) nor the application affect it. The address is RAPIRA_STATUS_ADDRESS (default 127.0.0.1:2114), on
 * which an application's own rapira.toml must serve [observability.probes] (the file the entrypoint writes does).
 */

const DEFAULT_ADDRESS = '127.0.0.1:2114';
const PROBE_PATH = '/readyz';
const TIMEOUT_SECONDS = 3;
// The answer is a word; more than this is not Rapira's probe
const MAX_ANSWER_BYTES = 65536;

function fail(string $message): never
{
    fwrite(STDERR, "healthcheck: {$message}\n");
    exit(1);
}

$address = getenv('RAPIRA_STATUS_ADDRESS');

if ($address === false || $address === '') {
    $address = DEFAULT_ADDRESS;
}

// The pattern of the entrypoint (30-rapira.sh): a loopback IP address and a port
if (preg_match('/^(127(\.[0-9]{1,3}){3}|\[::1\]):[0-9]{1,5}$/D', $address) !== 1) {
    fail('RAPIRA_STATUS_ADDRESS is not a loopback address such as ' . DEFAULT_ADDRESS . ": {$address}");
}

$deadline = microtime(true) + TIMEOUT_SECONDS;
$socket = @stream_socket_client("tcp://{$address}", $code, $error, TIMEOUT_SECONDS);

if ($socket === false) {
    fail(
        "Rapira's probes do not accept connections on {$address} ({$error}): Rapira is not running or still starting,"
        . ' or its configuration file does not serve [observability.probes] on RAPIRA_STATUS_ADDRESS',
    );
}

$request = 'GET ' . PROBE_PATH . " HTTP/1.1\r\nHost: {$address}\r\nConnection: close\r\n\r\n";

if (fwrite($socket, $request) !== strlen($request)) {
    fail("cannot send the request to Rapira's probes on {$address}");
}

$answer = '';

while (!feof($socket) && strlen($answer) < MAX_ANSWER_BYTES) {
    $left = $deadline - microtime(true);

    if ($left <= 0) {
        fail("Rapira's probes did not answer within " . TIMEOUT_SECONDS . ' seconds');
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

    fail("unexpected answer from Rapira's probes on {$address}: {$excerpt}");
}

if ($status[1] !== '200') {
    fail(
        "Rapira answered {$status[1]} for " . PROBE_PATH . ': no worker is ready, or the configuration file has no'
        . ' [observability.probes]',
    );
}
