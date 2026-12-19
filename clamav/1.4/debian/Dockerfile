# SPDX-License-Identifier: GPL-2.0-or-later
#
# Copyright (C) 2020 Olliver Schinagl <oliver@schinagl.nl>
# Copyright (C) 2021-2023 Cisco Systems, Inc. and/or its affiliates. All rights reserved.
ARG BASE_IMAGE=debian:12-slim

FROM index.docker.io/library/${BASE_IMAGE} AS builder

ARG CLAMAV_BUILD_SBOM=OFF

WORKDIR /src

COPY . /src/

ENV DEBIAN_FRONTEND=noninteractive
ENV CARGO_HOME=/src/build

RUN apt update && apt install -y \
        cmake \
        bison \
        flex \
        gcc \
        git \
        make \
        man-db \
        net-tools \
        pkg-config \
        python3 \
        python3-pip \
        python3-pytest \
        check \
        libbz2-dev \
        libcurl4-openssl-dev \
        libjson-c-dev \
        libmilter-dev \
        libncurses-dev \
        libpcre2-dev \
        libssl-dev \
        libxml2-dev \
        zlib1g-dev \
        curl \
    && \
    rm -rf /var/cache/apt/archives \
    && \
    # Using rustup to install Rust rather than rust:1.62.1-bullseye, because there is no rust:1.62.1-bullseye image for ppc64le at this time.
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y \
    && \
    . $CARGO_HOME/env \
    && \
    rustup update \
    && \
    mkdir -p "./build" && cd "./build" \
    && \
    cmake .. \
          -DENABLE_SBOM="$CLAMAV_BUILD_SBOM" \
          -DCARGO_HOME=$CARGO_HOME \
          -DCMAKE_BUILD_TYPE="Release" \
          -DCMAKE_INSTALL_PREFIX="/usr" \
          -DCMAKE_INSTALL_LIBDIR="/usr/lib" \
          -DAPP_CONFIG_DIRECTORY="/etc/clamav" \
          -DDATABASE_DIRECTORY="/var/lib/clamav" \
          -DENABLE_CLAMONACC=OFF \
          -DENABLE_EXAMPLES=OFF \
          -DENABLE_JSON_SHARED=ON \
          -DENABLE_MAN_PAGES=OFF \
          -DENABLE_MILTER=ON \
          -DENABLE_STATIC_LIB=OFF \
    && \
    make DESTDIR="/clamav" -j$(($(nproc) - 1)) install \
    && if [ "$CLAMAV_BUILD_SBOM" = "ON" ]; then test -s /clamav/usr/share/clamav/sbom.spdx.json; fi \
    && \
    rm -r \
       "/clamav/usr/include" \
       "/clamav/usr/lib/pkgconfig/" \
    && \
    sed -e "s|^\(Example\)|\# \1|" \
        -e "s|.*\(LocalSocket\) .*|\1 /tmp/clamd.sock|" \
        -e "s|.*\(TCPSocket\) .*|\1 3310|" \
        -e "s|.*\(TCPAddr\) .*|#\1 0.0.0.0|" \
        -e "s|.*\(User\) .*|\1 clamav|" \
        -e "s|^\#\(LogFile\) .*|\1 /var/log/clamav/clamd.log|" \
        -e "s|^\#\(LogTime\).*|\1 yes|" \
        "/clamav/etc/clamav/clamd.conf.sample" > "/clamav/etc/clamav/clamd.conf" && \
    sed -e "s|^\(Example\)|\# \1|" \
        -e "s|.*\(DatabaseOwner\) .*|\1 clamav|" \
        -e "s|^\#\(UpdateLogFile\) .*|\1 /var/log/clamav/freshclam.log|" \
        -e "s|^\#\(NotifyClamd\).*|\1 /etc/clamav/clamd.conf|" \
        -e "s|^\#\(ScriptedUpdates\).*|\1 yes|" \
        "/clamav/etc/clamav/freshclam.conf.sample" > "/clamav/etc/clamav/freshclam.conf" && \
    sed -e "s|^\(Example\)|\# \1|" \
        -e "s|.*\(MilterSocket\) .*|\1 inet:7357|" \
        -e "s|.*\(User\) .*|\1 clamav|" \
        -e "s|^\#\(LogFile\) .*|\1 /var/log/clamav/milter.log|" \
        -e "s|^\#\(LogTime\).*|\1 yes|" \
        -e "s|.*\(\ClamdSocket\) .*|\1 unix:/tmp/clamd.sock|" \
        "/clamav/etc/clamav/clamav-milter.conf.sample" > "/clamav/etc/clamav/clamav-milter.conf" || \
    exit 1 \
    && \
    PYTEST_ADDOPTS="-k 'not quarantine_directory_replacement'" \
        ctest -V --timeout 3000

FROM index.docker.io/library/${BASE_IMAGE} AS runtime-common

LABEL maintainer="ClamAV bugs <clamav-bugs@external.cisco.com>"

EXPOSE 3310
EXPOSE 7357

ENV DEBIAN_FRONTEND=noninteractive
ENV TZ=Etc/UTC

RUN apt-get update && apt-get install -y \
        libbz2-1.0 \
        libcurl4 \
        libssl3 \
        libjson-c5 \
        libmilter1.0.1 \
        libncurses6 \
        libpcre2-8-0 \
        libxml2 \
        zlib1g \
        tzdata \
        netcat-openbsd \
    && \
    apt-get clean && rm -rf /var/lib/apt/lists/* && \
    rm -rf /var/cache/apt/archives

COPY --from=builder "/clamav" "/"
COPY "./scripts/clamdcheck.sh" "/usr/local/bin/"

FROM runtime-common AS runtime-unprivileged

RUN apt-get update && apt-get install -y --no-install-recommends tini && \
    apt-get clean && rm -rf /var/lib/apt/lists/* && \
    groupadd -g 1000 clamav && \
    useradd -M -g clamav -s /bin/false --home-dir /var/lib/clamav -u 1000 -c "Clam Antivirus" clamav && \
    install -d -m 755 -g clamav -o clamav /var/lib/clamav /var/log/clamav && \
    install -d -m 700 -g clamav -o clamav /run/clamav && \
    sed -i 's|^LocalSocket .*|LocalSocket /run/clamav/clamd.sock|' /etc/clamav/clamd.conf && \
    sed -i 's|^NotifyClamd .*|# &|' /etc/clamav/freshclam.conf && \
    sed -i 's|^ClamdSocket .*|# &|' /etc/clamav/clamav-milter.conf && \
    if [ -d /etc/clamav/certs ]; then \
        mkdir -p /usr/local/share/clamav && \
        cp -a /etc/clamav/certs /usr/local/share/clamav/; \
    fi

COPY "./scripts/docker-entrypoint-unprivileged.sh" "/init-unprivileged"

USER 1000:1000
HEALTHCHECK --start-period=6m CMD [ "${CLAMAV_NO_CLAMD:-false}" = true ] || clamdscan --config-file=/run/clamav/clamd.conf --ping=1
ENTRYPOINT [ "/usr/bin/tini", "--", "/init-unprivileged" ]

FROM runtime-common AS runtime-rootful

RUN groupadd -g 1000 "clamav" && \
    useradd -m -g clamav -s /bin/false --home-dir /var/lib/clamav -u 1000 -c "Clam Antivirus" clamav && \
    install -d -m 755 -g "clamav" -o "clamav" "/var/log/clamav" && \
    chown -R clamav:clamav /var/lib/clamav

COPY "./scripts/docker-entrypoint.sh" "/init"
COPY "./scripts/docker-entrypoint-legacy-unprivileged.sh" "/init-unprivileged"

HEALTHCHECK --start-period=6m CMD clamdcheck.sh
ENTRYPOINT [ "/init" ]
