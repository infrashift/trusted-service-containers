# Trusted sshadowforge-runner
#
# sfd-runner of SSHadowForge: it fetches commits over SSH, publishes the build
# channel and hands the builds to the builders.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
# PRIVATE SOURCE (versions.json `sources.sshadowforge.private`, ADR-013): the source is
# fetched by scripts/fetch-private.sh in a step of its own; this build never
# sees the credential.
#
# Four binaries and two RPMs, as the forge's Containerfile target
# `sshadowforge-runner` ships them. cuix and cuix-repo pack and publish the
# channel. They are Go modules that the forge pins in tools/cuix/go.mod (its
# ADR-0098), so this image has one source, and go.sum verifies them.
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
COPY src/sshadowforge-runner/ /src/
# Every module of go.mod and of tools/cuix/go.mod, the private ones included,
# downloaded by scripts/fetch-private.sh. go.sum and `go mod verify` check them.
COPY src/.gomodcache/sshadowforge-runner/ /go/pkg/mod/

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
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-runner ./cmd/sfd-runner; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-probe ./cmd/sfd-probe; \
    cd tools/cuix; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/cuix github.com/infrashift/cuix/cmd/cuix; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/cuix-repo github.com/infrashift/cuix/cmd/cuix-repo; \
    if out="$(env -i /out/sfd-runner 2>&1)"; then echo "sfd-runner started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"EVENT_BUS_SERVERS is unset"*) ;; *) echo "sfd-runner did not reach its check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-probe 2>&1)"; then echo "sfd-probe started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"usage: sfd-probe"*) ;; *) echo "sfd-probe did not reach its check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/cuix-repo 2>&1)"; then echo "cuix-repo started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"usage: cuix-repo"*) ;; *) echo "cuix-repo did not reach its check" >&2; exit 1 ;; esac; \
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
# versions.json build.runtimePackages, passed by scripts/build-leg.sh.
ARG RUNTIME_PACKAGES

# The first five are REQUIRED by .github/pdp/policies.rego on the build track.
LABEL org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${SOURCE_REF}" \
      org.opencontainers.image.version="${SOURCE_VERSION}" \
      io.infrashift.image.upstream.digest="${UPSTREAM_DIGEST}" \
      io.infrashift.image.upstream.source="${UPSTREAM_BASE}" \
      org.opencontainers.image.title="Trusted sshadowforge-runner" \
      org.opencontainers.image.description="The SSHadowForge build runner with git, ssh and the cuix tools, built from source on trusted UBI9 Minimal" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-minimal" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="sshadowforge,runner,build,ubi9,vetted"

USER root

# git and ssh from the signed UBI repositories, by name, as the forge's image.
# The upgrade first, as the native images do: the pinned base can trail a UBI
# security fix (krb5-libs on 2026-11-28: 14 fixable Highs that the upgrade
# clears), and the packages installed here pull from the same repositories.
# /etc/sfd-packages.lock records the installed NEVRAs, as the forge's image.
RUN set -euo pipefail; \
    microdnf upgrade -y --nodocs --setopt=install_weak_deps=0; \
    microdnf install -y --nodocs --setopt=install_weak_deps=0 ${RUNTIME_PACKAGES}; \
    microdnf clean all; \
    rm -rf /var/cache/yum /var/cache/dnf; \
    rpm -qa --qf '%{NEVRA}\n' | sort > /etc/sfd-packages.lock; \
    git --version; \
    command -v ssh

# Go's crypto/x509 probes a fixed path list. ubi9-minimal ships its own bundle;
# the donor's bundle is the same base's, copied as every build-track image does.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/sfd-runner /usr/bin/sfd-runner
COPY --from=builder /out/sfd-probe /usr/bin/sfd-probe
COPY --from=builder /out/cuix /usr/bin/cuix
COPY --from=builder /out/cuix-repo /usr/bin/cuix-repo

# As the forge's image: user sfd (1001, group 0, home /tmp) and the state
# directory of the runner. g=u then makes it 0770, as every image here.
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'sfd:x:1001:0:Trusted sshadowforge-runner service account:/tmp:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /var/lib/sfd-runner; \
    chown -R 1001:0 /var/lib/sfd-runner; \
    chmod -R 0750 /var/lib/sfd-runner; \
    chmod -R g=u /var/lib/sfd-runner

ENV HOME=/tmp \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

# EXPOSE is metadata only.
EXPOSE 8080 8443 9464

ENTRYPOINT ["sfd-runner"]

USER 1001
