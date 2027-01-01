# Trusted omni-tuf-signer
#
# The signer of the Omni TUF Registry: the only service that can use its online
# keys. It checks the votes of the builders before it signs. No other program of
# the registry is in this image.
# FIRST-PARTY (versions.json `firstParty`, ADR-008): no vendor image exists,
# so this file declares no crosscheck ARGs or label.
# PRIVATE SOURCE (versions.json `sources.omni-tuf-registry.private`, ADR-013): the source is
# fetched by scripts/fetch-private.sh in a step of its own; this build never
# sees the credential.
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
COPY src/omni-tuf-signer/ /src/

ENV CGO_ENABLED=0 \
    GOOS=linux \
    GOWORK=off \
    GOTOOLCHAIN=local \
    GOFLAGS=-mod=readonly

# Smoke tests: each binary runs to the first point where it proves that it works.
# Output is captured, not piped into grep -q (SIGPIPE under pipefail).
RUN set -euo pipefail; \
    go mod verify; \
    GOARCH="${TARGETARCH}" go build -trimpath -ldflags="-s -w" -o /out/omni-tuf-signer ./cmd/omni-tuf-signer; \
    for b in omni-tuf-signer; do \
      out="$(env -i /out/$b -h 2>&1 || true)"; \
      case "$out" in *"Usage of"*) ;; *) echo "$b did not print its usage: $out" >&2; exit 1 ;; esac; \
    done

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
      org.opencontainers.image.title="Trusted omni-tuf-signer" \
      org.opencontainers.image.description="The TUF signer of the Omni TUF Registry, built from source on trusted UBI9 Micro" \
      org.opencontainers.image.maintainer="Ryan Craig <ryan.craig@infrashift.io>" \
      org.opencontainers.image.vendor="Infrashift" \
      org.opencontainers.image.created="${BUILD_DATE}" \
      org.opencontainers.image.architecture="${TARGETARCH}" \
      io.infrashift.image.variant="ubi9-micro" \
      io.infrashift.build.recipe.revision="${GIT_COMMIT}" \
      io.infrashift.build.toolchain="${TOOLCHAIN_BASE}@${TOOLCHAIN_DIGEST}" \
      io.infrashift.build.ca.source="${CA_BASE}@${CA_DIGEST}" \
      io.infrashift.build.provenance-mode="first-party" \
      io.openshift.tags="omni-tuf-registry,tuf,signer,ubi9,vetted"

USER root

# Go's crypto/x509 probes a fixed path list. The bundle plus the two
# conventional symlinks covers Go, OpenSSL consumers and SSL_CERT_FILE.
COPY --from=certs /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
                  /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem

# ubi9-micro ships no /usr/share/zoneinfo. Without it time.LoadLocation()
# fails for anything but UTC.
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo

COPY --from=builder /out/omni-tuf-signer /usr/bin/omni-tuf-signer

# ubi9-micro has no shadow-utils, so the passwd entry is appended by hand.
# GID 0 plus `chmod g=u` keeps the image usable under OpenShift's arbitrary-UID
# SCC.
RUN set -euo pipefail; \
    test -s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem; \
    test "$(stat -c %s /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem)" -gt 100000; \
    printf 'omnituf:x:1001:0:Trusted omni-tuf-signer service account:/home/omnituf:/sbin/nologin\n' >> /etc/passwd; \
    mkdir -p /etc/pki/tls/certs /etc/ssl /home/omnituf; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/pki/tls/certs/ca-bundle.crt; \
    ln -sf /etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem /etc/ssl/cert.pem; \
    chown -R 1001:0 /home/omnituf; \
    chmod -R g=u /home/omnituf

ENV HOME=/home/omnituf \
    SSL_CERT_FILE=/etc/pki/ca-trust/extracted/pem/tls-ca-bundle.pem \
    TZ=UTC

WORKDIR /home/omnituf

# EXPOSE is metadata only.
EXPOSE 18093 18094

ENTRYPOINT ["omni-tuf-signer"]

USER 1001
