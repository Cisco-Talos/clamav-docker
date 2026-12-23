#!/bin/sh
# Check one equivalent tag group after publication to staging registries.
# Requires Docker Buildx and jq.
set -eu

if [ "$#" -lt 2 ]; then
    echo "Usage: $0 PLATFORM[,PLATFORM...] TAG [ALIAS_OR_MIRROR ...]" >&2
    exit 2
fi

expected_platforms=$(printf '%s\n' "$1" | tr ',' '\n' | LC_ALL=C sort)
shift

reference_digests=
for image do
    manifest=$(docker buildx imagetools inspect --raw "$image")
    platforms=$(printf '%s\n' "$manifest" | jq -er '
        .manifests[]
        | select(.platform.os != "unknown")
        | "\(.platform.os)/\(.platform.architecture)"
    ' | LC_ALL=C sort)
    if [ "$platforms" != "$expected_platforms" ]; then
        printf 'Unexpected platforms for %s\n%s\n' "$image" "$platforms" >&2
        exit 1
    fi

    platform_digests=$(printf '%s\n' "$manifest" | jq -er '
        .manifests[] | select(.platform.os != "unknown")
        | "\(.platform.os)/\(.platform.architecture) \(.digest)"
    ' | LC_ALL=C sort)
    if [ -z "$reference_digests" ]; then reference_digests=$platform_digests; fi
    [ "$platform_digests" = "$reference_digests" ] || {
        echo "Platform digests for $image differ from the reference tag" >&2
        exit 1
    }

    case "$image" in
        *@*) repository=${image%@*} ;;
        *) repository=${image%:*} ;;
    esac
    digests=$(printf '%s\n' "$platform_digests" | cut -d ' ' -f 2)
    for digest in $digests; do
        if [ -n "${CLAMAV_EXPECT_UID:-}" ]; then
            image_config=$(docker buildx imagetools inspect --format '{{json .Image}}' "$repository@$digest")
            user=$(printf '%s\n' "$image_config" | jq -er '.config | objects | .User // ""')
            case "$CLAMAV_EXPECT_UID:$user" in
                0:|0:root|0:0|0:0:0|1000:1000:1000) ;;
                *)
                    echo "Unexpected image user '$user' for $repository@$digest" >&2
                    exit 1
                    ;;
            esac
        fi
        attestations=$(printf '%s\n' "$manifest" | jq -er --arg digest "$digest" '
            .manifests[]
            | select(.annotations."vnd.docker.reference.type" == "attestation-manifest")
            | select(.annotations."vnd.docker.reference.digest" == $digest)
            | .digest
        ')
        predicates=$(
            for attestation in $attestations; do
                docker buildx imagetools inspect --raw "$repository@$attestation" | jq -er '
                    .layers[] | .annotations."in-toto.io/predicate-type" // empty
                '
            done
        )
        printf '%s\n' "$predicates" | grep -qx 'https://spdx.dev/Document'
        printf '%s\n' "$predicates" | grep -q '^https://slsa.dev/provenance/'
    done
    echo "Verified platforms and attestations for $image"
done
