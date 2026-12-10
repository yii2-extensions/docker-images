<?php

declare(strict_types=1);

// A slow request: sleeps for ?seconds= (3 by default, at most 10) and then answers with JSON, so the tests can stop the
// container while the request is in flight and check that it still receives its whole answer.

$seconds = min(10, max(0, (int) ($_GET['seconds'] ?? 3)));

sleep($seconds);

header('Content-Type: application/json; charset=utf-8');

echo json_encode(['fixture' => 'ok', 'slept' => $seconds], JSON_THROW_ON_ERROR);
