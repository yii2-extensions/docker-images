<?php

declare(strict_types=1);

// FastCGI client of the fpm tests: sends one GET request for a path to PHP-FPM, as a web server would, and prints the
// answer of PHP-FPM as it arrives (headers, an empty line, the body). It reaches PHP-FPM pages that the web tier of the
// tests does not route, such as the status page. Run it with the image's PHP in another container on the network:
//
//   php -n fastcgi.php <host:port> <path>
//
// Exits with 1 when the connection fails or PHP-FPM does not complete the answer within five seconds.

[, $address, $path] = $argv + [null, '127.0.0.1:9000', '/fpm-ping'];

$socket = @stream_socket_client("tcp://{$address}", $code, $error, 5);

if ($socket === false) {
    fwrite(STDERR, "cannot connect to {$address}: {$error}\n");
    exit(1);
}

stream_set_timeout($socket, 5);

$record = static fn (int $type, string $content): string => pack('CCnnCx', 1, $type, 1, strlen($content), 0) . $content;
$length = static fn (string $text): string => strlen($text) < 128 ? chr(strlen($text)) : pack('N', strlen($text) | 0x80000000);
$params = '';

foreach (['REQUEST_METHOD' => 'GET', 'SCRIPT_NAME' => $path, 'SCRIPT_FILENAME' => $path, 'REQUEST_URI' => $path] as $name => $value) {
    $params .= $length($name) . $length($value) . $name . $value;
}

// FCGI_BEGIN_REQUEST (responder role), FCGI_PARAMS, end of FCGI_PARAMS, end of FCGI_STDIN
fwrite($socket, $record(1, pack('nCx5', 1, 0)) . $record(4, $params) . $record(4, '') . $record(5, ''));

$read = static function (int $bytes) use ($socket): string {
    $data = '';

    while (strlen($data) < $bytes) {
        $chunk = fread($socket, $bytes - strlen($data));

        if ($chunk === false || $chunk === '') {
            fwrite(STDERR, "no complete answer from {$GLOBALS['address']}\n");
            exit(1);
        }

        $data .= $chunk;
    }

    return $data;
};

do {
    $header = unpack('Cversion/Ctype/nrequest/nlength/Cpadding', $read(8));
    $content = $header['length'] > 0 ? $read($header['length']) : '';

    if ($header['padding'] > 0) {
        $read($header['padding']);
    }

    // FCGI_STDOUT
    if ($header['type'] === 6) {
        echo $content;
    }
    // FCGI_END_REQUEST
} while ($header['type'] !== 3);
