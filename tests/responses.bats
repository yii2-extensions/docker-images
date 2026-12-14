#!/usr/bin/env bats
# Responses pass through Apache as the application sends them.
# docs/configuration.md "Apache and HTTPS" (cookie attributes, error response bodies, dynamic cache policy, static
# cache lifetimes and the default Content-Security-Policy).

load helpers

# Every test of this file checks Apache, which only the apache flavor has.
setup() {
    only_for_flavors apache
}

# Copies the fixture (prepare_app) and adds a static file of each kind the cache lifetime tests request: a stylesheet in
# web/css and one among the published assets, a JavaScript file, a PNG and an SVG image, a WOFF2 font and an HTML page.
add_static_files() {
    prepare_app
    mkdir -p "${APP_DIR}/web/css" "${APP_DIR}/web/assets/abc123" "${APP_DIR}/web/images" "${APP_DIR}/web/fonts"
    echo 'body { color: black; }' >"${APP_DIR}/web/css/site.css"
    echo 'body { color: black; }' >"${APP_DIR}/web/assets/abc123/site.css"
    echo 'app();' >"${APP_DIR}/web/assets/abc123/app.js"
    printf '\x89PNG\r\n\x1a\n' >"${APP_DIR}/web/images/logo.png"
    printf '<svg xmlns="http://www.w3.org/2000/svg"/>\n' >"${APP_DIR}/web/images/logo.svg"
    printf 'wOF2' >"${APP_DIR}/web/fonts/font.woff2"
    printf '<!doctype html><title>Page</title>\n' >"${APP_DIR}/web/page.html"
    chmod -R a+rX "$APP_DIR"
}

# Usage: cache_lifetime <path>
# Prints the cache lifetime of the HTTP answer for the path: its Cache-Control value and the seconds from its Date to
# its Expires header, separated by a space; "none" when it sends neither header.
cache_lifetime() {
    local headers cache_control expires
    headers="$(http_headers "$1")"
    cache_control="$(header_values Cache-Control "$headers")"
    expires="$(header_values Expires "$headers")"
    if [[ -z "$cache_control" && -z "$expires" ]]; then
        printf 'none'
        return 0
    fi
    printf '%s %s' "$cache_control" \
        "$(($(date -d "${expires:-missing}" +%s) - $(date -d "$(header_values Date "$headers")" +%s)))"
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

@test "gives images, CSS and fonts a one-year cache lifetime by default, assets included" {
    add_static_files
    start_app

    for path in /css/site.css /assets/abc123/site.css /images/logo.png /images/logo.svg /fonts/font.woff2; do
        assert_equal "max-age=31536000 31536000" "$(cache_lifetime "$path")" "Cache lifetime of ${path}"
    done
    # Debian serves JavaScript as text/javascript, which has no lifetime; HTML has one of zero seconds
    assert_equal none "$(cache_lifetime /assets/abc123/app.js)" "Cache lifetime of a JavaScript file"
    assert_equal "max-age=0 0" "$(cache_lifetime /page.html)" "Cache lifetime of an HTML page"
}

@test "has browsers revalidate static files at APACHE_STATIC_CACHE_MAX_AGE=0, answering 304" {
    add_static_files
    start_app APACHE_STATIC_CACHE_MAX_AGE=0

    assert_contains "$(docker logs "$APP" 2>&1)" "Browsers revalidate images, CSS and fonts on every use"
    for path in /css/site.css /assets/abc123/site.css /images/logo.png /images/logo.svg /fonts/font.woff2; do
        assert_equal "max-age=0 0" "$(cache_lifetime "$path")" "Cache lifetime of ${path}"
    done
    assert_equal none "$(cache_lifetime /assets/abc123/app.js)" "Cache lifetime of a JavaScript file"
    assert_equal "max-age=0 0" "$(cache_lifetime /page.html)" "Cache lifetime of an HTML page"

    local headers etag modified
    headers="$(http_headers /css/site.css)"
    etag="$(header_values ETag "$headers")"
    modified="$(header_values Last-Modified "$headers")"
    assert_contains "$etag" '"'
    assert_contains "$modified" "GMT"
    assert_equal 304 "$(http_status /css/site.css --header "If-None-Match: ${etag}")" "Status by ETag"
    assert_equal 304 "$(http_status /css/site.css --header "If-Modified-Since: ${modified}")" "Status by Last-Modified"

    # A changed stylesheet reaches the browser at its next revalidation
    echo 'body { color: navy; }' >"${APP_DIR}/web/css/site.css"
    assert_equal 200 "$(http_status /css/site.css --header "If-None-Match: ${etag}")" "Status after a change"
    assert_equal 'body { color: navy; }' "$(http_get /css/site.css)"
}

@test "gives images, CSS and fonts the cache lifetime set by APACHE_STATIC_CACHE_MAX_AGE" {
    add_static_files
    start_app APACHE_STATIC_CACHE_MAX_AGE=03600

    for path in /css/site.css /images/logo.png /fonts/font.woff2; do
        assert_equal "max-age=3600 3600" "$(cache_lifetime "$path")" "Cache lifetime of ${path}"
    done
    assert_equal "max-age=0 0" "$(cache_lifetime /page.html)" "Cache lifetime of an HTML page"
}

@test "refuses an APACHE_STATIC_CACHE_MAX_AGE that is not a number of seconds, with a remedy" {
    local value
    for value in 1y -1 '3600 seconds' 2147483648; do
        run -1 run_app APACHE_STATIC_CACHE_MAX_AGE="$value" -- true

        assert_contains "$output" "APACHE_STATIC_CACHE_MAX_AGE must be a number of seconds from 0 to 2147483647"
        assert_contains "$output" "Remedy:"
    done

    run -0 run_app APACHE_STATIC_CACHE_MAX_AGE=2147483647 -- true
}

@test "keeps the one-year lifetime when APACHE_STATIC_CACHE_MAX_AGE is empty or removed" {
    add_static_files

    start_app APACHE_STATIC_CACHE_MAX_AGE=
    assert_equal "max-age=31536000 31536000" "$(cache_lifetime /css/site.css)" "Cache lifetime with an empty value"

    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    unset APACHE_STATIC_CACHE_MAX_AGE
    start_app --env APACHE_STATIC_CACHE_MAX_AGE
    assert_equal "max-age=31536000 31536000" "$(cache_lifetime /css/site.css)" "Cache lifetime without the variable"

    # apache2ctl run through docker exec reads the restored value too
    run -0 docker exec "$APP" apache2ctl -t
    assert_contains "$output" "Syntax OK"
}
