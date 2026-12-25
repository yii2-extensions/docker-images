<?php

declare(strict_types=1);

// Rapira dispatcher of the image contract tests, copied over the fixture's public/index.php for the dispatcher mode of
// the rapira flavor. It boots once and takes one request after another from Rapira\get_dispatcher(), a function of the
// server itself. In this mode PHP fills no superglobal and echo is no answer, so it answers with a JSON report of its
// own: the request, and the files of an upload. /slow takes ?seconds=, ?busy= and ?marker= like slow.php. The header
// X-Fixture-Worker holds an id chosen at boot and the number of requests served since.

$id = bin2hex(random_bytes(4));
$served = 0;
$dispatcher = \Rapira\get_dispatcher();

try {
    while (true) {
        $exchange = $dispatcher->receive();
        $request = $exchange->getRequest();
        $served++;
        $report = ['fixture' => 'ok', 'method' => $request->method, 'uri' => $request->target];

        if (is_object($request->body)) {
            $report['files'] = array_map(
                static fn(object $file): array => ['name' => $file->clientFilename, 'size' => $file->size],
                $request->body->files,
            );
        }

        if (strtok($request->target, '?') === '/slow') {
            parse_str((string) parse_url($request->target, PHP_URL_QUERY), $_GET);
            ob_start();
            require __DIR__ . '/slow.php';
            $report = json_decode((string) ob_get_clean(), true);
        }

        $exchange->writeHead(200, [
            'content-type' => ['application/json; charset=utf-8'],
            'x-fixture-worker' => ["{$id} {$served}"],
        ]);
        $exchange->writeBody(json_encode($report, JSON_THROW_ON_ERROR));
        unset($exchange, $request);
    }
} catch (\Rapira\Exception\ClosedException) {
    // Rapira stops, or boots the application again
}
