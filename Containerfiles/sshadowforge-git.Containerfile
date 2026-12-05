# Trusted sshadowforge-git
#
# The git image of SSHadowForge, infrashift's event-sourced Git forge.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
# PRIVATE SOURCE (versions.json `sources.sshadowforge.private`, ADR-013): the
# source and the private module github.com/infrashift/agentic-iam-controlplane
# are fetched by scripts/fetch-private.sh in a step of their own; this build
# never sees the credential, and runs with GOPROXY=off from the module cache
# that step downloaded.
#
# One image, six binaries and two RPMs, as the forge's Containerfile target
# `sshadowforge-git` ships them:
#
#   sfd-gitd           the git daemon (the primary binary)
#   sfd-dispatcher     runs git for the build activities
#   sfd-gatekeeper     the pre-receive hook; sfd-gitd runs it from /usr/bin
#   sfd-branch-update  the post-receive hook; sfd-gitd runs it from /usr/bin
#   sfd-probe          the health check
#   sfd-jobs           reads one job of a pool from the job queue
#   git-core, openssh-clients  from the signed UBI repositories
#                      (versions.json build.runtimePackages)
#
# The forge's compose starts each service with `command:` against an empty
# ENTRYPOINT. Here the ENTRYPOINT is sfd-gitd, as the policy requires one, so
# the dispatcher service sets `entrypoint:`.
#
# Three stages, as every build-track image:
#
#   builder - compiles from the pinned source COMMIT, offline. CGO_ENABLED=0
#             and -trimpath as the forge's scripts/build-images.sh. No -X: the
#             forge has no version variable (versions.json `noVersionSymbol`).
#   certs   - CA trust donor, as every build-track image.
#   runtime - our trusted ubi9-minimal, because git and ssh come as RPMs and
#             ubi9-micro has no package manager. microdnf installs by name
#             with the base's signature checks on (lint-containerfiles.sh
#             rejects every bypass), after a `microdnf upgrade` as the
#             native images do. UBI content is not pinned by NEVRA
#             (ADR-009); the image records what it installed in
#             /etc/sfd-packages.lock, as the forge's image does, and the SBOM
#             and the scan cover it.
#
# scripts/lint-containerfiles.sh enforces the shape invariants.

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
COPY src/sshadowforge-git/ /src/
# Every module go.mod needs, the private one included, downloaded by
# scripts/fetch-private.sh in the pinned toolchain image and verified against
# go.sum there. `go mod verify` checks the copy again before the build.
COPY src/.gomodcache/sshadowforge-git/ /go/pkg/mod/

# GOTOOLCHAIN=local: go.mod asks for go 1.27.4 and names no toolchain, so the
# go1.27 toolchain pin must stay at or above 1.27.4. GOPROXY=off: no module
# comes from the network; a module missing from the cache fails the build.
ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOWORK=off \
    GOTOOLCHAIN=local \
    GOFLAGS=-mod=readonly \
    GOPROXY=off \
    GOPRIVATE=github.com/infrashift/agentic-iam-controlplane

# Smoke tests. No binary has a --version flag, so each one is run to the first
# point where it proves that it works. Output is captured, not piped into
# grep -q (SIGPIPE under pipefail).
#   sfd-gitd refuses to start without an authorizer (SFD_ACP_KETO_URL).
#   sfd-dispatcher refuses to start without its auth seal keys.
#   sfd-probe prints its usage.
#   sfd-gatekeeper accepts an empty push and refuses an unknown flag (exit 2).
#   sfd-branch-update without its settings emits nothing and exits 0, as a
#     post-receive hook must.
#   sfd-jobs refuses to start without EVENT_BUS_SERVERS.
RUN set -euo pipefail; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-gitd ./cmd/sfd-gitd; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-dispatcher ./cmd/sfd-dispatcher; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-gatekeeper ./cmd/sfd-gatekeeper; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-branch-update ./cmd/sfd-branch-update; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-probe ./cmd/sfd-probe; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-jobs ./cmd/sfd-jobs; \
    if out="$(env -i /out/sfd-gitd 2>&1)"; then echo "sfd-gitd started without an authorizer" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"no authorizer"*) ;; *) echo "sfd-gitd did not reach its config check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-dispatcher 2>&1)"; then echo "sfd-dispatcher started without its seal keys" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"auth seal"*) ;; *) echo "sfd-dispatcher did not reach its seal check" >&2; exit 1 ;; esac; \
    if out="$(/out/sfd-probe 2>&1)"; then echo "sfd-probe ran without a URL" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"usage: sfd-probe"*) ;; *) echo "sfd-probe did not print its usage" >&2; exit 1 ;; esac; \
    /out/sfd-gatekeeper </dev/null; \
    rc=0; /out/sfd-gatekeeper -no-such-flag </dev/null 2>/dev/null || rc=$?; \
    test "$rc" -eq 2 || { echo "sfd-gatekeeper accepted an unknown flag (exit $rc)" >&2; exit 1; }; \
    out="$(env -i /out/sfd-branch-update </dev/null 2>&1)"; \
    printf '%s\n' "$out"; \
    case "$out" in *"not configured"*) ;; *) echo "sfd-branch-update did not reach its config check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-jobs 2>&1)"; then echo "sfd-jobs started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"EVENT_BUS_SERVERS is unset"*) ;; *) echo "sfd-jobs did not reach its config check" >&2; exit 1 ;; esac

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
      org.opencontainers.image.title="Trusted sshadowforge-git" \
      org.opencontainers.image.description="The SSHadowForge git daemon, dispatcher, hooks, probe and job reader with git and ssh, built from source on trusted UBI9 Minimal" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-minimal" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="sshadowforge,git,forge,ubi9,vetted"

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

COPY --from=builder /out/sfd-gitd /usr/bin/sfd-gitd
COPY --from=builder /out/sfd-dispatcher /usr/bin/sfd-dispatcher
COPY --from=builder /out/sfd-gatekeeper /usr/bin/sfd-gatekeeper
COPY --from=builder /out/sfd-branch-update /usr/bin/sfd-branch-update
COPY --from=builder /out/sfd-probe /usr/bin/sfd-probe
COPY --from=builder /out/sfd-jobs /usr/bin/sfd-jobs

# As the forge's image: user sfd (1001, group 0, home /tmp) and the repository
# directory owned by 1001:0. The forge sets 0750; g=u then makes it 0770, so an
# arbitrary UID in group 0 (OpenShift's SCC) can write it, as every image here.
# /run/sfd-door belongs to 1001:0 with 0750, as in the forge's image: sfd-gitd
# listens there on the socket of sfd-door (forge ADR-0065).
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'sfd:x:1001:0:Trusted sshadowforge-git service account:/tmp:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /var/lib/sfd-gitd/repos; \
    chown -R 1001:0 /var/lib/sfd-gitd; \
    chmod -R 0750 /var/lib/sfd-gitd; \
    chmod -R g=u /var/lib/sfd-gitd; \
    mkdir -p /run/sfd-door; \
    chown 1001:0 /run/sfd-door; \
    chmod 0750 /run/sfd-door

ENV HOME=/tmp \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

# EXPOSE is metadata only. 23231 is SFD_GITD_ADDR, 8080 HTTP_ADDR (/healthz for
# sfd-probe), 9464 METRICS_ADDR.
EXPOSE 8080 9464 23231

ENTRYPOINT ["sfd-gitd"]

USER 1001
