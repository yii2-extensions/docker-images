<?php

declare(strict_types=1);

// Answers with what a test asks for, to check that Apache passes the application's own status, body, cookies and
// headers through: ?error=1 answers 422 with a JSON error body, ?cookies=1 sets two cookies with attributes in
// different spellings, ?csp=1 sends the application's own Content-Security-Policy.

header('Content-Type: application/json; charset=utf-8');

$response = ['response' => 'application'];

if (isset($_GET['error'])) {
    http_response_code(422);
    $response['error'] = 'invalid input';
}

if (isset($_GET['cookies'])) {
    header('Set-Cookie: first=1; Path=/; Secure; HttpOnly; SameSite=None', false);
    header('Set-Cookie: second=2; path=/; httponly; samesite=Strict', false);
}

if (isset($_GET['csp'])) {
    header("Content-Security-Policy: default-src 'none'; img-src data:");
}

echo json_encode($response, JSON_THROW_ON_ERROR);
