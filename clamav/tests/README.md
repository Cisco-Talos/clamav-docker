# Validate ClamAV container variants

The credentialed release jobs upload candidate images by digest to the image
repositories. They validate and promote those same image index digests, and
only the promotion step creates release tags. A failed check stops promotion.
The release agents need Docker with Buildx, `jq` and registry access. They must
be able to run Linux containers and create volumes, bind mounts and private
networks.

The registry check compares every platform and its digest, and requires an SBOM
and provenance attestation for each platform. The release job also starts each
candidate on the agent's native architecture and checks its distribution and
user identity. In the Debian development job this validates the images that
will own `unstable` and `unstable_base` on Docker Hub and public ECR. The Alpine
development job promotes only `unstable-alpine` and `unstable_base-alpine`.

The runtime suite runs on both development image pairs and the maintained
Debian preview pairs. It covers final user identity, database bootstrap and
cached startup, scanning, volume ownership and migration, config overrides,
FreshClam notifications, restricted-container operation and custom-command
health. For maintained Debian releases it also checks the rootful images.
The release repositories' retention policy should allow untagged image
manifests to remain available until validation and promotion finish.

For a maintained Debian test run, select `PUBLISH_DESTINATION=staging` in
Jenkins. This is the default. The job uploads candidates and promotes
distro-qualified and preview tags in `clamav/clamav-stage`. The legacy rootful
tags go to `clamav/clamav-stage-debian`. Staging runs skip ECR.
Select `production` to publish to the official Docker Hub and ECR repositories.

The Debian unstable job also defaults to `PUBLISH_DESTINATION=staging`. It
promotes the same validated images and tags to both `clamav/clamav-stage` and
`clamav/clamav-stage-debian`. Select `production` to publish to `clamav/clamav`
and public ECR.

The maintained Debian jobs compile ClamAV with `--no-cache` in the rootful
base build. The preview base build reuses the shared compiler and runtime
layers and refreshes its own runtime stage. Both preloaded builds use
`--no-cache` to fetch current signatures.

Run the same runtime checks manually on a Linux container host with the
candidate images pulled locally. For 1.4 and 1.5, pass the preview pair
followed by the rootful pair. For unstable, pass only the unprivileged pair.

```sh
clamav/tests/runtime.sh \
  clamav/clamav-stage:1.5.5_base-debian-unprivileged clamav/clamav-stage:1.5.5-debian-unprivileged \
  clamav/clamav-stage-debian:1.5.5_base clamav/clamav-stage-debian:1.5.5
```

Set `CONTAINER_ENGINE=podman` for Podman. The bind-mount test needs a host
filesystem accessible to the container engine and support for setting numeric
ownership on the test directory. Set `MIRROR_IMAGE` to select a BusyBox image
with `httpd` when using a local mirror or an offline environment.

The runtime suite checks the shell examples on startup. To run that check on
its own, use `sh clamav/tests/readme-examples.sh`.

For a manual registry check, pass one equivalent tag group at a time. Compare
preloaded images and database-free base images in separate invocations.

```sh
clamav/tests/registry.sh linux/amd64,linux/arm64,linux/ppc64le \
  clamav/clamav:1.5.5-debian-unprivileged \
  clamav/clamav:1.5-debian-unprivileged \
  public.ecr.aws/cisco/clamav/clamav:1.5.5-debian-unprivileged
```
