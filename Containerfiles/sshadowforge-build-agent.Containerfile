# Trusted sshadowforge-build-agent
#
# sfd-build-agent of SSHadowForge: it takes a build from the runner, gives it to
# cuixd of its host, and packs and votes with cuix. The job of the forge runs it
# as UID 1501, because cuixd's relay on the host has that ID.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
# PRIVATE SOURCE (versions.json `sources.sshadowforge.private`, ADR-013): the source is
# fetched by scripts/fetch-private.sh in a step of its own; this build never
# sees the credential.
#
# Three binaries, as the forge's Containerfile target
# `sshadowforge-build-agent` ships them. cuix is a Go module that the forge pins
# in tools/cuix/go.mod (its ADR-0098), so this image has one source.
#
# Three stages, as every build-track image: builder (compiles from the pinned
# source COMMIT with the pinned toolchain), certs (the CA trust donor) and
# runtime. scripts/lint-containerfiles.sh enforces the shape invariants.

ARG UPSTREAM_BASE
ARG UPSTREAM_DIGEST
ARG CA_BASE
ARG CA_DIGEST
ARG TOOLCHAIN_BASE
ARG TOOLCHAIN_DIGEST

########################  builder  ########################
FROM ${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST} AS builder

ARG SOURCE_VERSION
ARG SOURCE_REF
ARG SOURCE_SHORT_REF
ARG SOURCE_DATE
ARG SOURCE_GIT_VERSION
ARG TARGETARCH

WORKDIR /src
# The pinned COMMIT with its .git, so `go version -m` carries vcs.revision.
COPY src/sshadowforge-build-agent/ /src/
# Every module of go.mod and of tools/cuix/go.mod, the private ones included,
# downloaded by scripts/fetch-private.sh. go.sum and `go mod verify` check them.
COPY src/.gomodcache/sshadowforge-build-agent/ /go/pkg/mod/

ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOWORK=off \
    GOTOOLCHAIN=local \
    GOFLAGS=-mod=readonly \
    GOPROXY=off \
    GOPRIVATE=github.com/infrashift/agentic-iam-controlplane,github.com/infrashift/cuix

# Smoke tests: each binary runs to the first point where it proves that it works.
# Output is captured, not piped into grep -q (SIGPIPE under pipefail).
RUN set -euo pipefail; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-build-agent ./cmd/sfd-build-agent; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-probe ./cmd/sfd-probe; \
    cd tools/cuix; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/cuix github.com/infrashift/cuix/cmd/cuix; \
    if out="$(env -i /out/sfd-build-agent 2>&1)"; then echo "sfd-build-agent started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"is unset"*) ;; *) echo "sfd-build-agent did not reach its check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-probe 2>&1)"; then echo "sfd-probe started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"usage: sfd-probe"*) ;; *) echo "sfd-probe did not reach its check" >&2; exit 1 ;; esac; \
    out="$(/out/cuix --help 2>&1 || true)"; \
    case "$out" in *"cuix eval"*) ;; *) echo "cuix did not print its usage" >&2; exit 1 ;; esac

########################  certs  ##########################
FROM ${CA_BASE}@${CA_DIGEST} AS certs

########################  runtime  ########################
FROM ${UPSTREAM_BASE}@${UPSTREAM_DIGEST}

# Re-declared after FROM. ARGs before the first FROM are global build args and
# are NOT in scope inside a build stage, so the LABELs below would silently
# expand to empty strings. The policy's BUILD_LABEL_EMPTY rule exists to catch
# exactly this regression.
ARG UPSTREAM_BASE
ARG UPSTREAM_DIGEST
ARG CA_BASE
ARG CA_DIGEST
ARG TOOLCHAIN_BASE
ARG TOOLCHAIN_DIGEST
ARG SOURCE_URL
ARG SOURCE_VERSION
ARG SOURCE_REF
ARG IMAGE_VERSION
ARG BUILD_DATE
ARG TARGETARCH
ARG GIT_COMMIT

# The first five are REQUIRED by .github/pdp/policies.rego on the build track.
LABEL org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${SOURCE_REF}" \
      org.opencontainers.image.version="${SOURCE_VERSION}" \
      io.infrashift.image.upstream.digest="${UPSTREAM_DIGEST}" \
      io.infrashift.image.upstream.source="${UPSTREAM_BASE}" \
      org.opencontainers.image.title="Trusted sshadowforge-build-agent" \
      org.opencontainers.image.description="The SSHadowForge build agent with cuix, built from source on trusted UBI9 Micro" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-micro" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="sshadowforge,build,ubi9,vetted"

USER root

# Go's crypto/x509 probes a fixed path list. The bundle plus the two
# conventional symlinks covers Go, OpenSSL consumers and SSL_CERT_FILE.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# ubi9-micro ships no /usr/share/zoneinfo. Without it time.LoadLocation()
# fails for anything but UTC.
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/sfd-build-agent /usr/bin/sfd-build-agent
COPY --from=builder /out/sfd-probe /usr/bin/sfd-probe
COPY --from=builder /out/cuix /usr/bin/cuix

# ubi9-micro has no shadow-utils, so the passwd entry is appended by hand.
# GID 0 plus `chmod g=u` keeps the image usable under OpenShift's arbitrary-UID
# SCC.
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'sfd:x:1001:0:Trusted sshadowforge-build-agent service account:/home/sfd:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /etc/pki/tls/certs /etc/ssl /home/sfd; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; \
    chown -R 1001:0 /home/sfd; \
    chmod -R g=u /home/sfd

ENV HOME=/home/sfd \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

WORKDIR /home/sfd

# EXPOSE is metadata only.
EXPOSE 8080

ENTRYPOINT ["sfd-build-agent"]

USER 1001
