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
# web/css and one among the published assets, a JavaScript file and a JavaScript module, a PNG and an SVG image, a WOFF2
# font and an HTML page.
add_static_files() {
    prepare_app
    mkdir -p "${APP_DIR}/web/css" "${APP_DIR}/web/assets/abc123" "${APP_DIR}/web/images" "${APP_DIR}/web/fonts"
    echo 'body { color: black; }' >"${APP_DIR}/web/css/site.css"
    echo 'body { color: black; }' >"${APP_DIR}/web/assets/abc123/site.css"
    echo 'app();' >"${APP_DIR}/web/assets/abc123/app.js"
    echo 'export default 1;' >"${APP_DIR}/web/assets/abc123/module.mjs"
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

@test "names only Apache in its Server header and sends no X-Powered-By, even with PHP_EXPOSE=1" {
    add_static_files
    start_app PHP_EXPOSE=1
    local path headers

    for path in /site/index '/responses.php?error=1' /css/site.css /missing.css; do
        headers="$(http_headers "$path")"
        assert_equal Apache "$(header_values Server "$headers")" "Server header of ${path}"
        assert_equal "" "$(header_values X-Powered-By "$headers")" "X-Powered-By header of ${path}"
    done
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

@test "gives images, CSS, JavaScript and fonts a one-year cache lifetime by default" {
    add_static_files
    start_app

    for path in /css/site.css /assets/abc123/site.css /assets/abc123/app.js /assets/abc123/module.mjs \
        /images/logo.png /images/logo.svg /fonts/font.woff2; do
        assert_equal "max-age=31536000 31536000" "$(cache_lifetime "$path")" "Cache lifetime of ${path}"
    done
    assert_equal "max-age=0 0" "$(cache_lifetime /page.html)" "Cache lifetime of an HTML page"
}

@test "has browsers revalidate static files at APACHE_STATIC_CACHE_MAX_AGE=0, answering 304" {
    add_static_files
    start_app APACHE_STATIC_CACHE_MAX_AGE=0

    assert_contains "$(docker logs "$APP" 2>&1)" "Browsers revalidate images, CSS, JavaScript and fonts on every use"
    for path in /css/site.css /assets/abc123/site.css /assets/abc123/app.js /assets/abc123/module.mjs \
        /images/logo.png /images/logo.svg /fonts/font.woff2 /page.html; do
        assert_equal "max-age=0 0" "$(cache_lifetime "$path")" "Cache lifetime of ${path}"
    done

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

@test "gives images, CSS, JavaScript and fonts the lifetime of APACHE_STATIC_CACHE_MAX_AGE" {
    add_static_files
    start_app APACHE_STATIC_CACHE_MAX_AGE=03600

    for path in /css/site.css /assets/abc123/app.js /images/logo.png /fonts/font.woff2; do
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

@test "answers 304 to revalidations of Brotli and gzip answers, over HTTP/1.1 and HTTP/2" {
    add_static_files
    # mod_deflate leaves a body of a few bytes as it is
    for _ in {1..20}; do echo 'body { color: black; margin: 0; }'; done >"${APP_DIR}/web/css/site.css"
    start_app APACHE_STATIC_CACHE_MAX_AGE=0

    local scheme encoding answer etag modified what
    local -a request
    for scheme in http https; do
        for encoding in br gzip; do
            request=(/css/site.css --header "Accept-Encoding: ${encoding}")
            if [[ "$scheme" == https ]]; then
                request+=(--http2)
            fi
            what="${scheme}, ${encoding}"
            answer="$("${scheme}_headers" "${request[@]}")"
            etag="$(header_values ETag "$answer")"
            modified="$(header_values Last-Modified "$answer")"
            assert_equal "$encoding" "$(header_values Content-Encoding "$answer")" "Content-Encoding (${what})"
            assert_contains "$etag" "-${encoding}\""

            # A browser revalidates with both validators, and If-None-Match decides
            assert_equal 304 "$("${scheme}_status" "${request[@]}" --header "If-None-Match: ${etag}" \
                --header "If-Modified-Since: ${modified}")" "Status by ETag and Last-Modified (${what})"
            assert_equal 304 "$("${scheme}_status" "${request[@]}" --header "If-None-Match: ${etag}")" \
                "Status by ETag (${what})"
            assert_equal 304 "$("${scheme}_status" "${request[@]}" --header "If-Modified-Since: ${modified}")" \
                "Status by Last-Modified (${what})"
            assert_contains "$(header_values Vary "$("${scheme}_headers" "${request[@]}" \
                --header "If-None-Match: ${etag}")")" "Accept-Encoding"
            # The ETag names one encoding: the same file in no encoding is answered in full
            assert_equal 200 "$("${scheme}_status" /css/site.css --header "If-None-Match: ${etag}")" \
                "Status by ETag without Accept-Encoding (${what})"
            # ... and so is a request that refuses that encoding with q=0
            assert_equal 200 "$("${scheme}_status" /css/site.css --header "Accept-Encoding: ${encoding};q=0" \
                --header "If-None-Match: ${etag}")" "Status by ETag with ${encoding};q=0 (${what})"
        done
    done
    assert_equal 200 "$(http_status /css/site.css --header 'Accept-Encoding: br' --header "If-None-Match: ${etag}")" \
        "Status by the ETag of gzip with Accept-Encoding: br"

    # A changed stylesheet reaches the browser at its next revalidation
    etag="$(header_values ETag "$(http_headers /css/site.css --header 'Accept-Encoding: br')")"
    echo 'body { color: navy; }' >"${APP_DIR}/web/css/site.css"
    assert_equal 200 "$(http_status /css/site.css --header 'Accept-Encoding: br' --header "If-None-Match: ${etag}")" \
        "Status after a change"
    assert_equal 'body { color: navy; }' "$(http_get /css/site.css --compressed --header 'Accept-Encoding: br')"
}

@test "sends the default Content-Security-Policy and Permissions-Policy with single spaces" {
    start_app

    local headers csp permissions
    for headers in "$(http_headers /responses.php)" "$(https_headers /responses.php)"; do
        csp="$(header_values Content-Security-Policy "$headers")"
        permissions="$(header_values Permissions-Policy "$headers")"
        assert_contains "$csp" "default-src 'self'; script-src 'self' 'unsafe-inline' 'unsafe-eval'; style-src"
        assert_not_contains "$csp" "  "
        assert_contains "$permissions" "accelerometer=(), autoplay=(), bluetooth=()"
        assert_not_contains "$permissions" "  "
    done
}
