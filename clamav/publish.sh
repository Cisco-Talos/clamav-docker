#!/bin/sh
# Run from the source checkout after the release job authenticates to its registries.
set -eu

distro=$1
version=$2
feature=$3
base_image=$4
image_repo=$5
legacy_repo=$6
ecr_repo=$7
moving_aliases=$8
: "${image_repo:?An image repository is required}"
export_repositories="$image_repo${ecr_repo:+,$ecr_repo}"
script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
native_platform=$(docker version --format '{{.Server.Os}}/{{.Server.Arch}}')
export DOCKER_DEFAULT_PLATFORM="$native_platform"
platforms=$native_platform
if [ "$distro" = debian ]; then
    platforms=linux/amd64,linux/arm64,linux/ppc64le
fi

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

build_candidate() {
    name=$1
    shift
    docker buildx build --platform "$platforms" \
        --sbom=true --provenance "mode=max,builder-id=${BUILD_URL}" \
        --annotation "org.opencontainers.image.base.name=$base_image" \
        --annotation "org.cisco.clamav.image.build-number=$BUILD_NUMBER" \
        --annotation "org.opencontainers.image.url=$CLAMAV_SOURCE_URL" \
        --annotation "org.opencontainers.image.source=$CLAMAV_SOURCE_URL" \
        --annotation "org.opencontainers.image.version=$version" \
        --annotation "org.opencontainers.image.ref.name=$CLAMAV_SOURCE_REF" \
        --annotation "org.opencontainers.image.created=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        --output "type=image,\"name=$export_repositories\",push=true,push-by-digest=true" \
        --metadata-file "$scratch/$name.json" "$@" .
}

digest() {
    jq -er '."containerimage.digest" | select(test("^sha256:[0-9a-f]{64}$"))' "$scratch/$1.json"
}

build_pair() {
    runtime=$1
    require_database=$2
    shift 2
    build_candidate "$runtime-base" "$@" --target "runtime-$runtime" --build-arg "BASE_IMAGE=$base_image"
    # Download current signatures even when the base image digest has not changed.
    build_candidate "$runtime-preloaded" --no-cache -f Dockerfile.add-db \
        --build-arg "BASE_IMAGE=$image_repo@$(digest "$runtime-base")" \
        --build-arg "REQUIRE_DATABASE=$require_database"
}

validate_pair() {
    runtime=$1
    expected_user=$2
    for form in base preloaded; do
        image_digest=$(digest "$runtime-$form")
        image="$image_repo@$image_digest"
        set -- "$image"
        if [ -n "$ecr_repo" ]; then set -- "$@" "$ecr_repo@$image_digest"; fi
        CLAMAV_EXPECT_UID="$expected_user" \
            "$script_dir/tests/registry.sh" "$platforms" "$@"
        docker pull --platform "$native_platform" "$image"
        [ "$(docker run --rm --network none --entrypoint id "$image" -u)" = "$expected_user" ]
        docker run --rm --network none --entrypoint sh "$image" -ec '
            . /etc/os-release
            test "$ID" = "$1"
            for database in main daily; do
                if [ "$2" = base ]; then
                    test ! -e "/var/lib/clamav/$database.cvd"
                    test ! -e "/var/lib/clamav/$database.cld"
                else
                    test -s "/var/lib/clamav/$database.cvd" || test -s "/var/lib/clamav/$database.cld"
                fi
            done
        ' sh "$distro" "$form"
    done
}

promote() (
    source_digest=$1
    source_repo=$2
    shift 2
    # Staging jobs can omit the mirror repository.
    if [ -z "$source_repo" ]; then return 0; fi
    # Every destination is a single tag argument. Keep the validated image index and attestations.
    for tag do
        docker buildx imagetools create --tag "$tag" "$source_repo@$source_digest"
    done
    "$script_dir/tests/registry.sh" "$platforms" "$source_repo@$source_digest" "$@"
)

if [ "$version" = unstable ]; then
    build_pair unprivileged true --no-cache
    validate_pair unprivileged 1000
    "$script_dir/tests/runtime.sh" "$image_repo@$(digest unprivileged-base)" \
        "$image_repo@$(digest unprivileged-preloaded)"

    for form in base preloaded; do
        image_digest=$(digest "unprivileged-$form")
        tag=unstable
        if [ "$form" = base ]; then tag=unstable_base; fi
        if [ "$distro" = debian ]; then
            for repo in "$image_repo" ${legacy_repo:+"$legacy_repo"}; do
                promote "$image_digest" "$image_repo" "$repo:$tag" "$repo:$tag-debian" \
                    "$repo:$tag-$CLAMAV_DEBIAN_ALIAS"
            done
            promote "$image_digest" "$ecr_repo" "$ecr_repo:$tag" "$ecr_repo:$tag-debian" \
                "$ecr_repo:$tag-$CLAMAV_DEBIAN_ALIAS"
        else
            promote "$image_digest" "$image_repo" "$image_repo:$tag-alpine"
            promote "$image_digest" "$ecr_repo" "$ecr_repo:$tag-alpine"
        fi
    done
    exit 0
fi

build_pair rootful false --no-cache
validate_pair rootful 0
if [ "$distro" = debian ]; then
    # Reuse the builder and runtime-common stages from the fresh rootful build.
    build_pair unprivileged true --no-cache-filter runtime-unprivileged
    validate_pair unprivileged 1000
    "$script_dir/tests/runtime.sh" "$image_repo@$(digest unprivileged-base)" \
        "$image_repo@$(digest unprivileged-preloaded)" "$image_repo@$(digest rootful-base)" \
        "$image_repo@$(digest rootful-preloaded)"
fi

for form in base preloaded; do
    suffix=
    if [ "$form" = base ]; then suffix=_base; fi
    image_digest=$(digest "rootful-$form")
    if [ "$distro" = debian ]; then
        set -- "$legacy_repo:$version$suffix" "$legacy_repo:$feature$suffix" \
            "$image_repo:$version$suffix-debian" "$image_repo:$feature$suffix-debian" \
            "$image_repo:$version$suffix-$CLAMAV_DEBIAN_ALIAS" "$image_repo:$feature$suffix-$CLAMAV_DEBIAN_ALIAS"
        if [ "$moving_aliases" = true ]; then
            for alias in stable latest; do
                set -- "$@" "$legacy_repo:$alias$suffix" "$image_repo:$alias$suffix-debian" \
                    "$image_repo:$alias$suffix-$CLAMAV_DEBIAN_ALIAS"
            done
        fi
        promote "$image_digest" "$image_repo" "$@"
        set -- "$ecr_repo:$version$suffix-debian" "$ecr_repo:$feature$suffix-debian" \
            "$ecr_repo:$version$suffix-$CLAMAV_DEBIAN_ALIAS" "$ecr_repo:$feature$suffix-$CLAMAV_DEBIAN_ALIAS"
        if [ "$moving_aliases" = true ]; then
            for alias in stable latest; do
                set -- "$@" "$ecr_repo:$alias$suffix-debian" "$ecr_repo:$alias$suffix-$CLAMAV_DEBIAN_ALIAS"
            done
        fi
        promote "$image_digest" "$ecr_repo" "$@"

        image_digest=$(digest "unprivileged-$form")
        promote "$image_digest" "$image_repo" "$image_repo:$version$suffix-debian-unprivileged" \
            "$image_repo:$feature$suffix-debian-unprivileged"
        promote "$image_digest" "$ecr_repo" "$ecr_repo:$version$suffix-debian-unprivileged" \
            "$ecr_repo:$feature$suffix-debian-unprivileged"
    else
        for repo in "$image_repo" "$ecr_repo"; do
            set -- "$repo:$version$suffix" "$repo:$feature$suffix" \
                "$repo:$version$suffix-alpine" "$repo:$feature$suffix-alpine"
            if [ "$moving_aliases" = true ]; then
                for alias in stable latest; do
                    set -- "$@" "$repo:$alias$suffix" "$repo:$alias$suffix-alpine"
                done
            fi
            promote "$image_digest" "$repo" "$@"
        done
    fi
done
