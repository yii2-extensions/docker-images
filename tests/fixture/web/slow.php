<?php

declare(strict_types=1);

// A slow request: takes ?seconds= (3 by default, at most 10) and then answers with JSON, so the tests can stop the
// container while the request is in flight and check that it still receives its whole answer. It sleeps, or with
// ?busy=1 computes, which a signal cannot cut short (a signal ends sleep() early). With ?marker=NAME it first creates
// /tmp/NAME.started, so a test can wait until PHP runs the request before it stops anything.

$seconds = min(10, max(0, (int) ($_GET['seconds'] ?? 3)));
$marker = (string) ($_GET['marker'] ?? '');

if (preg_match('/^[a-z0-9-]{1,64}$/', $marker) === 1) {
    touch("/tmp/{$marker}.started");
}

if (isset($_GET['busy'])) {
    $end = microtime(true) + $seconds;
    while (microtime(true) < $end) {
        // computing, as a long request does
    }
} else {
    sleep($seconds);
}

header('Content-Type: application/json; charset=utf-8');

echo json_encode(['fixture' => 'ok', 'slept' => $seconds], JSON_THROW_ON_ERROR);
