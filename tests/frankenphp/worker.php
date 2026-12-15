<?php

declare(strict_types=1);

// FrankenPHP worker of the image contract tests, copied over the fixture's public/index.php for the worker mode of the
// frankenphp flavor; the fixture's own front controller moves to public/fixture.php. The worker boots once and then
// answers request after request through frankenphp_handle_request() with the fixture's JSON report, adding the header
// X-Fixture-Worker with an id the worker chose at boot and the number of requests it has served, so a test can tell a
// worker that persists from one that booted again (the workers are threads of one process, which share its id).
// FIXTURE_WORKER_FAILS=1 or an existing /tmp/fixture-worker-fails makes the worker exit with 1 at boot, as a broken
// application does; FIXTURE_WORKER_BOOT_SECONDS delays the boot.

$boot = min(30, max(0, (int) getenv('FIXTURE_WORKER_BOOT_SECONDS')));

if ($boot > 0) {
    sleep($boot);
}

if (getenv('FIXTURE_WORKER_FAILS') === '1' || file_exists('/tmp/fixture-worker-fails')) {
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

while (frankenphp_handle_request($handler)) {
    gc_collect_cycles();
}
