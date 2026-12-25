# Tags, labels and image verification

Which tags exist and how long each lasts, how to check that an image was published by this repository, and the labels
every image carries.

## Tags

Images are published for `linux/amd64` and `linux/arm64` to one package per flavor, `ghcr.io/yii2-extensions/apache`,
`ghcr.io/yii2-extensions/fpm`, `ghcr.io/yii2-extensions/cli`, `ghcr.io/yii2-extensions/road-runner`,
`ghcr.io/yii2-extensions/frankenphp` and `ghcr.io/yii2-extensions/rapira`, with the same tags in each, except that
`rapira` has none for PHP 8.3.

| Tag                                 | Example                  | Lifecycle                                                                                   |
| ----------------------------------- | ------------------------ | ------------------------------------------------------------------------------------------- |
| `<php>-debian-<variant>`            | `8.5-debian-prod`        | Rolling: rebuilt weekly from the latest release to pick up PHP and Debian security patches. |
| `<php>-debian-<variant>-v<version>` | `8.5-debian-prod-v2.0.0` | Frozen at release time.                                                                     |
| `latest`                            | `latest`                 | Rolling: the `prod` variant of PHP 8.5.                                                     |

The `fpm` and `cli` packages start with v2.6.0; their frozen tags exist from that release on. PHP 8.6 tags exist from
v2.7.0. The `road-runner` package starts with v2.8.0, the `frankenphp` package with v2.10.0, the `rapira` package with
v3.4.0.

- PHP versions: `8.3` (not in `rapira`), `8.4`, `8.5`, `8.6`. The PHP 8.6 images are thread-safe (ZTS), as upstream
  builds every PHP 8.6 image, and have fewer extensions (see [Variants](php.md#variants)); PHP 8.3 to 8.5 are not
  thread-safe (NTS), except in the `frankenphp` and `rapira` flavors, which are thread-safe in every version.
- Variants: `prod`, `dev`.

Rolling tags move when the release workflow rebuilds them; an existing container does not update itself. Pull the
selected tag and recreate your container to use a newer image. Use a frozen release tag, or pin the registry digest of a
frozen tag, when you need a fixed image: once the [registry cleanup](testing.md#registry-cleanup) is switched on, a
digest that no tag points to any more is removed when it is more than 14 days old. Verify availability before changing
versions:

```bash
docker buildx imagetools inspect ghcr.io/yii2-extensions/apache:8.5-debian-dev-v2.0.0
```

The release workflow publishes stable versions only. Locally generated Bake tags are not evidence that those images
exist in the registry.

Image layers are reproducible: two builds of the same sources from the same upstream images, Debian packages and
extension releases give the same layers, so a rebuild whose content did not change uploads no layer again, and pulling a
rolling tag after it moved downloads only the layers whose content changed (an update of a Debian package, of PHP or of
an extension changes the root filesystem layer, which holds them all). For that, every file time in an image that is
newer than a fixed date, `SOURCE_DATE_EPOCH` in `docker-bake.hcl` (2026-12-11), is set to that date, and the image's own
creation time (`docker image inspect --format '{{.Created}}'`) is that date as well; the time of the build is the
`org.opencontainers.image.created` label.

Frozen tags are kept for ever, with everything they reference; their signatures are kept in the `signatures` package. A
weekly [registry cleanup](testing.md#registry-cleanup) lists, and once the maintainers switch deletion on removes, every
image version that no tag reaches and that is more than 14 days old, such as the digests a rolling tag left behind. To
pin a digest for longer, pin the digest of a frozen tag.

## Verify an image

The release workflow signs every manifest list it publishes with
[cosign](https://docs.sigstore.dev/cosign/system_config/installation/) keyless signing, and every platform image carries
an SPDX SBOM and a SLSA provenance attestation, in every package. The signatures live in a package of their own,
`ghcr.io/yii2-extensions/signatures`, so that each image package lists image tags only; `COSIGN_REPOSITORY` tells cosign
to look there. Frozen tags are signed from v2.7.0; those of v2.6.0 carry the attestations only, and those of v2.5.0 and
earlier releases neither. The weekly rebuild signs the rolling tags. Resolve the tag to a digest, verify that digest,
then use it (set `image` to the package of your flavor):

```bash
image=ghcr.io/yii2-extensions/apache
digest="$(docker buildx imagetools inspect "$image:8.5-debian-prod" --format '{{.Manifest.Digest}}')"

COSIGN_REPOSITORY=ghcr.io/yii2-extensions/signatures cosign verify "$image@$digest" \
    --certificate-oidc-issuer https://token.actions.githubusercontent.com \
    --certificate-identity-regexp '^https://github\.com/yii2-extensions/docker-images/\.github/workflows/release\.yml@refs/(heads/main|tags/v[0-9]+\.[0-9]+\.[0-9]+)$'

docker buildx imagetools inspect "$image@$digest" --format '{{json .Provenance}}'
docker buildx imagetools inspect "$image@$digest" --format '{{json (index .SBOM "linux/amd64").SPDX}}'
```

The signature covers the manifest list, which names each platform image and its attestations by digest, so
`docker pull "$image@$digest"` gets the verified image. The provenance of each platform records the source commit
(`runDetails.metadata.buildkit_metadata.vcs`), the build arguments and the base image digests.

## Image labels

The images carry these labels, readable with `docker image inspect --format '{{json .Config.Labels}}' IMAGE`:

| Label                                                              | Value                                                                                     |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------- |
| `org.opencontainers.image.title`, `description`, `documentation`   | Name of the flavor, PHP version and variant, link to the README.                          |
| `org.opencontainers.image.source`, `licenses`, `vendor`, `authors` | This repository, `BSD-3-Clause`, `yii2-extensions`.                                       |
| `org.opencontainers.image.version`                                 | Release the image was built from (`X.Y.Z`), also on weekly rebuilds; `dev` otherwise.     |
| `org.opencontainers.image.created`, `revision`                     | Build time and source commit, on every image built by CI.                                 |
| `org.opencontainers.image.base.name`                               | Upstream image the build starts from, such as `php:8.5-fpm-trixie`.                       |
| `io.github.yii2-extensions.flavor`                                 | `apache`, `fpm`, `cli`, `road-runner`, `frankenphp` or `rapira`.                          |
| `io.github.yii2-extensions.php.version`, `build.type`              | PHP version (`8.5`) and variant (`prod`, `dev`).                                          |
| `io.github.yii2-extensions.php.release`                            | Exact PHP release, such as `8.5.14`, on every image built by CI; empty otherwise.         |
| `io.github.yii2-extensions.php.thread-safety`                      | `zts` for PHP 8.6 and for every `frankenphp` and `rapira` image, `nts` otherwise.         |
| `io.github.yii2-extensions.debian.version`                         | `trixie`.                                                                                 |
| `io.github.yii2-extensions.apache.version`                         | `2.4`, in the `apache` flavor only.                                                       |
| `io.github.yii2-extensions.roadrunner.version`                     | RoadRunner release of the `rr` binary, such as `3.5.0`, in the `road-runner` flavor only. |
| `io.github.yii2-extensions.frankenphp.version`                     | FrankenPHP release, such as `1.14.2`, in the `frankenphp` flavor only.                    |
| `io.github.yii2-extensions.rapira.version`                         | Rapira release, such as `0.12.0`, in the `rapira` flavor only.                            |

In the `apache` flavor, the labels `php.version`, `build.type`, `apache.version`, `debian.version` and `maintainer`,
without a namespace, keep their values for compatibility; a future major release may remove them, so read the
`io.github.yii2-extensions.*` keys instead. The other flavors carry the namespaced keys only; the `base.name` of the
`frankenphp` flavor is the upstream FrankenPHP image, such as `dunglas/frankenphp:1.14.2-php8.5-trixie`, and that of the
`rapira` flavor the upstream Rapira image, such as `ghcr.io/rapira-rs/rapira:0.12.0-php8.5-trixie`. Images of v2.5.0 and
earlier lack the `io.github.yii2-extensions.*` keys, and their rolling tags lack `version`; images built before the
flavors lack `io.github.yii2-extensions.flavor` and are all `apache` images. The digest of the base image is recorded in
the provenance attestation rather than in a label. The image's own creation time
(`docker image inspect --format '{{.Created}}'`) is a fixed date (see [Tags](#tags)); the `created` label is the time of
the build.

[Back to documentation](../README.md#documentation)
