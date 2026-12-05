# Trusted sshadowforge
#
# The application image of SSHadowForge, infrashift's event-sourced Git forge.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
# PRIVATE SOURCE (versions.json `sources.sshadowforge.private`, ADR-013): the
# source and the private module github.com/infrashift/agentic-iam-controlplane
# are fetched by scripts/fetch-private.sh in a step of their own; this build
# never sees the credential, and runs with GOPROXY=off from the module cache
# that step downloaded.
#
# One image, eleven binaries, as the forge's Containerfile target
# `sshadowforge` ships them (its sfd-forgery test probe excepted):
#
#   sfd-gateway        the HTTP and SSH front door (the primary binary)
#   sfd-projector      projects the event log into the read model
#   sfd-migrate        the database migrations (a oneshot)
#   sfd-streams        creates the JetStream streams (a oneshot)
#   sfd-init           writes the TLS material of the stack (a oneshot)
#   sfd-probe          the health check of every service
#   sfd-keytool        converts SSH public keys and their hex traits
#   sfd-gatekeeper     the pre-receive hook
#   sfd-branch-update  the post-receive hook
#   sfd-pw-bridge      sends each published release to package-watcher
#   sfd-door           the outer door of the gateway and sfd-gitd: it sends
#                      each connection to the Unix socket of the service in
#                      /run/sfd-door, with a PROXY v2 header (forge ADR-0065)
#
# sfd-forgery publishes forged bus events for the forge's stack test. It is a
# test probe, and a trusted image ships no tool that forges events.
#
# The forge's compose starts each service with `command:` against an empty
# ENTRYPOINT. Here the ENTRYPOINT is sfd-gateway, as the policy requires one,
# so every other service sets `entrypoint:`.
#
# Three stages, as every build-track image:
#
#   builder - compiles from the pinned source COMMIT, offline. CGO_ENABLED=0
#             and -trimpath as the forge's scripts/build-images.sh. No -X: the
#             forge has no version variable (versions.json `noVersionSymbol`).
#   certs   - CA trust donor. ubi9-micro ships NO /etc/pki/ca-trust.
#   runtime - our trusted ubi9-micro. bash and coreutils, no package manager.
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
COPY src/sshadowforge/ /src/
# Every module go.mod needs, the private one included, downloaded by
# scripts/fetch-private.sh in the pinned toolchain image and verified against
# go.sum there. `go mod verify` checks the copy again before the build.
COPY src/.gomodcache/sshadowforge/ /go/pkg/mod/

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
#   sfd-gateway, sfd-projector, sfd-streams refuse to start without EVENT_BUS_SERVERS.
#   sfd-migrate refuses to start without POSTGRES_DSN.
#   sfd-init writes the TLS material of a stack into an empty directory.
#   sfd-probe and sfd-keytool print their usage.
#   sfd-gatekeeper accepts an empty push and refuses an unknown flag (exit 2).
#   sfd-branch-update without its settings emits nothing and exits 0, as a
#     post-receive hook must.
#   sfd-pw-bridge refuses to start without SFD_PW_BRIDGE_ROOT.
#   sfd-door refuses to start without routes.
RUN set -euo pipefail; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-gateway ./cmd/sfd-gateway; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-projector ./cmd/sfd-projector; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-migrate ./cmd/sfd-migrate; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-streams ./cmd/sfd-streams; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-init ./cmd/sfd-init; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-probe ./cmd/sfd-probe; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-keytool ./cmd/sfd-keytool; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-gatekeeper ./cmd/sfd-gatekeeper; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-branch-update ./cmd/sfd-branch-update; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-pw-bridge ./cmd/sfd-pw-bridge; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/sfd-door ./cmd/sfd-door; \
    for b in sfd-gateway sfd-projector sfd-streams; do \
      if out="$(env -i /out/$b 2>&1)"; then echo "$b started without its settings" >&2; exit 1; fi; \
      printf '%s\n' "$out"; \
      case "$out" in *"EVENT_BUS_SERVERS is unset"*) ;; *) echo "$b did not reach its config check" >&2; exit 1 ;; esac; \
    done; \
    if out="$(env -i /out/sfd-migrate 2>&1)"; then echo "sfd-migrate started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"POSTGRES_DSN is unset"*) ;; *) echo "sfd-migrate did not reach its config check" >&2; exit 1 ;; esac; \
    d="$(mktemp -d)"; out="$(env -i SFD_INIT_DIR="$d" /out/sfd-init 2>&1)"; \
    printf '%s\n' "$out"; \
    case "$out" in *"secrets ready"*) ;; *) echo "sfd-init did not write the secrets" >&2; exit 1 ;; esac; \
    test -s "$d/ca.crt"; rm -rf "$d"; \
    if out="$(/out/sfd-probe 2>&1)"; then echo "sfd-probe ran without a URL" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"usage: sfd-probe"*) ;; *) echo "sfd-probe did not print its usage" >&2; exit 1 ;; esac; \
    if out="$(/out/sfd-keytool 2>&1)"; then echo "sfd-keytool ran without a mode" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"exactly one of -hex or -ssh is required"*) ;; *) echo "sfd-keytool did not print its usage" >&2; exit 1 ;; esac; \
    /out/sfd-gatekeeper </dev/null; \
    rc=0; /out/sfd-gatekeeper -no-such-flag </dev/null 2>/dev/null || rc=$?; \
    test "$rc" -eq 2 || { echo "sfd-gatekeeper accepted an unknown flag (exit $rc)" >&2; exit 1; }; \
    out="$(env -i /out/sfd-branch-update </dev/null 2>&1)"; \
    printf '%s\n' "$out"; \
    case "$out" in *"not configured"*) ;; *) echo "sfd-branch-update did not reach its config check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-pw-bridge 2>&1)"; then echo "sfd-pw-bridge started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"SFD_PW_BRIDGE_ROOT is unset"*) ;; *) echo "sfd-pw-bridge did not reach its config check" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/sfd-door 2>&1)"; then echo "sfd-door started without routes" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"no routes"*) ;; *) echo "sfd-door did not reach its config check" >&2; exit 1 ;; esac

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
      org.opencontainers.image.title="Trusted sshadowforge" \
      org.opencontainers.image.description="The SSHadowForge gateway, projector, migrations, streams, init, probe, keytool, hooks, package-watcher bridge and door, built from source on trusted UBI9 Micro" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-micro" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="sshadowforge,git,forge,ubi9,vetted"

USER root

# Go's crypto/x509 probes a fixed path list. The bundle plus the two
# conventional symlinks covers Go, OpenSSL consumers and SSL_CERT_FILE.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# ubi9-micro ships no /usr/share/zoneinfo. Without it time.LoadLocation()
# fails for anything but UTC.
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/sfd-gateway /usr/bin/sfd-gateway
COPY --from=builder /out/sfd-projector /usr/bin/sfd-projector
COPY --from=builder /out/sfd-migrate /usr/bin/sfd-migrate
COPY --from=builder /out/sfd-streams /usr/bin/sfd-streams
COPY --from=builder /out/sfd-init /usr/bin/sfd-init
COPY --from=builder /out/sfd-probe /usr/bin/sfd-probe
COPY --from=builder /out/sfd-keytool /usr/bin/sfd-keytool
COPY --from=builder /out/sfd-gatekeeper /usr/bin/sfd-gatekeeper
COPY --from=builder /out/sfd-branch-update /usr/bin/sfd-branch-update
COPY --from=builder /out/sfd-pw-bridge /usr/bin/sfd-pw-bridge
COPY --from=builder /out/sfd-door /usr/bin/sfd-door

# ubi9-micro has no shadow-utils, so the passwd entry is appended by hand.
# GID 0 plus `chmod g=u` keeps the image usable under OpenShift's arbitrary-UID
# SCC. The forge's own image has no passwd entry; its compose runs every
# service as user 1001 with its state in volumes. /run/sfd-door belongs to
# 1001:0 with 0750, as in the forge's image: a new volume of the door
# sockets mounted there takes that owner (forge ADR-0065).
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'sfd:x:1001:0:Trusted sshadowforge service account:/home/sfd:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /etc/pki/tls/certs /etc/ssl /home/sfd; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; \
    chown -R 1001:0 /home/sfd; \
    chmod -R g=u /home/sfd; \
    mkdir -p /run/sfd-door; \
    chown 1001:0 /run/sfd-door; \
    chmod 0750 /run/sfd-door

ENV HOME=/home/sfd \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

WORKDIR /home/sfd

# EXPOSE is metadata only. 8080 is HTTP_ADDR of every service (the gateway's
# HTTP, and /healthz for sfd-probe); 9464 is METRICS_ADDR.
EXPOSE 8080 9464

ENTRYPOINT ["sfd-gateway"]

USER 1001
