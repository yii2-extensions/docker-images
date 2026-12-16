<?php

declare(strict_types=1);

// RoadRunner worker of the image contract tests, copied over the fixture's public/index.php for the road-runner flavor:
// RoadRunner's default command of the image runs that file. It answers every request with a JSON report like the
// fixture's front controller (the request as PHP saw it, the user and process that ran it, the environment and the
// effective settings). `/slow` takes ?seconds= (at most 30), sleeping or with ?busy=1 computing, after creating
// /tmp/NAME.started for ?marker=NAME; `?warn=NAME` raises the PHP warning "fixture warning NAME" first. Before the
// worker loop starts, FIXTURE_BOOT_WARNING=1 raises the warning "fixture boot warning", and FIXTURE_WORKER_FAILS=1 or
// an existing /tmp/fixture-worker-fails makes the worker exit with 1, as a broken application does.

use Nyholm\Psr7\Factory\Psr17Factory;
use Nyholm\Psr7\Response;
use Spiral\RoadRunner\Http\PSR7Worker;
use Spiral\RoadRunner\Worker;

require dirname(__DIR__) . '/vendor/autoload.php';

if (getenv('FIXTURE_BOOT_WARNING') === '1') {
    trigger_error('fixture boot warning', E_USER_WARNING);
}

if (getenv('FIXTURE_WORKER_FAILS') === '1' || file_exists('/tmp/fixture-worker-fails')) {
    fwrite(STDERR, "fixture worker fails at boot\n");
    exit(1);
}

$factory = new Psr17Factory();
$worker = new PSR7Worker(Worker::create(), $factory, $factory, $factory);

while (($request = $worker->waitRequest()) !== null) {
    $query = $request->getQueryParams();
    $path = $request->getUri()->getPath();
    $marker = (string) ($query['marker'] ?? '');
    $warning = (string) ($query['warn'] ?? '');

    if ($path === '/slow') {
        $seconds = min(30, max(0, (int) ($query['seconds'] ?? 3)));

        if (preg_match('/^[a-z0-9-]{1,64}$/', $marker) === 1) {
            touch("/tmp/{$marker}.started");
        }

        if (isset($query['busy'])) {
            $end = microtime(true) + $seconds;
            while (microtime(true) < $end) {
                // computing, as a long request does
            }
        } else {
            sleep($seconds);
        }

        $body = json_encode(['fixture' => 'ok', 'slept' => $seconds], JSON_THROW_ON_ERROR);
        $worker->respond(new Response(200, ['Content-Type' => 'application/json; charset=utf-8'], $body));

        continue;
    }

    if (preg_match('/^[a-z0-9-]{1,64}$/', $warning) === 1) {
        trigger_error("fixture warning {$warning}", E_USER_WARNING);
    }

    $uri = $request->getUri();
    $body = json_encode(
        [
            'fixture' => 'ok',
            'method' => $request->getMethod(),
            'uri' => $uri->getPath() . ($uri->getQuery() !== '' ? '?' . $uri->getQuery() : ''),
            'uid' => posix_geteuid(),
            'pid' => getmypid(),
            'cwd' => getcwd(),
            'env' => [
                'FIXTURE_CONFIG' => getenv('FIXTURE_CONFIG'),
                'YII_DEBUG' => getenv('YII_DEBUG'),
                'YII_ENV' => getenv('YII_ENV'),
            ],
            'ini' => [
                'disable_functions' => ini_get('disable_functions'),
                'display_errors' => ini_get('display_errors'),
                'log_errors' => ini_get('log_errors'),
                'max_input_vars' => ini_get('max_input_vars'),
                'memory_limit' => ini_get('memory_limit'),
                'opcache.enable_cli' => ini_get('opcache.enable_cli'),
                'opcache.jit' => ini_get('opcache.jit'),
                'opcache.validate_timestamps' => ini_get('opcache.validate_timestamps'),
                'session.save_path' => ini_get('session.save_path'),
                'xdebug.connect_timeout_ms' => ini_get('xdebug.connect_timeout_ms'),
                'xdebug.start_with_request' => ini_get('xdebug.start_with_request'),
            ],
            'opcache' => function_exists('opcache_get_status') && opcache_get_status(false) !== false,
            'sockets' => extension_loaded('sockets'),
        ],
        JSON_THROW_ON_ERROR,
    );

    $worker->respond(new Response(200, ['Content-Type' => 'application/json; charset=utf-8'], $body));
}
