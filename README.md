# ClamAV Docker Repository

[`clamav/clamav`](https://hub.docker.com/r/clamav/clamav/tags) is the canonical
ClamAV image repository. Docker Hub pulls keep the repository name in the image
reference. Update deployment manifests, Compose files and pull commands
explicitly when moving from the deprecated
[`clamav/clamav-debian`](https://hub.docker.com/r/clamav/clamav-debian/tags)
repository. Its existing ClamAV 1.4 and 1.5 tags remain supported.

| Image selection | With signatures | Database-free base |
| --- | --- | --- |
| Debian development build, unprivileged | `clamav/clamav:unstable` | `clamav/clamav:unstable_base` |
| Alpine development build, unprivileged | `clamav/clamav:unstable-alpine` | `clamav/clamav:unstable_base-alpine` |
| Debian 1.4 or 1.5 preview, unprivileged | `clamav/clamav:<version>-debian-unprivileged` | `clamav/clamav:<version>_base-debian-unprivileged` |
| Debian 1.4 or 1.5, rootful | `clamav/clamav:<version>-debian` | `clamav/clamav:<version>_base-debian` |
| Alpine 1.4 or 1.5, rootful | `clamav/clamav:<version>-alpine` | `clamav/clamav:<version>_base-alpine` |

Use either a feature version such as `1.5` or a published patch version such as
`1.5.5`. Existing unqualified 1.4 and 1.5 tags on `clamav/clamav` still select
rootful Alpine images. The matching public ECR tags use the repository
`public.ecr.aws/cisco/clamav/clamav`. Debian development and preview images
support Linux on `amd64`, `arm64` and `ppc64le`.

For example, migrate an existing `clamav/clamav-debian:1.5` reference to
`clamav/clamav:1.5-debian` to retain rootful startup. Use
`clamav/clamav:1.5-debian-unprivileged` to opt into the preview. Unprivileged
images start as numeric UID:GID `1000:1000` and leave mounted ownership to the
operator. Prefer a new named database volume. Give that identity write access
to bind mounts and existing volumes before starting the image. Follow the
[volume migration instructions](./clamav/README-debian.md#persisting-state-with-a-non-root-image)
for root-owned data. The container's non-root user works with both standard
and rootless container engines.

See the [Debian guide](./clamav/README-debian.md) and
[Alpine guide](./clamav/README-alpine.md) for usage and configuration.

The [ClamAV bytecode compiler image](https://hub.docker.com/r/clamav/clambc-compiler/tags)
runs on Ubuntu. See the [compiler guide](./clamav-bytecode-compiler/README.md)
for building bytecode signatures.
