# Validate ClamAV container variants

Run the runtime checks on a Linux container host for each release and distro.
For 1.4 and 1.5, pass all four local or staging image references. For unstable,
pass the two unprivileged image references. The test uses the preloaded image's
database files to serve updates from a temporary private mirror.

```sh
clamav/tests/runtime.sh \
  clamav:1.5.5-unprivileged_base clamav:1.5.5-unprivileged \
  clamav:1.5.5_base clamav:1.5.5
```

Set `CONTAINER_ENGINE=podman` for Podman. The bind-mount test needs a host
filesystem accessible to the container engine and support for setting numeric
ownership on the test directory. Set `MIRROR_IMAGE` to select a BusyBox image
with `httpd` when using a local mirror or an offline environment.

The runtime suite checks the shell examples on startup. To run that check
on its own, use `sh clamav/tests/readme-examples.sh`.

Run the registry check after a staging publication. Each invocation takes one
group of tags that should refer to the same image. Run it for each combination
of distro, runtime, and database preload state. Include the moving aliases only
with the tag group they are meant to follow.

```sh
clamav/tests/registry.sh linux/amd64,linux/arm64,linux/ppc64le \
  staging.example/clamav-debian:1.5.5-unprivileged \
  staging.example/clamav-debian:1.5-unprivileged \
  staging.example/clamav:1.5.5-unprivileged-debian \
  mirror.example/clamav:1.5.5-unprivileged-debian
```

### Release SBOMs

Enable `GENERATE_SBOM` on the staging Jenkins job once the ClamAV revision
supports `ENABLE_SBOM`. The build agent needs Python 3.9 or newer and ORAS 1.5
with access to the Docker credential configuration. The job combines the
BuildKit inventory of each runtime image with the ClamAV build SBOM, attaches
the resulting SPDX document to the immutable platform digest, and checks that
the registry exposes the attachment. The Alpine jobs also include the
source-built libxml2 copied into their images.

The archived `release-sbom` directory contains an SPDX document and a digest
record for each variant and platform. Use that record to confirm that the
expected SBOM is discoverable in each staging repository before release.
