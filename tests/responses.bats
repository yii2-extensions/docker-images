#!/usr/bin/env bats
# Responses pass through Apache as the application sends them.
# docs/configuration.md "Apache and HTTPS" (cookie attributes, error response bodies, dynamic cache policy, static
# cache lifetimes and the default Content-Security-Policy).

load helpers

# Every test of this file checks Apache, which only the apache flavor has.
setup() {
    only_for_flavors apache
}

@test "passes an application error status and its body through unchanged" {
    start_app

    assert_equal 422 "$(http_status '/responses.php?error=1')"
    assert_json "$(http_get '/responses.php?error=1')" '. == {"response": "application", "error": "invalid input"}'
}

@test "keeps the cookies the application sets, with their attributes" {
    start_app

    assert_equal "$(lines 'first=1; Path=/; Secure; HttpOnly; SameSite=None' 'second=2; path=/; httponly; samesite=Strict')" \
        "$(header_values Set-Cookie "$(http_headers '/responses.php?cookies=1')")"
}

@test "keeps the Content-Security-Policy the application sends" {
    start_app

    assert_equal "default-src 'none'; img-src data:" \
        "$(header_values Content-Security-Policy "$(http_headers '/responses.php?csp=1')")"
}

@test "adds upgrade-insecure-requests to the default Content-Security-Policy over HTTPS only" {
    start_app

    local over_http over_https
    over_http="$(header_values Content-Security-Policy "$(http_headers /responses.php)")"
    over_https="$(header_values Content-Security-Policy "$(https_headers /responses.php)")"

    assert_contains "$over_http" "default-src 'self'"
    assert_not_contains "$over_http" "upgrade-insecure-requests"
    assert_contains "$over_https" "default-src 'self'"
    assert_contains "$over_https" "upgrade-insecure-requests"
}

@test "adds no cache lifetime to dynamic responses" {
    start_app

    local headers
    headers="$(http_headers /responses.php)"

    assert_equal "" "$(header_values Expires "$headers")" "Expires header"
    assert_not_contains "$(header_values Cache-Control "$headers")" "max-age"
}

@test "serves static CSS with a cache lifetime of one year" {
    prepare_app
    mkdir -p "${APP_DIR}/web/assets/abc123"
    echo 'body { color: black; }' >"${APP_DIR}/web/assets/abc123/site.css"
    start_app

    assert_contains "$(header_values Cache-Control "$(http_headers /assets/abc123/site.css)")" "max-age=31536000"
}
