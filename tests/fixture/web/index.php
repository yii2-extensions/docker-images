<?php

declare(strict_types=1);

// Front controller of the test fixture, in the place of a Yii application's web/index.php. Apache routes every path
// that is not a file to it, so `/site/index` reaches it like a pretty URL of a Yii route. It answers with a JSON report
// of what the image contract tests check: the request as PHP saw it, the user that ran it and the effective settings.

header('Content-Type: application/json; charset=utf-8');

echo json_encode(
    [
        'fixture' => 'ok',
        'method' => $_SERVER['REQUEST_METHOD'] ?? '',
        'uri' => $_SERVER['REQUEST_URI'] ?? '',
        'https' => ($_SERVER['HTTPS'] ?? '') === 'on',
        'uid' => posix_geteuid(),
        'exec_available' => function_exists('exec'),
        'ini' => [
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
