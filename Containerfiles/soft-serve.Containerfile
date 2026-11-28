# Trusted Soft Serve
#
# Three stages, and every one of them exists for a verified reason:
#
#   builder — compiles `soft` from the pinned source COMMIT with the flags of
#             charmbracelet/meta goreleaser-soft-serve.yaml, the file that
#             soft-serve's .goreleaser.yml includes. The SQLite driver is
#             modernc.org/sqlite, pure Go, so CGO stays off.
#
#   certs   — CA trust donor, as on every build entry. Here the runtime base is
#             the same ubi9-minimal digest, so the copy is byte-identical to the
#             bundle the base already ships; the shape stays the one
#             scripts/lint-containerfiles.sh holds every build entry to.
#
#   runtime — our trusted ubi9-minimal, NOT ubi9-micro. soft-serve runs `git`
#             (pkg/git/service.go: exec.CommandContext(ctx, "git") for
#             upload-pack, receive-pack and upload-archive), and the hooks it
#             writes into every repository are `#!/usr/bin/env bash` scripts.
#             ubi9-micro has bash but no package manager and no git. The
#             runtime stage installs versions.json build.runtimePackages
#             (git-core) from the Red Hat signed UBI repositories, with the
#             gpgcheck=1 that the base's ubi.repo sets.
#
# scripts/lint-containerfiles.sh enforces the invariants.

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
ARG SOURCE_DATE
ARG TARGETARCH

WORKDIR /src
# Placed in the build context by scripts/fetch-source.sh (pinned COMMIT, tag
# asserted to resolve to it).
COPY src/soft-serve/ /src/

# GOTOOLCHAIN=local: go.mod asks for go 1.26.6 (its toolchain line suggests
# go1.26.10), and the pinned go1.26 image satisfies both. `local` makes a
# future go.mod that wants more fail the build instead of silently downloading
# an unpinned compiler. The vendor built v0.12.4 with go1.27.3, which is one
# reason the cross-check is best-effort.
ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOTOOLCHAIN=local

# Version is the ref WITH its v (goreleaser passes v{{.Version}}; the vendor
# binary prints `soft version v0.12.4 (52ba4c8)`). CommitSHA is the full commit,
# and the binary prints its first 7 characters. CommitDate is goreleaser's
# {{.CommitDate}}: the commit date in UTC, RFC 3339 with Z, never wall-clock.
#
# -trimpath is ours; the vendor build does not pass it. -s -w is the vendor's.
# The --version check fails the build if a -X stamp did not land.
RUN set -euo pipefail; \
    COMMIT_DATE="$(date -u -d "${SOURCE_DATE}" +%Y-%m-%dT%H:%M:%SZ)"; \
    GOARCH="${TARGETARCH}" go build -trimpath \
      -ldflags="-s -w \
        -X main.Version=${SOURCE_VERSION} \
        -X main.CommitSHA=${SOURCE_REF} \
        -X main.CommitDate=${COMMIT_DATE}" \
      -o /out/soft ./cmd/soft ; \
    v="$(/out/soft --version)"; echo "$v"; \
    case "$v" in *" ${SOURCE_VERSION} ("*) ;; *) echo "version stamp missing" >&2; exit 1 ;; esac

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
ARG CROSSCHECK_IMAGE
ARG CROSSCHECK_DIGEST
ARG IMAGE_VERSION
ARG BUILD_DATE
ARG TARGETARCH
ARG GIT_COMMIT
ARG RUNTIME_PACKAGES

# The first five are REQUIRED by .github/pdp/policies.rego on the build track.
LABEL org.opencontainers.image.source="${SOURCE_URL}" \
      org.opencontainers.image.revision="${SOURCE_REF}" \
      org.opencontainers.image.version="${SOURCE_VERSION}" \
      io.infrashift.image.upstream.digest="${UPSTREAM_DIGEST}" \
      io.infrashift.image.upstream.source="${UPSTREAM_BASE}" \
      org.opencontainers.image.title="Trusted Soft Serve" \
      org.opencontainers.image.description="Soft Serve self-hosted Git server, built from source on trusted UBI9 Minimal with git from the signed UBI repositories" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.licenses="MIT" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-minimal" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.crosscheck.image="${CROSSCHECK_IMAGE}@${CROSSCHECK_DIGEST}" \
      io.infrashift.build.runtime.packages="${RUNTIME_PACKAGES}" \
      io.openshift.tags="soft-serve,git,scm,ubi9,vetted"

USER root

# The bundle is copied BEFORE the upgrade: if the upgrade moves
# ca-certificates, its scriptlet regenerates the extracted bundle, and the
# newer one is what ships.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# Upgrade the base, then install exactly versions.json build.runtimePackages,
# both from the Red Hat signed UBI repositories that the base configures
# (gpgcheck=1). No other repository exists here. git-core and not git: RHEL's
# git pulls perl and the git-send-email/git-svn subcommands that the server
# never runs.
RUN set -euo pipefail; \
    microdnf -y --nodocs --setopt=install_weak_deps=0 upgrade; \
    microdnf -y --nodocs --setopt=install_weak_deps=0 install ${RUNTIME_PACKAGES}; \
    microdnf clean all; \
    rm -rf /var/cache/yum /var/cache/dnf

# The tzdata RPM in ubi9-minimal ships no /usr/share/zoneinfo (verified
# 2026-11-28: the RPM is installed, the directory is absent). The other build
# entries take it from the toolchain stage, and so does this one.
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/soft /usr/bin/soft
COPY --from=builder /src/LICENSE /usr/share/licenses/soft-serve/LICENSE

# Passwd entry appended (ubi9-minimal has no shadow-utils). GID 0 plus
# `chmod g=u` keeps the image usable under OpenShift's arbitrary-UID SCC.
# /soft-serve is upstream's data path: `soft serve` writes config.yaml, the SSH
# host keys, the SQLite database, the hooks and the repositories there on
# first start, so it must be writable by UID 1001 or by group 0.
# /usr/local/bin/soft is upstream's install path, kept as a symlink.
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'soft:x:1001:0:Trusted Soft Serve service account:/soft-serve:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /etc/pki/tls/certs /etc/ssl /soft-serve /usr/local/bin; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; \
    ln -sf /usr/bin/soft /usr/local/bin/soft; \
    chown -R 1001:0 /soft-serve; \
    chmod -R g=u /soft-serve

ENV HOME=/soft-serve \
    SOFT_SERVE_DATA_PATH=/soft-serve \
    CI=1 \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

WORKDIR /soft-serve

# The runtime smoke test, as the service user. git is on PATH, and `soft serve`
# starts on an empty data path, writes its state there, and listens on its SSH
# and HTTP ports. A throwaway data path under /tmp, so nothing of it ships.
USER 1001
RUN set -euo pipefail; \
    test "$(id -u):$(id -g)" = "1001:0"; \
    git --version; \
    soft --version; \
    smoke="$(mktemp -d)"; \
    SOFT_SERVE_DATA_PATH="$smoke" HOME="$smoke" soft serve > "$smoke.log" 2>&1 & pid=$!; \
    up=0; \
    for _ in $(seq 1 100); do \
      if (echo > /dev/tcp/127.0.0.1/23231) 2>/dev/null && (echo > /dev/tcp/127.0.0.1/23232) 2>/dev/null; then up=1; break; fi; \
      sleep 0.1; \
    done; \
    kill "$pid"; wait "$pid" || true; \
    test "$up" = 1 || { cat "$smoke.log" >&2; echo "soft serve did not listen on 23231 and 23232" >&2; exit 1; }; \
    test -s "$smoke/soft-serve.db"; \
    test -s "$smoke/config.yaml"; \
    test -s "$smoke/ssh/soft_serve_host_ed25519"; \
    rm -rf "$smoke" "$smoke.log"; \
    echo "runtime smoke: git present; soft serve listened as UID 1001 and wrote its data path"

# EXPOSE is metadata only. 23231 SSH, 23232 HTTP, 23233 stats (upstream binds
# it to localhost by default), 9418 git daemon: all above 1024, so USER 1001
# needs no capability to bind them.
EXPOSE 23231 23232 23233 9418

# Repositories, the database and the SSH host keys. Without a persistent mount
# every restart starts a new, empty forge with a new host key.
VOLUME /soft-serve

ENTRYPOINT ["soft", "serve"]

USER 1001
