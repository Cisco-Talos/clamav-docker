#!/bin/sh
# Run once per distro and release with locally built or staged images.
set -eu

if [ "$#" -ne 2 ] && [ "$#" -ne 4 ]; then
    echo "Usage: $0 UNPRIVILEGED_BASE UNPRIVILEGED_PRELOADED [ROOTFUL_BASE ROOTFUL_PRELOADED]" >&2
    exit 2
fi

sh "$(dirname "$0")/readme-examples.sh"

engine=${CONTAINER_ENGINE:-docker}
base=$1
preloaded=$2
mirror_image=${MIRROR_IMAGE:-docker.io/library/busybox:1.37}
timeout=${CLAMAV_TEST_TIMEOUT:-300}
name="clamav-runtime-$$"
scratch=$(mktemp -d)
containers=
mirror=
updater=
volumes=
network_created=false
bind=
host_owner="$(id -u):$(id -g)"

cleanup() {
    for container in $containers $mirror $updater; do
        "$engine" logs "$container" > "$scratch/$container.log" 2>&1 || :
        if [ "$1" -ne 0 ]; then cat "$scratch/$container.log" >&2; fi
        "$engine" rm -f "$container" >/dev/null 2>&1 || :
    done
    for volume in $volumes; do
        "$engine" volume rm "$volume" >/dev/null 2>&1 || :
    done
    if [ "$network_created" = true ]; then
        "$engine" network rm "$name" >/dev/null 2>&1 || :
    fi
    if [ -n "$bind" ]; then
        "$engine" run --rm --user 0:0 --entrypoint chown \
            --mount "$bind" "$base" -R "$host_owner" /var/lib/clamav >/dev/null || :
    fi
    rm -rf "$scratch"
}
trap 'cleanup $?' EXIT

make_volume() {
    "$engine" volume create "$1" >/dev/null
    volumes="$volumes $1"
}

start() {
    container="$name-$1"
    shift
    if [ -n "$containers" ]; then
        echo "Stop $containers before starting $container" >&2
        return 1
    fi
    containers=$container
    "$engine" run -d --name "$container" --health-interval 2s \
        --health-start-period 0s --health-retries 120 "$@" >/dev/null
}

wait_for() {
    attempt=0
    until "$@"; do
        if [ "$attempt" -ge "$timeout" ]; then
            echo "Timed out waiting for $*" >&2
            return 1
        fi
        sleep 1
        attempt=$((attempt + 1))
    done
}

ping_tcp() {
    "$engine" exec "$1" sh -c 'printf "nPING\n" | nc -w 2 127.0.0.1 "$1" | grep -qx PONG' sh "$2" 2>/dev/null
}

healthy() {
    [ "$("$engine" inspect --format '{{.State.Health.Status}}' "$1")" = healthy ]
}

check_process() {
    "$engine" exec "$1" sh -ec '
        for status in /proc/[0-9]*/status; do
            if grep -Eq "^Name:[[:space:]]+$1$" "$status"; then
                grep -Eq "^Uid:[[:space:]]+1000[[:space:]]+1000([[:space:]]|$)" "$status"
                grep -Eq "^Gid:[[:space:]]+1000[[:space:]]+1000([[:space:]]|$)" "$status"
                grep -Eq "^NoNewPrivs:[[:space:]]+1$" "$status"
                grep -Eq "^CapEff:[[:space:]]+0+$" "$status"
                exit
            fi
        done
        exit 1
    ' sh "$2"
}

stop_cleanly() {
    "$engine" stop -t 15 "$container" >/dev/null
    [ "$("$engine" inspect --format '{{.State.ExitCode}}' "$container")" -eq 0 ]
    if [ "${1:-clamd}" = clamd ]; then
        "$engine" cp "$container:/var/log/clamav/clamd.log" "$scratch/stopped.log"
        grep -q -- '--- Stopped at' "$scratch/stopped.log"
    fi
    "$engine" rm "$container" >/dev/null
    containers=
}

notified() {
    "$engine" logs "$1" 2>&1 | grep -qi 'successfully notified'
}

reloaded() {
    "$engine" logs "$1" 2>&1 | grep -qi 'database correctly reloaded'
}

update_failed() {
    "$engine" logs "$1" 2>&1 | grep -qi 'update failed'
}

exited() {
    [ "$("$engine" inspect --format '{{.State.Running}}' "$1")" = false ]
}

for image in "$base" "$preloaded"; do
    [ "$("$engine" image inspect --format '{{.Config.User}}' "$image")" = '1000:1000' ]
    [ "$("$engine" run --rm --network none "$image" id -u)" = 1000 ]
    "$engine" run --rm --network none --entrypoint sh "$image" -ec '
        test ! -e /init
        test -w /var/lib/clamav && test -w /var/log/clamav
        test ! -w /etc/clamav/clamd.conf
    '
done
"$engine" run --rm --entrypoint sh --network none "$base" -ec '
    test ! -e /var/lib/clamav/main.cvd && test ! -e /var/lib/clamav/main.cld
'
"$engine" run --rm --entrypoint sh --network none "$preloaded" -ec '
    test -s /var/lib/clamav/main.cvd || test -s /var/lib/clamav/main.cld
'

echo 'Checking health for an explicit command with no ClamD daemon'
start custom-command --network none --cap-drop ALL --security-opt no-new-privileges "$preloaded" \
    sh -ec 'test "$(id -u)" -eq 1000; trap "exit 0" TERM; while :; do sleep 1; done'
wait_for healthy "$container"
"$engine" exec "$container" test ! -e /run/clamav/clamd.conf
stop_cleanly custom

echo 'Checking cached startup, TCP health, scanning, and restricted service processes'
start cached --network none --cap-drop ALL --security-opt no-new-privileges \
    -e CLAMD_CONF_LocalSocket= -e CLAMD_CONF_TCPSocket=13310 \
    -e FRESHCLAM_CONF_PrivateMirror=http://127.0.0.1:1 \
    -e FRESHCLAM_CONF_MaxAttempts=1 "$preloaded"
wait_for ping_tcp "$container" 13310
wait_for healthy "$container"
check_process "$container" clamd
wait_for check_process "$container" freshclam
wait_for update_failed "$container"
ping_tcp "$container" 13310
"$engine" exec "$container" sh -ec '
    grep -qx "TCPSocket 13310" /run/clamav/clamd.conf
    grep -qx "NotifyClamd /run/clamav/clamd.conf" /run/clamav/freshclam.conf
    grep -qx "PrivateMirror http://127.0.0.1:1" /run/clamav/freshclam.conf
    printf "%s\n" "ClamAV clean scan test" > /tmp/check.txt
    clamdscan --config-file=/run/clamav/clamd.conf /tmp/check.txt
'
stop_cleanly

echo 'Checking startup with only the enabled service config mounted'
mkdir "$scratch/clamd-only" "$scratch/freshclam-only"
"$engine" run --rm --network none --entrypoint cat "$preloaded" /etc/clamav/clamd.conf \
    > "$scratch/clamd-only/clamd.conf"
cat > "$scratch/freshclam-only/freshclam.conf" <<'CONF'
DatabaseOwner clamav
Checks 12
PrivateMirror http://127.0.0.1:1
MaxAttempts 1
NotifyClamd /etc/clamav/mounted-scanner.conf
CONF
chmod 755 "$scratch/clamd-only" "$scratch/freshclam-only"
chmod 644 "$scratch/clamd-only/clamd.conf" "$scratch/freshclam-only/freshclam.conf"

make_volume "$name-clamd-only"
# This signature deliberately matches the startup probe. The database is usable.
"$engine" run --rm --network none --user 0:0 --entrypoint sh \
    --mount "source=$name-clamd-only,target=/var/lib/clamav" "$base" -ec '
        printf "%s\n" "RuntimeProbeTest:0:*:436c616d4156206461746162617365207374617274757020636865636b" \
            > /var/lib/clamav/local.ndb
        chown -R 1000:1000 /var/lib/clamav
    '
start clamd-only --network none --cap-drop ALL --security-opt no-new-privileges \
    --mount "type=bind,source=$scratch/clamd-only,target=/etc/clamav,readonly" \
    --mount "source=$name-clamd-only,target=/var/lib/clamav" \
    -e CLAMAV_NO_FRESHCLAMD=true "$base"
wait_for ping_tcp "$container" 3310
"$engine" exec "$container" test ! -e /run/clamav/freshclam.conf
stop_cleanly

start freshclam-only --network none --cap-drop ALL --security-opt no-new-privileges \
    --mount "type=bind,source=$scratch/freshclam-only,target=/etc/clamav,readonly" \
    -e CLAMAV_NO_CLAMD=true "$preloaded"
wait_for check_process "$container" freshclam
wait_for update_failed "$container"
"$engine" exec "$container" sh -ec '
    test ! -e /run/clamav/clamd.conf
    grep -qx "NotifyClamd /etc/clamav/mounted-scanner.conf" /run/clamav/freshclam.conf
    for status in /proc/[0-9]*/status; do
        if grep -Eq "^Name:[[:space:]]+freshclam$" "$status"; then
            tr "\000" "\n" < "${status%/status}/cmdline" | grep -qx -- "--checks=12"
            exit
        fi
    done
    exit 1
'
stop_cleanly freshclam

echo 'Checking milter defaults and preservation of explicit endpoints'
"$engine" run --rm --network none --entrypoint cat "$preloaded" /etc/clamav/clamd.conf |
    sed 's|^LocalSocket .*|LocalSocket /run/clamav/mounted-clamd.sock|' > "$scratch/clamd.conf"
chmod 644 "$scratch/clamd.conf"
clamd_config_mount="type=bind,source=$scratch/clamd.conf,target=/etc/clamav/clamd.conf,readonly"
start milter-unix --network none --cap-drop ALL --security-opt no-new-privileges \
    --mount "$clamd_config_mount" -e CLAMAV_NO_FRESHCLAMD=true -e CLAMAV_NO_MILTERD=false "$preloaded"
wait_for check_process "$container" clamav-milter
"$engine" exec "$container" grep -Fx 'ClamdSocket "unix:/run/clamav/mounted-clamd.sock"' \
    /run/clamav/clamav-milter.conf
stop_cleanly

start milter-tcp --network none --cap-drop ALL --security-opt no-new-privileges \
    -e CLAMAV_NO_FRESHCLAMD=true -e CLAMAV_NO_MILTERD=false \
    -e CLAMD_CONF_LocalSocket= -e CLAMD_CONF_TCPAddr=127.0.0.2 -e CLAMD_CONF_TCPSocket=13310 "$preloaded"
wait_for check_process "$container" clamav-milter
"$engine" exec "$container" grep -Fx 'ClamdSocket "tcp:127.0.0.2:13310"' \
    /run/clamav/clamav-milter.conf
stop_cleanly

cat > "$scratch/clamav-milter.conf" <<'CONF'
MilterSocket unix:/run/clamav/test-milter.sock
ClamdSocket tcp:127.0.0.1:3310
ClamdSocket unix:/run/clamav/mounted-clamd.sock
CONF
chmod 644 "$scratch/clamav-milter.conf"
start milter-custom --network none --cap-drop ALL --security-opt no-new-privileges \
    --mount "$clamd_config_mount" \
    --mount "type=bind,source=$scratch/clamav-milter.conf,target=/etc/clamav/clamav-milter.conf,readonly" \
    -e CLAMAV_NO_FRESHCLAMD=true -e CLAMAV_NO_MILTERD=false "$preloaded"
wait_for "$engine" exec "$container" test -S /run/clamav/test-milter.sock
"$engine" exec "$container" cmp /etc/clamav/clamav-milter.conf /run/clamav/clamav-milter.conf
stop_cleanly

echo 'Checking first download and update notification using a private signature mirror'
make_volume "$name-mirror"
make_volume "$name-db"
"$engine" run --rm --network none --user 0:0 --entrypoint sh \
    --mount "source=$name-mirror,target=/mirror" "$preloaded" -ec '
        for database in /var/lib/clamav/*.cvd /var/lib/clamav/*.cld /var/lib/clamav/*.sign; do
            if [ -f "$database" ]; then cp "$database" /mirror/; fi
        done
    '
"$engine" network create "$name" >/dev/null
network_created=true
mirror=$("$engine" run -d --name "$name-mirror" --network "$name" \
    --mount "source=$name-mirror,target=/mirror,readonly" \
    "$mirror_image" httpd -f -p 8080 -h /mirror)
mirror_url="http://$name-mirror:8080"
start bootstrap --network "$name" --cap-drop ALL --security-opt no-new-privileges \
    --mount "source=$name-db,target=/var/lib/clamav" \
    -e FRESHCLAM_CONF_NotifyClamd=/missing-bootstrap-scanner.conf \
    -e "FRESHCLAM_CONF_PrivateMirror=$mirror_url" -e CLAMAV_NO_FRESHCLAMD=true "$base"
wait_for ping_tcp "$container" 3310
"$engine" exec "$container" sh -ec '
    test -s /var/lib/clamav/daily.cvd || test -s /var/lib/clamav/daily.cld
    test -w /var/lib/clamav
'
if "$engine" logs "$container" 2>&1 | grep -q 'missing-bootstrap-scanner.conf'; then
    echo 'FreshClam attempted to notify ClamD during bootstrap' >&2
    exit 1
fi
stop_cleanly

start empty --network none -e FRESHCLAM_CONF_PrivateMirror=http://127.0.0.1:1 \
    -e FRESHCLAM_CONF_MaxAttempts=1 "$base"
wait_for exited "$container"
[ "$("$engine" inspect --format '{{.State.ExitCode}}' "$container")" -ne 0 ]
"$engine" rm "$container" >/dev/null
containers=

for transport in unix tcp; do
    reload_volume="$name-reload-$transport"
    make_volume "$reload_volume"
    # Seed a valid local signature so ClamD starts before the mirror update.
    "$engine" run --rm --network none --user 0:0 --entrypoint sh \
        --mount "source=$reload_volume,target=/var/lib/clamav" "$base" -ec '
            printf "LocalRuntimeTest:0:*:11223344556677889900\n" > /var/lib/clamav/local.ndb
            chown -R 1000:1000 /var/lib/clamav
        '
    socket=
    if [ "$transport" = unix ]; then socket=/run/clamav/reload.sock; fi
    start "reload-$transport" --network "$name" --cap-drop ALL --security-opt no-new-privileges \
        --mount "source=$reload_volume,target=/var/lib/clamav" \
        -e "CLAMD_CONF_LocalSocket=$socket" -e CLAMD_CONF_TCPSocket=13310 \
        -e "FRESHCLAM_CONF_PrivateMirror=$mirror_url" -e FRESHCLAM_CONF_TestDatabases=no "$base"
    wait_for notified "$container"
    wait_for ping_tcp "$container" 13310
    if [ -n "$socket" ]; then "$engine" exec "$container" test -S "$socket"; fi
    stop_cleanly
done

echo 'Checking reload from a standalone FreshClam container'
start external-scanner --network "$name" --cap-drop ALL --security-opt no-new-privileges \
    --mount "source=$name-clamd-only,target=/var/lib/clamav" \
    -e CLAMAV_NO_FRESHCLAMD=true -e CLAMD_CONF_SelfCheck=0 "$base"
wait_for ping_tcp "$container" 3310
printf 'TCPAddr %s\nTCPSocket 3310\n' "$container" > "$scratch/freshclam-only/external-scanner.conf"
chmod 644 "$scratch/freshclam-only/external-scanner.conf"
updater="$name-standalone-updater"
"$engine" run -d --name "$updater" --network "$name" --cap-drop ALL --security-opt no-new-privileges \
    --mount "source=$name-clamd-only,target=/var/lib/clamav" \
    --mount "type=bind,source=$scratch/freshclam-only,target=/etc/clamav,readonly" \
    -e CLAMAV_NO_CLAMD=true -e "FRESHCLAM_CONF_PrivateMirror=$mirror_url" \
    -e FRESHCLAM_CONF_NotifyClamd=/etc/clamav/external-scanner.conf "$base" >/dev/null
wait_for notified "$updater"
wait_for reloaded "$container"
"$engine" stop -t 15 "$updater" >/dev/null
[ "$("$engine" inspect --format '{{.State.ExitCode}}' "$updater")" -eq 0 ]
"$engine" rm "$updater" >/dev/null
updater=
stop_cleanly

echo 'Checking a migrated volume and a pre-provisioned bind mount'
# Migrate an existing root-owned volume using the same command documented in the READMEs.
for migration_owner in 0:0 1000:1000; do
    "$engine" run --rm --user 0:0 --entrypoint chown \
        --mount "source=$name-db,target=/var/lib/clamav" "$base" -R "$migration_owner" /var/lib/clamav
done
start migrated --network none --mount "source=$name-db,target=/var/lib/clamav" \
    -e CLAMAV_NO_FRESHCLAMD=true "$base"
wait_for ping_tcp "$container" 3310
stop_cleanly

mkdir "$scratch/database"
bind="type=bind,source=$scratch/database,target=/var/lib/clamav"
"$engine" run --rm --user 0:0 --entrypoint sh \
    --mount "source=$name-db,target=/seed,readonly" --mount "$bind" "$base" -ec '
        cp /seed/* /var/lib/clamav/
        chown -R 1000:1000 /var/lib/clamav
        touch /var/lib/clamav/ownership-probe
        chown 0:0 /var/lib/clamav/ownership-probe
    '
start bind --network none --mount "$bind" -e CLAMAV_NO_FRESHCLAMD=true "$base"
wait_for ping_tcp "$container" 3310
"$engine" exec "$container" sh -ec '
    test -w /var/lib/clamav
    test "$(stat -c "%u:%g" /var/lib/clamav/ownership-probe)" = "0:0"
'
stop_cleanly

if [ "$#" -eq 4 ]; then
    echo 'Checking the existing rootful images'
    for image in "$3" "$4"; do
        [ "$("$engine" run --rm --network none "$image" id -u)" = 0 ]
    done
    # A root-owned volume must still be repaired by the legacy default entrypoint.
    "$engine" run --rm --user 0:0 --entrypoint chown \
        --mount "source=$name-db,target=/var/lib/clamav" "$3" -R 0:0 /var/lib/clamav
    start legacy --network none --mount "source=$name-db,target=/var/lib/clamav" \
        -e CLAMAV_NO_FRESHCLAMD=true "$4"
    wait_for ping_tcp "$container" 3310
    "$engine" exec "$container" sh -ec '
        test "$(stat -c "%u" /var/lib/clamav)" = "$(id -u clamav)"
    '
    "$engine" rm -f "$container" >/dev/null
    containers=
fi

echo 'Runtime checks passed'
