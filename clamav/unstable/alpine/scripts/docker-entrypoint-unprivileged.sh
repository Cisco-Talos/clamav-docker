#!/bin/sh
# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2021 Olliver Schinagl <oliver@schinagl.nl>
# Copyright (C) 2021-2023 Cisco Systems, Inc. and/or its affiliates. All rights reserved.

set -eu

# A mount over /etc/clamav can hide the image's CVD verification certificates.
if [ -z "${CVD_CERTS_DIR+x}" ] && [ ! -d /etc/clamav/certs ] && [ -d /usr/local/share/clamav/certs ]; then
    export CVD_CERTS_DIR=/usr/local/share/clamav/certs
fi

runtime_dir=/run/clamav
command_marker="$runtime_dir/custom-command"
rm -f "$command_marker"

# Explicit commands bypass daemon startup and its health probe.
if [ "$#" -gt 0 ] && [ "${1#-}" = "$1" ] && command -v "$1" >/dev/null 2>&1; then
    : > "$command_marker"
    exec "$@"
fi

umask 077
clamd_conf="$runtime_dir/clamd.conf"
freshclam_conf="$runtime_dir/freshclam.conf"
no_clamd=${CLAMAV_NO_CLAMD:-false}
no_freshclamd=${CLAMAV_NO_FRESHCLAMD:-false}

# Replace active or commented options and append new options. Keep the value
# verbatim, including characters such as slashes, ampersands and equals signs.
write_config() {
    awk -v prefix="$1" -v managed_key="${4:-}" -v managed_value="${5:-}" '
        BEGIN {
            for (name in ENVIRON) {
                if (prefix != "" && index(name, prefix) == 1) {
                    option = substr(name, length(prefix) + 1)
                    if (option ~ /^[[:alnum:]_]+$/) {
                        overrides[option] = ENVIRON[name]
                    }
                }
            }
            if (managed_key != "") {
                overrides[managed_key] = managed_value
            }
        }
        {
            option = $0
            sub(/^[[:space:]]*#[[:space:]]*/, "", option)
            sub(/^[[:space:]]+/, "", option)
            sub(/[[:space:]].*$/, "", option)
            if (option in overrides) {
                if (!(option in written) && overrides[option] != "") {
                    print option " " overrides[option]
                }
                written[option] = 1
            } else {
                print
            }
        }
        END {
            for (option in overrides) {
                if (!(option in written) && overrides[option] != "") {
                    print option " " overrides[option]
                }
            }
        }
    ' "$2" > "$3"
}

config_value() {
    awk -v key="$1" '
        $1 == key {
            sub(/^[[:space:]]*[^[:space:]]+[[:space:]]+/, "")
            sub(/[[:space:]]+$/, "")
            sub(/^"/, "")
            sub(/"$/, "")
            print
            exit
        }
    ' "$2"
}

prepare_clamd_config() {
    write_config CLAMD_CONF_ /etc/clamav/clamd.conf "$clamd_conf"
    # In TCP-only mode clamdscan needs an explicit address, even when ClamD
    # would otherwise bind all interfaces.
    if ! grep -Eq '^[[:space:]]*(LocalSocket|TCPAddr)[[:space:]]' "$clamd_conf"; then
        printf '%s\n' 'TCPAddr 0.0.0.0' >> "$clamd_conf"
    fi
}

prepare_freshclam_config() {
    write_config FRESHCLAM_CONF_ /etc/clamav/freshclam.conf "$@"
}

if [ "$#" -gt 0 ] && [ "${1#-}" != "$1" ]; then
    prepare_clamd_config
    exec clamd --config-file="$clamd_conf" "$@"
fi

database_conf=
if [ "$no_clamd" != true ]; then
    prepare_clamd_config
    database_conf="$clamd_conf"
elif [ "$no_freshclamd" != true ]; then
    prepare_freshclam_config "$freshclam_conf"
    database_conf="$freshclam_conf"
fi

children=
freshclam_pid=
stop_children() {
    trap '' TERM INT
    for pid in $children $freshclam_pid; do
        kill -TERM "$pid" 2>/dev/null || :
    done
    for pid in $children $freshclam_pid; do
        wait "$pid" 2>/dev/null || :
    done
}
trap 'exit 0' TERM INT
trap stop_children EXIT

# Bootstrap and probe subprocesses must also stop if the container is stopped.
run_startup() {
    "$@" &
    children=$!
    status=0
    wait "$children" || status=$?
    children=
    return "$status"
}

if [ -n "$database_conf" ]; then
    database_dir=$(config_value DatabaseDirectory "$database_conf")
    database_dir=${database_dir:-/var/lib/clamav}

    # Load the database with libclamav so a corrupt or empty cache does not
    # suppress the initial download. A usable cache needs no network access.
    probe="$runtime_dir/database-probe"
    printf '%s\n' 'ClamAV database startup check' > "$probe"
    probe_status=0
    run_startup clamscan --database="$database_dir" --quiet --no-summary "$probe" || probe_status=$?
    # Status 1 means a signature matched the probe, so the database loaded.
    if [ "$probe_status" -gt 1 ]; then
        echo "Downloading the initial ClamAV database"
        initial_conf="$runtime_dir/freshclam-initial.conf"
        prepare_freshclam_config "$initial_conf" NotifyClamd
        run_startup freshclam --foreground --stdout --config-file="$initial_conf"
        rm -f "$initial_conf"
    fi
    rm -f "$probe"
fi

if [ "$no_clamd" != true ]; then
    echo "Starting ClamD"
    clamd --foreground --config-file="$clamd_conf" &
    children=$!
    elapsed=0
    startup_timeout=${CLAMD_STARTUP_TIMEOUT:-1800}
    until clamdscan --config-file="$clamd_conf" --ping=1 >/dev/null 2>&1; do
        if ! kill -0 "$children" 2>/dev/null || [ "$elapsed" -ge "$startup_timeout" ]; then
            echo "ClamD failed to become ready" >&2
            exit 1
        fi
        sleep 1
        elapsed=$((elapsed + 1))
    done
fi

if [ "$no_freshclamd" != true ]; then
    if [ "$no_clamd" != true ]; then
        prepare_freshclam_config "$freshclam_conf" NotifyClamd "$clamd_conf"
    fi
    echo "Starting FreshClam"
    checks=${FRESHCLAM_CHECKS:-$(config_value Checks "$freshclam_conf")}
    freshclam --daemon --foreground --stdout --checks="${checks:-1}" \
        --config-file="$freshclam_conf" &
    freshclam_pid=$!
fi

if [ "${CLAMAV_NO_MILTERD:-true}" != true ]; then
    echo "Starting ClamAV milter"
    milter_conf="$runtime_dir/clamav-milter.conf"
    cat /etc/clamav/clamav-milter.conf > "$milter_conf"
    # ClamdSocket is repeatable. Keep every endpoint from the supplied config.
    if ! grep -Eq '^[[:space:]]*ClamdSocket[[:space:]]' "$milter_conf"; then
        if [ "$no_clamd" = true ]; then
            prepare_clamd_config
        fi
        local_socket=$(config_value LocalSocket "$clamd_conf")
        if [ -n "$local_socket" ]; then
            milter_endpoint="unix:$local_socket"
        else
            tcp_port=$(config_value TCPSocket "$clamd_conf")
            tcp_addr=$(config_value TCPAddr "$clamd_conf")
            case "$tcp_addr" in
                ''|all|0.0.0.0) tcp_addr=127.0.0.1 ;;
                ::) tcp_addr=::1 ;;
            esac
            milter_endpoint="tcp:$tcp_addr:${tcp_port:-3310}"
        fi
        printf '\nClamdSocket "%s"\n' "$milter_endpoint" >> "$milter_conf"
    fi
    clamav-milter --foreground --config-file="$milter_conf" &
    children="$children $!"
fi

# POSIX sh lacks wait -n. Keep ClamD serving even if FreshClam encounters a
# fatal update error. FreshClam retries routine failures in daemon mode.
while :; do
    if [ -n "$freshclam_pid" ] && ! kill -0 "$freshclam_pid" 2>/dev/null; then
        wait "$freshclam_pid" || :
        freshclam_pid=
        echo "FreshClam exited. Check the update log for details." >&2
        if [ -z "$children" ]; then
            exit 1
        fi
    fi
    for pid in $children; do
        if ! kill -0 "$pid" 2>/dev/null; then
            echo "A ClamAV service exited unexpectedly" >&2
            exit 1
        fi
    done
    sleep 1
done
