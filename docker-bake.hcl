#==============================================================================
# Yii2 Docker - Build definition for docker buildx bake
#
# Every flavor (FLAVORS) is its own image repository, NAMESPACE/<flavor>, built from the Dockerfile target of the same
# name for every PHP version it supports and variant (dot replaced by dash):
#   image-<flavor>-<php>-<variant>   tagged image
#   digest-<flavor>-<php>-<variant>  untagged image pushed by digest (CI manifest merge)
#
# Examples:
#   docker buildx bake                                  # every stable image of every flavor
#   docker buildx bake image-fpm-8-5-prod --load        # one image into the local store
#   docker buildx bake --print image                    # every image-<flavor>-* target as JSON
#==============================================================================

# Registry and owner of the image repositories; each flavor is the repository <NAMESPACE>/<flavor>.
variable "NAMESPACE" {
  default = "ghcr.io/yii2-extensions"
}

# Repository of the apache images when set, instead of <NAMESPACE>/apache: the variable that named the one image
# repository before the flavors, still read by the CI scripts (IMAGE=... docker buildx bake image-apache-8-5-prod).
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
# command line, RoadRunner, FrankenPHP, and Rapira. Their titles, descriptions and io.github.yii2-extensions.flavor
# labels live in the Dockerfile.
variable "FLAVORS" {
  default = ["apache", "fpm", "cli", "road-runner", "frankenphp", "rapira"]
}

# Flavors not built for a PHP version, as "<flavor>-<version>": Rapira publishes no image for PHP 8.3.
variable "UNSUPPORTED" {
  default = ["rapira-8.3"]
}

# RoadRunner release copied into the road-runner flavor (ghcr.io/roadrunner-server/roadrunner:<version>); also the
# default of the Dockerfile's ROADRUNNER_VERSION argument, keep both the same. Dependabot does not track it.
variable "ROADRUNNER_VERSION" {
  default = "3.5.0"
}

# FrankenPHP release of the frankenphp flavor, whose upstream image dunglas/frankenphp:<version>-php<PHP>-trixie is the
# base of its extension stages; also the default of the Dockerfile's FRANKENPHP_VERSION argument, keep both the same.
# Dependabot does not track it.
variable "FRANKENPHP_VERSION" {
  default = "1.14.2"
}

# Rapira release of the rapira flavor, whose upstream image ghcr.io/rapira-rs/rapira:<version>-php<PHP>-trixie is the
# base of its extension stages; also the default of the Dockerfile's RAPIRA_VERSION argument, keep both the same.
# Dependabot does not track it.
variable "RAPIRA_VERSION" {
  default = "0.12.0"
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
    #   (krakjoe/apcu#634), imagick 3.8.1 (Imagick/imagick#804), redis 6.3.0 (phpredis/phpredis#3002), and xdebug
    #   3.5.3, which requires PHP 8.5 or older; dev therefore adds no extension.
    {
      version = "8.6",
      base    = "8.6",
      args = {
        PHP_EXTENSIONS     = "@composer bcmath gd intl mbstring opcache pcntl pdo_mysql pdo_pgsql sockets zip"
        PHP_EXTENSIONS_DEV = ""
        # Upstream builds every PHP 8.6 image thread-safe; the label php.thread-safety says so.
        PHP_THREAD_SAFETY = "zts"
      }
    },
  ]
}

# Image variants: prod, and dev with Xdebug, Node.js and the development PHP settings.
variable "VARIANTS" {
  default = ["prod", "dev"]
}

# Image repository of a flavor.
function "repository" {
  params = [flavor]
  result = flavor == "apache" && IMAGE != "" ? IMAGE : "${NAMESPACE}/${flavor}"
}

# Whether a flavor is built for a PHP version.
function "supports" {
  params = [flavor, php]
  result = !contains(UNSUPPORTED, "${flavor}-${php.version}")
}

# Target name suffix of a PHP version and variant, such as 8-5-prod.
function "slug" {
  params = [php, variant]
  result = "${replace(php.version, ".", "-")}-${variant}"
}

# Build arguments of an image: those of its PHP version and variant, the RoadRunner release of road-runner, and the
# FrankenPHP or Rapira release of frankenphp and rapira with the upstream image their extension stages start from.
function "build_args" {
  params = [flavor, php, variant]
  result = merge(
    {
      BUILD_TYPE   = variant
      PHP_VERSION  = php.version
      PHP_BASE_TAG = php.base
    },
    php.args,
    flavor == "road-runner" ? { ROADRUNNER_VERSION = ROADRUNNER_VERSION } : {},
    flavor == "frankenphp" ? { FRANKENPHP_VERSION = FRANKENPHP_VERSION, PHP_UPSTREAM = "frankenphp" } : {},
    flavor == "rapira" ? { RAPIRA_VERSION = RAPIRA_VERSION, PHP_UPSTREAM = "rapira" } : {},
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
  name     = "image-${build.flavor}-${slug(build.php, variant)}"
  matrix = {
    build = flatten([
      for flavor in FLAVORS : [for php in PHP : { flavor = flavor, php = php } if supports(flavor, php)]
    ])
    variant = VARIANTS
  }
  target = build.flavor
  args   = build_args(build.flavor, build.php, variant)
  tags   = image_tags(build.flavor, build.php, variant)
}

# Per-architecture images pushed by digest, merged into a manifest list by CI.
target "digest" {
  inherits = ["_common"]
  name     = "digest-${build.flavor}-${slug(build.php, variant)}"
  matrix = {
    build = flatten([
      for flavor in FLAVORS : [for php in PHP : { flavor = flavor, php = php } if supports(flavor, php)]
    ])
    variant = VARIANTS
  }
  target = build.flavor
  args   = build_args(build.flavor, build.php, variant)
  output = digest_output(build.flavor)
}

# Stable images of every flavor; experimental versions are built by naming their targets explicitly.
group "default" {
  targets = flatten([
    for flavor in FLAVORS : [
      for php in PHP : [
        for variant in VARIANTS : "image-${flavor}-${slug(php, variant)}"
      ] if php.base == php.version && supports(flavor, php)
    ]
  ])
}
