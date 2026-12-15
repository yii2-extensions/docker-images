#==============================================================================
# Yii2 Docker - Build definition for docker buildx bake
#
# Every flavor (FLAVORS) is its own image repository, NAMESPACE/<flavor>, built from the Dockerfile target of the same
# name for every PHP version and variant (dot replaced by dash):
#   image-<flavor>-<php>-<variant>   tagged image
#   digest-<flavor>-<php>-<variant>  untagged image pushed by digest (CI manifest merge)
#   image-<php>-<variant>            the apache image under the target names of the earlier releases, and
#   digest-<php>-<variant>           the same for digest-*
#
# Examples:
#   docker buildx bake                                  # every stable image of every flavor
#   docker buildx bake image-fpm-8-5-prod --load        # one image into the local store
#   docker buildx bake image-8-5-prod --load            # the apache image, by its earlier target name
#   docker buildx bake --print image                    # every image-<flavor>-* target as JSON
#==============================================================================

# Registry and owner of the image repositories; each flavor is the repository <NAMESPACE>/<flavor>.
variable "NAMESPACE" {
  default = "ghcr.io/yii2-extensions"
}

# Repository of the apache images when set, instead of <NAMESPACE>/apache: the variable that named the one image
# repository before the flavors, kept so that its earlier uses (IMAGE=... docker buildx bake image-8-5-prod) still work.
variable "IMAGE" {
  default = ""
}

# Release version without the leading "v"; adds the "-v<VERSION>" tags when set.
variable "VERSION" {
  default = ""
}

# Release (X.Y.Z, without the leading "v") the source belongs to, for the OCI "version" label. CI sets it from the
# release tag it builds, also on the weekly rebuild, which leaves VERSION empty so that the frozen tags do not move.
# The label falls back to VERSION, then to "dev" for a build outside a release (pull requests, local builds).
variable "RELEASE" {
  default = ""
}

# PHP version whose "prod" variant also receives the "latest" tag of each repository.
variable "LATEST_PHP" {
  default = "8.5"
}

# OCI "created" label (RFC 3339 date-time); omitted when empty.
variable "CREATED" {
  default = ""
}

# OCI "revision" label (VCS commit); omitted when empty.
variable "REVISION" {
  default = ""
}

# Reproducible layers: the time (seconds since 1970, here 2026-12-11T00:00:00Z) that every build writes instead of the
# clock: the "created" time of the image configuration (the "created" label keeps the real time), the build dates the
# extension stages compile in, and, by the digest targets, every file time newer than it. With it, two builds of the
# same sources and upstream images give the same layers, so a release or weekly rebuild uploads only the layers whose
# content changed. A constant on purpose: a time taken from the commit would change every layer at every commit.
# Change it only on purpose: every layer of every image changes, so the next release uploads them all again and the
# extension stages build without cache once. An environment variable of the same name overrides it.
variable "SOURCE_DATE_EPOCH" {
  default = "1796947200"
}

# Image flavors, each a Dockerfile target and an image repository: Apache in front of PHP-FPM, PHP-FPM alone, the PHP
# command line, RoadRunner, and FrankenPHP. Their titles, descriptions and io.github.yii2-extensions.flavor labels live
# in the Dockerfile.
variable "FLAVORS" {
  default = ["apache", "fpm", "cli", "road-runner", "frankenphp"]
}

# RoadRunner release copied into the road-runner flavor (ghcr.io/roadrunner-server/roadrunner:<version>); also the
# default of the Dockerfile's ROADRUNNER_VERSION argument, keep both the same. Dependabot does not track it.
variable "ROADRUNNER_VERSION" {
  default = "3.4.0"
}

# FrankenPHP release of the frankenphp flavor, whose upstream image dunglas/frankenphp:<version>-php<PHP>-trixie is the
# base of its extension stages; also the default of the Dockerfile's FRANKENPHP_VERSION argument, keep both the same.
# Dependabot does not track it.
variable "FRANKENPHP_VERSION" {
  default = "1.14.1"
}

# Supported PHP versions. "base" is the tag prefix of the upstream php image; a version whose "base" differs from
# "version" (a release candidate) is experimental and is excluded from the "default" group. "args" holds optional
# per-version build arguments, such as extension lists that differ from the Dockerfile defaults.
variable "PHP" {
  default = [
    { version = "8.3", base = "8.3", args = {} },
    { version = "8.4", base = "8.4", args = {} },
    { version = "8.5", base = "8.5", args = {} },
    # The Dockerfile lists with these changes (php-extension-installer 2.13.4 on PHP 8.6.0):
    # - mbstring added: php:8.6 no longer compiles it in.
    # - Left out until a PECL release builds on PHP 8.6 (latest release and upstream issue given): apcu 5.1.28
    #   (krakjoe/apcu#634), imagick 3.8.1 (Imagick/imagick#804), redis 6.3.0 (phpredis/phpredis#3002), memcached
    #   3.4.0 (php-memcached-dev/php-memcached#586), yaml 2.3.0 (php/pecl-file_formats-yaml#111), pdo_oci 1.2.0
    #   (php/pecl-database-pdo_oci#50), sqlsrv and pdo_sqlsrv 5.13.3 (5.14.0, which adds PHP 8.6, is not on PECL),
    #   and xdebug 3.5.3, which requires PHP 8.5 or older.
    {
      version = "8.6",
      base    = "8.6",
      args = {
        PHP_EXTENSIONS_PROD = "@composer bcmath gd intl mbstring opcache pcntl pdo_mysql pdo_pgsql zip"
        PHP_EXTENSIONS_DEV  = "mongodb soap"
        PHP_EXTENSIONS_FULL = "oci8 tidy"
      }
    },
  ]
}

# Image variants, from smallest to largest.
variable "VARIANTS" {
  default = ["prod", "dev", "full"]
}

# Image repository of a flavor.
function "repository" {
  params = [flavor]
  result = flavor == "apache" && IMAGE != "" ? IMAGE : "${NAMESPACE}/${flavor}"
}

# Target name suffix of a PHP version and variant, such as 8-5-prod.
function "slug" {
  params = [php, variant]
  result = "${replace(php.version, ".", "-")}-${variant}"
}

# Build arguments of a PHP version and variant.
function "build_args" {
  params = [php, variant]
  result = merge(
    {
      BUILD_TYPE   = variant
      PHP_VERSION  = php.version
      PHP_BASE_TAG = php.base
    },
    php.args,
  )
}

# Build arguments of a flavor beyond those of its PHP version and variant: the RoadRunner release of road-runner, the
# FrankenPHP release of frankenphp.
function "flavor_args" {
  params = [flavor]
  result = merge(
    flavor == "road-runner" ? { ROADRUNNER_VERSION = ROADRUNNER_VERSION } : {},
    flavor == "frankenphp" ? { FRANKENPHP_VERSION = FRANKENPHP_VERSION } : {},
  )
}

# Tags of an image: rolling, frozen when VERSION is set, and "latest" for the prod variant of LATEST_PHP.
function "image_tags" {
  params = [flavor, php, variant]
  result = concat(
    ["${repository(flavor)}:${php.version}-debian-${variant}"],
    VERSION != "" ? ["${repository(flavor)}:${php.version}-debian-${variant}-v${VERSION}"] : [],
    php.version == LATEST_PHP && variant == "prod" ? ["${repository(flavor)}:latest"] : [],
  )
}

# Output of an image pushed by digest only, into the repository of its flavor, with the file times of every layer
# rewritten to SOURCE_DATE_EPOCH where they are newer.
function "digest_output" {
  params = [flavor]
  result = [join(",", [
    "type=image,name=${repository(flavor)},push-by-digest=true,name-canonical=true,push=true",
    "rewrite-timestamp=true",
  ])]
}

# Build settings shared by every target.
target "_common" {
  context    = "."
  dockerfile = "src/Dockerfile"
  args = {
    SOURCE_DATE_EPOCH = SOURCE_DATE_EPOCH
  }
  labels = {
    for key, value in {
      "org.opencontainers.image.created"  = CREATED
      "org.opencontainers.image.revision" = REVISION
      "org.opencontainers.image.version"  = RELEASE != "" ? RELEASE : (VERSION != "" ? VERSION : "dev")
    } : key => value if value != ""
  }
}

# Tagged images.
target "image" {
  inherits = ["_common"]
  name     = "image-${flavor}-${slug(php, variant)}"
  matrix = {
    flavor  = FLAVORS
    php     = PHP
    variant = VARIANTS
  }
  target = flavor
  args   = merge(build_args(php, variant), flavor_args(flavor))
  tags   = image_tags(flavor, php, variant)
}

# Per-architecture images pushed by digest, merged into a manifest list by CI.
target "digest" {
  inherits = ["_common"]
  name     = "digest-${flavor}-${slug(php, variant)}"
  matrix = {
    flavor  = FLAVORS
    php     = PHP
    variant = VARIANTS
  }
  target = flavor
  args   = merge(build_args(php, variant), flavor_args(flavor))
  output = digest_output(flavor)
}

# The apache targets under the names of the releases before the flavors (image-8-5-prod, digest-8-5-prod), so that the
# documented commands keep working: the same build, tags and output as image-apache-* and digest-apache-*.
target "image-earlier-names" {
  inherits = ["_common"]
  name     = "image-${slug(php, variant)}"
  matrix = {
    php     = PHP
    variant = VARIANTS
  }
  target = "apache"
  args   = build_args(php, variant)
  tags   = image_tags("apache", php, variant)
}

target "digest-earlier-names" {
  inherits = ["_common"]
  name     = "digest-${slug(php, variant)}"
  matrix = {
    php     = PHP
    variant = VARIANTS
  }
  target = "apache"
  args   = build_args(php, variant)
  output = digest_output("apache")
}

# Stable images of every flavor; experimental versions are built by naming their targets explicitly.
group "default" {
  targets = flatten([
    for flavor in FLAVORS : [
      for php in PHP : [
        for variant in VARIANTS : "image-${flavor}-${slug(php, variant)}"
      ] if php.base == php.version
    ]
  ])
}
