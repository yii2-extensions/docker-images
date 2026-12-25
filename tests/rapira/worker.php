<?php

declare(strict_types=1);

// Rapira worker of the image contract tests, copied over the fixture's public/index.php for the worker mode of the
// rapira flavor; the fixture's own front controller moves to public/fixture.php. The worker boots once and then answers
// request after request through Rapira\handle_request(), a function of the server itself, with the fixture's JSON
// report, adding the header X-Fixture-Worker with an id the worker chose at boot and the number of requests it has
// served, so a test can tell a worker that persists from one that booted again (the workers are threads of one process,
// which share its id). FIXTURE_WORKER_FAILS=1 makes the worker exit with 1 at boot, as a broken application does;
// FIXTURE_WORKER_BOOT_GATE names a file that holds the boot while it exists, for up to 30 seconds.

$gate = (string) getenv('FIXTURE_WORKER_BOOT_GATE');
$deadline = microtime(true) + 30;

while ($gate !== '' && file_exists($gate) && microtime(true) < $deadline) {
    usleep(100000);
    clearstatcache(true, $gate);
}

if (getenv('FIXTURE_WORKER_FAILS') === '1') {
    // STDERR is a constant of the command line only
    file_put_contents('php://stderr', "fixture worker fails at boot\n");
    exit(1);
}

$id = bin2hex(random_bytes(4));
$served = 0;

$handler = static function () use ($id, &$served): void {
    $served++;
    header("X-Fixture-Worker: {$id} {$served}");

    require __DIR__ . '/fixture.php';
};

while (\Rapira\handle_request($handler)) {
    gc_collect_cycles();
}
