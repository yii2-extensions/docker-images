#!/usr/bin/env bats
# PHP and the tools of each variant.
# README.md "Variants" and "Extending the image"; docs/configuration.md "PHP".

load helpers

# The extensions of each variant, as the README "Variants" table lists them: those of every variant, and those dev adds.
# A build with other lists (per-version `args` in docker-bake.hcl) passes them in the same variables; installer-only
# entries such as @composer and version suffixes such as -3.4.5 are not extension names and are ignored.
variant_extensions() {
    local -a every dev extensions
    local extension
    read -r -a every <<<"${PHP_EXTENSIONS-apcu bcmath gd imagick intl opcache pcntl pdo_mysql pdo_pgsql redis sockets zip}"
    read -r -a dev <<<"${PHP_EXTENSIONS_DEV-xdebug}"
    extensions=("${every[@]}")
    if [[ "$IMAGE_VARIANT" == dev ]]; then
        extensions+=("${dev[@]}")
    fi
    for extension in "${extensions[@]}"; do
        if [[ "$extension" != @* ]]; then
            printf '%s\n' "${extension%%-*}"
        fi
    done
}

@test "runs the PHP version the image is built for" {
    run -0 run_in_image php -r 'echo PHP_MAJOR_VERSION, ".", PHP_MINOR_VERSION;'

    assert_equal "$IMAGE_PHP_VERSION" "$output"
}

@test "loads every PHP extension of its variant" {
    local -a extensions
    mapfile -t extensions < <(variant_extensions)

    # Zend extensions such as OPcache register as "Zend <name>"
    # shellcheck disable=SC2016 # PHP code, its variables are not shell variables
    run -0 run_in_image php -r '
        foreach (array_slice($argv, 1) as $extension) {
            if (!extension_loaded($extension) && !extension_loaded("zend {$extension}")) {
                echo "missing: {$extension}\n";
            }
        }' "${extensions[@]}"

    assert_equal "" "$output" "Extensions missing from the ${IMAGE_VARIANT} image"
}

@test "leaves the optional extensions out of every variant, for install-extensions to add" {
    local -a configured optional=()
    local extension
    mapfile -t configured < <(variant_extensions)

    # A build with its own lists may name one of them (PHP_EXTENSIONS, PHP_EXTENSIONS_DEV): its variant loads it then.
    for extension in memcached mongodb oci8 pdo_oci pdo_sqlsrv soap sqlsrv tidy yaml; do
        if [[ " ${configured[*]} " != *" ${extension} "* ]]; then
            optional+=("$extension")
        fi
    done

    # shellcheck disable=SC2016 # PHP code, its variables are not shell variables
    run -0 run_in_image php -r '
        foreach (array_slice($argv, 1) as $extension) {
            if (extension_loaded($extension)) {
                echo "loaded: {$extension}\n";
            }
        }' "${optional[@]}"

    assert_equal "" "$output" "Optional extensions loaded by the ${IMAGE_VARIANT} image"
}

@test "prod: does not load Xdebug" {
    only_for_variants prod

    run -0 run_in_image php -r 'echo extension_loaded("xdebug") ? "loaded" : "not loaded";'

    assert_equal "not loaded" "$output"
}

@test "prod: compiles assert() calls out, so they cost nothing and never fail a request" {
    only_for_variants prod

    run -0 run_in_image php -r 'assert(false); echo ini_get("zend.assertions");'

    assert_equal -1 "$output" "zend.assertions"
}

@test "dev: executes assert() calls and throws AssertionError when one fails" {
    only_for_variants dev

    run -0 run_in_image php -r 'try { assert(false); echo "not executed"; } catch (AssertionError) { echo "thrown"; }'

    assert_equal thrown "$output"
}

@test "prod: serves requests without OPcache timestamp checks, with the tracing JIT and HTTPS-only session cookies" {
    only_for_flavors apache fpm
    only_for_variants prod
    start_app

    assert_json "$(http_get /site/index)" '.ini["opcache.validate_timestamps"] == "0" and .ini["opcache.jit"] == "tracing"
        and .ini["session.cookie_secure"] == "1" and .ini["session.cookie_samesite"] == "Strict"'
}

@test "dev: serves requests with OPcache revalidating every file and the JIT disabled" {
    only_for_flavors apache fpm
    only_for_variants dev
    start_app

    assert_json "$(http_get /site/index)" '.ini["opcache.validate_timestamps"] == "1"
        and .ini["opcache.revalidate_freq"] == "0" and .ini["opcache.jit"] == "0"'
}

@test "dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to commands, Xdebug's defaults when unset" {
    only_with_xdebug
    local code='echo ini_get("xdebug.start_with_request"), " ", ini_get("xdebug.connect_timeout_ms"), "\n";'

    run -0 run_in_image php -r "$code"
    assert_equal "default 200" "$output" "Without the variables and without the entrypoint"

    run -0 run_container PHP_XDEBUG_START_WITH_REQUEST=yes PHP_XDEBUG_CONNECT_TIMEOUT_MS=50 -- php -r "$code"
    assert_equal "yes 50" "$(grep -E -x '[a-z]+ [0-9]+' <<<"$output")" "With the variables, through the entrypoint"
}

@test "dev: applies PHP_XDEBUG_START_WITH_REQUEST and PHP_XDEBUG_CONNECT_TIMEOUT_MS to web requests and docker exec" {
    only_for_flavors apache fpm frankenphp
    only_with_xdebug
    start_app PHP_XDEBUG_START_WITH_REQUEST=trigger PHP_XDEBUG_CONNECT_TIMEOUT_MS=50

    assert_json "$(http_get /site/index)" '.ini["xdebug.start_with_request"] == "trigger"
        and .ini["xdebug.connect_timeout_ms"] == "50"'
    run -0 docker exec "$APP" php -r 'echo ini_get("xdebug.start_with_request"), " ", ini_get("xdebug.connect_timeout_ms");'
    assert_equal "trigger 50" "$output" "docker exec"
}

@test "accepts the Xdebug variables without a startup warning, also where Xdebug is not loaded" {
    run -0 run_container PHP_XDEBUG_START_WITH_REQUEST=yes PHP_XDEBUG_CONNECT_TIMEOUT_MS=50 \
        -- php -d display_startup_errors=1 -d error_reporting=-1 -r 'echo "xdebug-variables-ok\n";'

    assert_contains "$output" "xdebug-variables-ok"
    assert_not_contains "$output" "Warning"
}

@test "reads and writes PNG, JPEG, WebP and GIF with Imagick, and ships without Ghostscript" {
    if ! variant_extensions | grep -qx imagick; then
        skip "imagick is not part of this build"
    fi

    # shellcheck disable=SC2016 # PHP code, its variables are not shell variables
    run -0 run_in_image php -r '
        foreach (["png", "jpeg", "webp", "gif"] as $format) {
            $image = new Imagick();
            $image->newImage(4, 3, new ImagickPixel("red"));
            $image->setImageFormat($format);
            $copy = new Imagick();
            $copy->readImageBlob($image->getImageBlob());
            echo $format, " ", $copy->getImageWidth(), "x", $copy->getImageHeight(), "\n";
        }'
    assert_equal "$(lines 'png 4x3' 'jpeg 4x3' 'webp 4x3' 'gif 4x3')" "$output"

    run -127 run_in_image gs --version
}

@test "reports the errors of PHP_ERROR_REPORTING in web requests, every level but deprecations by default" {
    only_for_flavors apache fpm frankenphp
    start_app

    assert_json "$(http_get /site/index)" '.ini.error_reporting == (.constants.E_ALL - .constants.E_DEPRECATED)'
}

@test "applies a custom PHP_ERROR_REPORTING to web requests, and refuses a value that is not an error level" {
    only_for_flavors apache fpm frankenphp
    start_app PHP_ERROR_REPORTING='E_ERROR | E_WARNING'

    assert_json "$(http_get /site/index)" '.ini.error_reporting == (.constants.E_ERROR + .constants.E_WARNING)'

    run -0 run_app PHP_ERROR_REPORTING=-1 -- true
    # E_STRICT is deprecated from PHP 8.4: naming it must not turn its deprecation notice into the level.
    run -0 run_app PHP_ERROR_REPORTING='E_ALL & ~E_DEPRECATED & ~E_STRICT' -- true

    run -1 run_app PHP_ERROR_REPORTING='system("id")' -- true

    assert_contains "$output" "PHP_ERROR_REPORTING is not an error level"
    assert_contains "$output" "Remedy:"
}

@test "displays PHP errors with PHP_DISPLAY_ERRORS=1 until the application turns display_errors off, as Yii does" {
    only_for_flavors apache fpm frankenphp
    start_app PHP_DISPLAY_ERRORS=1

    assert_contains "$(http_get '/site/index?warn=shown')" "fixture warning shown"
    assert_json "$(http_get '/site/index?warn=hidden&display_errors=0')" \
        '.fixture == "ok" and .ini.display_errors == "0"'
}

@test "applies PHP_MEMORY_LIMIT to web requests" {
    only_for_flavors apache fpm frankenphp

    start_app PHP_MEMORY_LIMIT=192M

    assert_json "$(http_get /site/index)" '.ini.memory_limit == "192M"'
}

@test "blocks the shell functions of PHP_DISABLE_FUNCTIONS in web requests, not in the CLI" {
    only_for_flavors apache fpm frankenphp

    start_app

    assert_json "$(http_get /site/index)" '.shell_functions_available == {exec: false, passthru: false,
        shell_exec: false, system: false, proc_open: false, popen: false}'

    run -0 run_in_image php -r 'echo function_exists("exec") ? "available" : "disabled";'
    assert_equal available "$output"
}

@test "applies a custom PHP_DISABLE_FUNCTIONS to web requests" {
    only_for_flavors apache fpm frankenphp

    start_app PHP_DISABLE_FUNCTIONS=shell_exec

    assert_json "$(http_get /site/index)" '.shell_functions_available == {exec: true, passthru: true, shell_exec: false,
        system: true, proc_open: true, popen: true}'
}

@test "keeps the default PHP_DISABLE_FUNCTIONS when the variable is removed from the container environment" {
    only_for_flavors apache fpm frankenphp

    # `--env NAME` without a value removes an image variable when NAME is not set where docker runs
    unset PHP_DISABLE_FUNCTIONS
    start_app --env PHP_DISABLE_FUNCTIONS

    assert_json "$(http_get /site/index)" '.shell_functions_available == {exec: false, passthru: false,
        shell_exec: false, system: false, proc_open: false, popen: false}'
}

@test "keeps serving with the defaults of the PHP-FPM pool variables when they are removed from the environment" {
    only_for_flavors apache fpm
    local -a removed=()
    local name

    run -0 run_in_image sh -c 'cat /usr/local/etc/php-fpm.d/*.conf | grep -o "[$]{PHP_[A-Z_]*" | sort -u'
    for name in ${output//\$\{/}; do
        unset "$name"
        removed+=(--env "$name")
    done
    start_app "${removed[@]}"

    assert_json "$(http_get /site/index)" '.fixture == "ok" and .ini.memory_limit == "256M"'
}

@test "falls back to the image's own default for every PHP-FPM pool variable" {
    only_for_flavors apache fpm
    local -A fallback=()
    local entry name environment

    run -0 run_in_image sh -c 'cat /usr/local/etc/php-fpm.d/*.conf | grep -o "[$]{PHP_[A-Z_]*[^}]*}"'
    # The pool files load in name order, so a later fallback of the same variable is the one PHP-FPM uses
    while read -r entry; do
        if [[ ! "$entry" =~ ^\$\{(PHP_[A-Z_]+):-(.*)\}$ ]]; then
            printf 'No fallback in %s\n' "$entry" >&2
            return 1
        fi
        fallback[${BASH_REMATCH[1]}]="${BASH_REMATCH[2]}"
    done <<<"$output"
    # One NAME=value per line, the last one included
    environment="$(docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$IMAGE")"$'\n'
    for name in "${!fallback[@]}"; do
        assert_contains "$environment" "${name}=${fallback[$name]}"$'\n'
    done
}

@test "stops PHP-FPM at startup with a pool variable that is not a valid value, and says which" {
    only_for_flavors apache fpm

    run ! run_container PHP_FPM_MAX_CHILDREN=many -- php-fpm --test
    assert_contains "$output" "unable to parse value for entry 'pm.max_children'"

    run ! run_container PHP_FPM_PM=sometimes -- php-fpm --test
    assert_contains "$output" "invalid process manager"
}

@test "starts PHP and PHP-FPM without startup warnings" {
    only_for_flavors apache fpm

    run -0 run_in_image php -r 'echo "ok";'
    assert_equal ok "$output"

    run -0 run_in_image php-fpm --test
    assert_equal "" "$output"
}

@test "includes Composer" {
    run -0 run_in_image composer --version

    assert_contains "$output" "Composer version 2."
}

@test "dev: includes Node.js 24 and npm" {
    only_for_variants dev

    run -0 run_in_image node --version
    assert_contains "$output" "v24."
    run -0 run_in_image npm --version
}

@test "prod: ships without Node.js and npm" {
    only_for_variants prod

    run -127 run_in_image node --version
    run -127 run_in_image npm --version
}

@test "ships without a compiler toolchain or the PHP source" {
    run -127 run_in_image gcc --version
    run -127 run_in_image make --version
    run -1 run_in_image test -e /usr/src/php.tar.xz
}

@test "resolves the shared libraries of every program and extension it ships, through the image's loader cache" {
    local script
    # Prints each unresolved library and each file ldd could not inspect, then how many files it inspected. Scripts and
    # statically linked programs have nothing to resolve. The build checks the same before the image is exported; this
    # checks the exported image, with its own loader cache.
    script="$(
        cat <<'SCRIPT'
command -v ldd >/dev/null || { echo "ldd is missing from the image"; exit 2; }
extension_dir="$(php -r 'echo ini_get("extension_dir");')"
inspected=0
while IFS= read -r file; do
    if result="$(ldd "$file" 2>&1)"; then
        inspected=$((inspected + 1))
        sed -n "s|^[[:space:]]*\(.*not found\)|${file}: \1|p" <<<"$result"
    elif [[ "$result" == *"not a dynamic executable"* || "$result" == *"statically linked"* ]]; then
        :
    else
        echo "${file}: ldd failed: ${result}"
    fi
done < <(find /usr/local/bin /usr/local/sbin "$extension_dir" /usr/sbin/apache2 /usr/lib/apache2/modules -type f \
    \( -perm /111 -o -name '*.so*' \) 2>/dev/null)
echo "inspected ${inspected}"
SCRIPT
    )"

    run -0 run_in_image bash -c "$script"

    assert_equal "" "$(sed '$d' <<<"$output")" "Unresolved shared libraries, or files ldd could not inspect"
    assert_contains "$(tail -n 1 <<<"$output")" "inspected "
    assert_less_than 0 "${output##*inspected }" "Files inspected"
}
