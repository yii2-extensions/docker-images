#!/usr/bin/env bats
# Serving the application over HTTP and HTTPS.
# README.md "Quick start" and "Configuration"; docs/configuration.md "Apache and HTTPS".

load helpers

# Every test of this file checks Apache, which only the apache flavor has.
setup() {
    only_for_flavors apache
}

@test "serves the application over HTTP on port 80" {
    start_app

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .uri == "/site/index" and .https == false'
}

@test "serves the application over HTTPS on port 443 with a generated self-signed certificate" {
    start_app

    assert_json "$(https_get /site/index)" '.fixture == "ok" and .https == true'
}

@test "speaks HTTP/2 over HTTPS" {
    start_app

    assert_equal 2 "$(https_get /site/index --http2 --output /dev/null --write-out '%{http_version}')"
}

@test "listens on the ports set by APACHE_HTTP_PORT and APACHE_HTTPS_PORT" {
    start_app APACHE_HTTP_PORT=8080 APACHE_HTTPS_PORT=8443

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_json "$(https_get /site/index)" '.fixture == "ok" and .https == true'
}

@test "serves HTTP only when APACHE_SSL_ENABLED is false" {
    start_app APACHE_SSL_ENABLED=false

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal 000 "$(https_status /site/index)" "HTTPS status (000: nothing answers)"
}

@test "redirects HTTP to HTTPS with status 301 when APACHE_SSL_REDIRECT is true" {
    start_app APACHE_SSL_REDIRECT=true

    assert_equal "301 https://example.com/site?a=1" "$(http_redirect '/site?a=1' example.com)"
    assert_equal "301 https://localhost:8443/site?a=1" "$(http_redirect '/site?a=1' localhost)"
}

@test "redirects every host to APACHE_HTTPS_PORT when it is not 443" {
    start_app APACHE_SSL_REDIRECT=true APACHE_HTTPS_PORT=8443

    assert_equal "301 https://example.com:8443/site?a=1" "$(http_redirect '/site?a=1' example.com)"
    assert_equal "301 https://localhost:8443/site?a=1" "$(http_redirect '/site?a=1' localhost)"
}

@test "serves HTTPS with the certificate mounted at SSL_CERT_FILE and SSL_KEY_FILE" {
    make_certificate "${BATS_TEST_TMPDIR}/certs" app.example.test
    start_app --volume "${BATS_TEST_TMPDIR}/certs:/run/certs:ro,Z" SSL_AUTO_GENERATE=false \
        SSL_CERT_FILE=/run/certs/cert.pem SSL_KEY_FILE=/run/certs/key.pem

    assert_json "$(https_get_verified /site/index app.example.test "${BATS_TEST_TMPDIR}/certs/cert.pem")" '.https == true'
}

@test "serves HTTP only, and says why, when no certificate is mounted and SSL_AUTO_GENERATE is false" {
    start_app SSL_AUTO_GENERATE=false

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal 000 "$(https_status /site/index)" "HTTPS status (000: nothing answers)"
    assert_contains "$(docker logs "$APP" 2>&1)" "falling back to HTTP-only"
}

@test "serves HTTP only, and says why, when the --user cannot read the mounted key" {
    make_certificate "${BATS_TEST_TMPDIR}/certs" app.example.test
    chmod 0600 "${BATS_TEST_TMPDIR}/certs/key.pem"
    start_app --user "${OTHER_UID}:${OTHER_UID}" --volume "${BATS_TEST_TMPDIR}/certs:/run/certs:ro,Z" \
        SSL_AUTO_GENERATE=false \
        SSL_CERT_FILE=/run/certs/cert.pem SSL_KEY_FILE=/run/certs/key.pem

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal 000 "$(https_status /site/index)" "HTTPS status (000: nothing answers)"
    assert_contains "$(docker logs "$APP" 2>&1)" "is not readable by uid=${OTHER_UID}"
}

@test "serves the document root set by APACHE_DOCUMENT_ROOT, with its published assets" {
    prepare_app
    mv "${APP_DIR}/web" "${APP_DIR}/public"
    mkdir -p "${APP_DIR}/public/assets/abc123"
    echo 'app();' >"${APP_DIR}/public/assets/abc123/app.js"
    start_app APACHE_DOCUMENT_ROOT=/var/www/app/public

    assert_json "$(http_get /site/index)" '.fixture == "ok"'
    assert_equal 'app();' "$(http_get /assets/abc123/app.js)"
}

@test "serves published assets, including directories named widgets and vendor" {
    prepare_app
    mkdir -p "${APP_DIR}/web/assets/abc123/widgets" "${APP_DIR}/web/assets/abc123/vendor"
    echo 'menu();' >"${APP_DIR}/web/assets/abc123/widgets/menu.js"
    echo 'library();' >"${APP_DIR}/web/assets/abc123/vendor/library.js"
    start_app

    assert_equal 'menu();' "$(http_get /assets/abc123/widgets/menu.js)"
    assert_equal 'library();' "$(http_get /assets/abc123/vendor/library.js)"
}

@test "denies hidden files such as .env in the document root" {
    prepare_app
    echo 'SECRET=value' >"${APP_DIR}/web/.env"
    start_app

    assert_equal 403 "$(http_status /.env)"
}

@test "passes PUT, PATCH and DELETE requests to the application" {
    start_app

    for method in PUT PATCH DELETE; do
        assert_json "$(http_get /api/items/1 --request "$method")" ".method == \"${method}\""
    done
}
