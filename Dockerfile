# syntax=docker/dockerfile:1

# Base images are pinned by digest so a re-pushed tag can't change what gets built.
# To update: docker buildx imagetools inspect <image:tag>, then replace the digest.

ARG S6_OVERLAY_VERSION=3.2.3.0

FROM node:22-alpine@sha256:0a7108bf6c7bf5de370ffb1a3ed6be93d405b43ff159f681a8d18c0e2bc2e402 AS frontend-build
WORKDIR /build
COPY frontend/package.json frontend/package-lock.json ./
RUN npm ci
COPY frontend/ ./
RUN npm run build

# s6-overlay ships one tarball per CPU architecture. Each stage below fetches one of them;
# BuildKit only builds the stage selected by the target platform (TARGETARCH/TARGETVARIANT),
# so an x86 PC gets x86_64, a 64-bit Raspberry Pi OS gets aarch64, 32-bit gets arm/armhf.
# Checksums come from the release's .sha256 files; update them together with the version.
FROM scratch AS s6-amd64
ARG S6_OVERLAY_VERSION
ADD --checksum=sha256:a93f02882c6ed46b21e7adb5c0add86154f01236c93cd82c7d682722e8840563 \
    https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-x86_64.tar.xz /s6-overlay-arch.tar.xz

FROM scratch AS s6-arm64
ARG S6_OVERLAY_VERSION
ADD --checksum=sha256:0952056ff913482163cc30e35b2e944b507ba1025d78f5becbb89367bf344581 \
    https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-aarch64.tar.xz /s6-overlay-arch.tar.xz

FROM scratch AS s6-armv7
ARG S6_OVERLAY_VERSION
ADD --checksum=sha256:d20c32160e7b8931170f71772a49229955503a003fc4604e708551e1393d9dee \
    https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-arm.tar.xz /s6-overlay-arch.tar.xz

FROM scratch AS s6-armv6
ARG S6_OVERLAY_VERSION
ADD --checksum=sha256:1ff4721b2a51e4f4dd9dbfffa47a994f14dbc3048853a83f7fb1c6ce93d59bf4 \
    https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-armhf.tar.xz /s6-overlay-arch.tar.xz

# Some builders report arm64 with an explicit v8 variant.
FROM s6-arm64 AS s6-arm64v8

FROM s6-${TARGETARCH}${TARGETVARIANT} AS s6-arch

FROM debian:bookworm-slim@sha256:3783cc01769c7b2b1b83a5c5ad96c815348e28ed7da68e2e3687004faa906251 AS runtime

ARG S6_OVERLAY_VERSION

ENV DEBIAN_FRONTEND=noninteractive

COPY backend/requirements.lock /tmp/requirements.lock
RUN apt-get update && apt-get install -y --no-install-recommends \
    python3 \
    python3-pip \
    nginx \
    isc-dhcp-server \
    openssl \
    ca-certificates \
    xz-utils \
    bash \
    && pip3 install --no-cache-dir --break-system-packages --require-hashes -r /tmp/requirements.lock \
    && rm -rf /var/lib/apt/lists/* /tmp/requirements.lock

# Checksum from the s6-overlay release's .sha256 file; update it together with the version.
ADD --checksum=sha256:b720f9d9340efc8bb07528b9743813c836e4b02f8693d90241f047998b4c53cf \
    https://github.com/just-containers/s6-overlay/releases/download/v${S6_OVERLAY_VERSION}/s6-overlay-noarch.tar.xz /tmp/
COPY --from=s6-arch /s6-overlay-arch.tar.xz /tmp/
RUN tar -C / -Jxpf /tmp/s6-overlay-noarch.tar.xz && \
    tar -C / -Jxpf /tmp/s6-overlay-arch.tar.xz && \
    rm /tmp/s6-overlay-*.tar.xz

# Unprivileged accounts: `dui` runs the API, `dhcpd` is what dhcpd drops to after binding.
RUN groupadd --system dui && \
    useradd --system --gid dui --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin dui && \
    groupadd --system dhcpd && \
    useradd --system --gid dhcpd --home-dir /nonexistent --no-create-home --shell /usr/sbin/nologin dhcpd

WORKDIR /app

COPY backend/ /app/backend/
COPY docker/templates/ /etc/dui/templates/
COPY docker/nginx.conf /etc/dui/nginx.site.conf.template
COPY docker/s6-rc.d/ /etc/s6-overlay/s6-rc.d/
COPY docker/entrypoint.sh /entrypoint.sh
COPY --from=frontend-build /build/dist /usr/share/nginx/html

RUN chmod +x /entrypoint.sh /etc/s6-overlay/s6-rc.d/*/run && \
    mkdir -p /data /var/log/dui /var/log/nginx /var/lib/nginx/body /run/nginx && \
    rm -f /etc/nginx/sites-enabled/default

ENV DUI_INTERFACE=eth0 \
    DUI_HTTP_PORT=8067 \
    DUI_SERVER_NAME="DUI" \
    PYTHONPATH=/app/backend

VOLUME ["/data"]
EXPOSE 8067/tcp
EXPOSE 67/udp

ENTRYPOINT ["/entrypoint.sh"]
