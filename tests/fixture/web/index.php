<?php

declare(strict_types=1);

// Front controller of the test fixture, in the place of a Yii application's web/index.php. The web server routes every
// path that is not a file to it, so `/site/index` reaches it like a pretty URL of a Yii route. It answers with a JSON
// report of what the image contract tests check: the request as PHP saw it, the user that ran it, the environment and
// the effective settings. `/slow` runs slow.php through it, for a web server that executes the entry script only, and
// `?warn=NAME` raises the PHP warning "fixture warning NAME" first, to find it in the error log; with
// `?display_errors=0` it first turns display_errors off, as Yii's error handler does. `?session=1` starts a PHP session
// and reports whether PHP stored it.

if (strtok($_SERVER['REQUEST_URI'] ?? '', '?') === '/slow') {
    require __DIR__ . '/slow.php';

    return;
}

if (($_GET['display_errors'] ?? '') === '0') {
    ini_set('display_errors', '0');
}

$warning = (string) ($_GET['warn'] ?? '');

if (preg_match('/^[a-z0-9-]{1,64}$/', $warning) === 1) {
    trigger_error("fixture warning {$warning}", E_USER_WARNING);
}

$session = null;

if (($_GET['session'] ?? '') === '1') {
    $session = ['started' => session_start()];
    $_SESSION['fixture'] = 'ok';
    $session['written'] = session_write_close();
    $session['save_path'] = session_save_path();
}

header('Content-Type: application/json; charset=utf-8');

// The shell functions of the image's default PHP_DISABLE_FUNCTIONS, reported as available or not
$shellFunctions = ['exec', 'passthru', 'shell_exec', 'system', 'proc_open', 'popen'];

echo json_encode(
    [
        'fixture' => 'ok',
        'method' => $_SERVER['REQUEST_METHOD'] ?? '',
        'uri' => $_SERVER['REQUEST_URI'] ?? '',
        'body' => (string) file_get_contents('php://input'),
        'path_info' => $_SERVER['PATH_INFO'] ?? '',
        'script_name' => $_SERVER['SCRIPT_NAME'] ?? '',
        'https' => ($_SERVER['HTTPS'] ?? '') === 'on',
        'uid' => posix_geteuid(),
        'session' => $session,
        'exec_available' => function_exists('exec'),
        'shell_functions_available' => array_combine($shellFunctions, array_map('function_exists', $shellFunctions)),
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
            'display_errors' => ini_get('display_errors'),
            'error_reporting' => error_reporting(),
            'memory_limit' => ini_get('memory_limit'),
            'opcache.jit' => ini_get('opcache.jit'),
            'opcache.revalidate_freq' => ini_get('opcache.revalidate_freq'),
            'opcache.validate_timestamps' => ini_get('opcache.validate_timestamps'),
            'session.cookie_samesite' => ini_get('session.cookie_samesite'),
            'session.cookie_secure' => ini_get('session.cookie_secure'),
            'xdebug.connect_timeout_ms' => ini_get('xdebug.connect_timeout_ms'),
            'xdebug.start_with_request' => ini_get('xdebug.start_with_request'),
        ],
    ],
    JSON_THROW_ON_ERROR,
);
