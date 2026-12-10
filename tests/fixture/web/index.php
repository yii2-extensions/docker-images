<?php

declare(strict_types=1);

// Front controller of the test fixture, in the place of a Yii application's web/index.php. The web server routes every
// path that is not a file to it, so `/site/index` reaches it like a pretty URL of a Yii route. It answers with a JSON
// report of what the image contract tests check: the request as PHP saw it, the user that ran it, the environment and
// the effective settings. `/slow` runs slow.php through it, for a web server that executes the entry script only, and
// `?warn=NAME` raises the PHP warning "fixture warning NAME" first, to find it in the error log.

if (strtok($_SERVER['REQUEST_URI'] ?? '', '?') === '/slow') {
    require __DIR__ . '/slow.php';

    return;
}

$warning = (string) ($_GET['warn'] ?? '');

if (preg_match('/^[a-z0-9-]{1,64}$/', $warning) === 1) {
    trigger_error("fixture warning {$warning}", E_USER_WARNING);
}

header('Content-Type: application/json; charset=utf-8');

echo json_encode(
    [
        'fixture' => 'ok',
        'method' => $_SERVER['REQUEST_METHOD'] ?? '',
        'uri' => $_SERVER['REQUEST_URI'] ?? '',
        'https' => ($_SERVER['HTTPS'] ?? '') === 'on',
        'uid' => posix_geteuid(),
        'exec_available' => function_exists('exec'),
        'constants' => [
            'E_ALL' => E_ALL,
            'E_DEPRECATED' => E_DEPRECATED,
            'E_ERROR' => E_ERROR,
            'E_WARNING' => E_WARNING,
        ],
        'env' => [
            'YII_DEBUG' => getenv('YII_DEBUG'),
            'YII_ENV' => getenv('YII_ENV'),
        ],
        'ini' => [
            'error_reporting' => error_reporting(),
            'memory_limit' => ini_get('memory_limit'),
            'opcache.jit' => ini_get('opcache.jit'),
            'opcache.revalidate_freq' => ini_get('opcache.revalidate_freq'),
            'opcache.validate_timestamps' => ini_get('opcache.validate_timestamps'),
            'session.cookie_samesite' => ini_get('session.cookie_samesite'),
            'session.cookie_secure' => ini_get('session.cookie_secure'),
        ],
    ],
    JSON_THROW_ON_ERROR,
);
