# Trusted agentic-iam-controlplane
#
# The infrashift control plane for agent identity and access: sessions,
# grants and the Day 2 console. Its Podman Quadlet deployment (its ISSUE-021
# and ADR-0022) runs this image.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
#
# One image, four binaries, as the repo's own deploy/Containerfile ships them:
#
#   control-plane  the server (the primary binary): the session API over
#                  mutual TLS (5681), the hooks (5680), the console (5682)
#                  and the health listener on 127.0.0.1:5683.
#   acp-deploy     the oneshot init-db and init units of the Quadlet render,
#                  and `acp-deploy probe`, the health check of each unit.
#   ssh-bastion    the reference SSH bastion (the repo's ADR-0017).
#   acpctl         the operator CLI.
#
# The migrations, the catalog and the Quadlet templates are go:embed-ed, so
# no runtime file ships. mcp-echo (a test upstream: a render with a test
# inventory runs it from the image), egress-ep and ssh-ep (Enforcement points
# beside the agents) are not built. A trusted image ships no test fixture.
#
# Three stages, and every one of them exists for a verified reason:
#
#   builder — compiles from the pinned source COMMIT. CGO_ENABLED=0 and
#             -trimpath as in the repo's reference build. The repo has no
#             go.work. The control plane has no version variable, so no -X
#             stamp is possible (versions.json `noVersionSymbol`); the module
#             version and vcs.revision are in the Go build info, which
#             internal/app/health.go reads.
#
#   certs   — CA trust donor. ubi9-micro ships NO /etc/pki/ca-trust.
#
#   runtime — our trusted ubi9-micro. bash and coreutils, no package manager.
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
# Placed in the build context by scripts/fetch-private.sh (the repository is
# private, ADR-013), which fetches the pinned COMMIT with scripts/fetch-source.sh
# and KEEPS .git, so `go version -m` carries vcs.revision and the module version
# v0.5.0. go.mod requires no private module, so the build downloads its public
# modules as every other Go image does; the credential never enters the build.
COPY src/agentic-iam-controlplane/ /src/

# GOTOOLCHAIN=local: build with the pinned toolchain image's compiler, never a
# downloaded one. go.mod asks for go 1.27.3 and names no toolchain, so the
# go1.27 toolchain pin must stay at or above 1.27.3; with an older compiler
# GOTOOLCHAIN=local refuses the build.
ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOWORK=off \
    GOTOOLCHAIN=local
# Smoke tests. No binary has a --version flag, so each one is run to the first
# point where it proves that it works:
#   control-plane refuses to start without its settings -- it ran its config load.
#   acp-deploy images prints the image names of a render -- its CLI and the
#     embedded Quadlet package load.
#   ssh-bastion refuses to start without its host key file.
#   acpctl without a command prints its usage.
# Output is captured, not piped into grep -q (SIGPIPE under pipefail).
RUN set -euo pipefail; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/control-plane ./cmd/control-plane; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/acp-deploy ./cmd/acp-deploy; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/ssh-bastion ./cmd/ssh-bastion; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/acpctl ./cmd/acpctl; \
    if out="$(env -i /out/control-plane 2>&1)"; then echo "control-plane started without its settings" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"ACP_API_ADDR is required"*) ;; *) echo "control-plane did not reach its config check" >&2; exit 1 ;; esac; \
    out="$(/out/acp-deploy images 2>&1)"; \
    printf '%s\n' "$out"; \
    case "$out" in *postgres*) ;; *) echo "acp-deploy images did not list the images of a render" >&2; exit 1 ;; esac; \
    if out="$(env -i /out/ssh-bastion 2>&1)"; then echo "ssh-bastion started without a host key" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"bad configuration"*) ;; *) echo "ssh-bastion did not reach its config check" >&2; exit 1 ;; esac; \
    if out="$(/out/acpctl 2>&1)"; then echo "acpctl ran without a command" >&2; exit 1; fi; \
    printf '%s\n' "$out"; \
    case "$out" in *"acpctl: use login, delegate, delegations, delegate-person, person-delegations, apply"*) ;; *) echo "acpctl did not print its usage" >&2; exit 1 ;; esac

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
      org.opencontainers.image.title="Trusted agentic-iam-controlplane" \
      org.opencontainers.image.description="The agentic-iam-controlplane server, its deploy tool, SSH bastion and operator CLI, built from source on trusted UBI9 Micro" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-micro" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="agentic-iam-controlplane,iam,ubi9,vetted"

USER root

# Go's crypto/x509 probes a fixed path list. The bundle plus the two
# conventional symlinks covers Go, OpenSSL consumers and SSL_CERT_FILE.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# ubi9-micro ships no /usr/share/zoneinfo. Without it time.LoadLocation()
# fails for anything but UTC.
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/control-plane /usr/bin/control-plane
COPY --from=builder /out/acp-deploy /usr/bin/acp-deploy
COPY --from=builder /out/ssh-bastion /usr/bin/ssh-bastion
COPY --from=builder /out/acpctl /usr/bin/acpctl

# ubi9-micro has no shadow-utils, so the passwd entry is appended by hand.
# GID 0 plus `chmod g=u` keeps the image usable under OpenShift's arbitrary-UID
# SCC. The Quadlet units run the image read-only with User=1001; the binaries
# write no file of their own.
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'acp:x:1001:0:Trusted agentic-iam-controlplane service account:/home/acp:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /etc/pki/tls/certs /etc/ssl /home/acp; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; \
    chown -R 1001:0 /home/acp; \
    chmod -R g=u /home/acp

ENV HOME=/home/acp \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

WORKDIR /home/acp

# EXPOSE is metadata only. Each port is above 1024, so USER 1001 needs no
# capability to bind it. The render sets the addresses; these are its defaults.
EXPOSE 5680 5681 5682

ENTRYPOINT ["control-plane"]

USER 1001
