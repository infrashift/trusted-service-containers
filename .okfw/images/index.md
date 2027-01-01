# images

<!-- okfw:generated — maintained by okfw; edits here are overwritten -->

## Concepts

* [Images overview](images-overview--01a1837da526.md) - One concept for each image in versions.json: what it is, its track, its trust class, and its open issues and waivers.
* [agentic-iam-controlplane](agentic-iam-controlplane--01a1f9e962c2.md) - The infrashift control plane for agent identity and access: control-plane, acp-deploy, ssh-bastion and acpctl, built first-party from a pinned infrashift commit onto ubi9-micro with the go1.27 toolchain.
* [chit](chit--01a1dbd53dc3.md) - The infrashift chat service: chitd and chit-reconcile with their CUE and SQL migrations, built first-party from a pinned infrashift commit onto ubi9-micro.
* [cuix-signer](cuix-signer--01a2cd13a919.md) - The TUF signer of cuix as a service, built first-party from a private pinned commit onto ubi9-micro.
* [dapr-placement](dapr-placement--01a183832e48.md) - The Dapr placement service for actors, built from the pinned Dapr source onto ubi9-micro in lockstep with daprd and dapr-scheduler.
* [dapr-scheduler](dapr-scheduler--01a183832e6e.md) - The Dapr scheduler, which keeps actor reminders and workflow state in embedded etcd, built from the pinned Dapr source onto ubi9-micro.
* [daprd](daprd--01a183832e23.md) - The Dapr sidecar, built with all components from the pinned Dapr source onto ubi9-micro in lockstep with the two Dapr control-plane images.
* [hydra](hydra--01a183832d9f.md) - Ory Hydra, the OAuth 2.0 and OpenID Connect server, built from the pinned Ory source onto ubi9-micro in lockstep with the Ory images.
* [keto](keto--01a183832dc0.md) - Ory Keto, the permission server, built CGO-free from the pinned Ory source onto ubi9-micro in lockstep with the Ory images.
* [keto-cue](keto-cue--01a1dbce4e47.md) - The infrashift fork of Ory Keto with CUE permission schemas, built first-party from a pinned infrashift commit onto ubi9-micro.
* [kratos](kratos--01a183832d7f.md) - Ory Kratos, the identity server, built from the pinned Ory source onto ubi9-micro in lockstep with the other three Ory images.
* [litellm](litellm--01a1df710394.md) - The LiteLLM proxy 1.109.1 from a hash-locked wheel set on the Python 3.12 of UBI; native python (ADR-010), refuses to start without LITELLM_MASTER_KEY, no Node.js, no database.
* [loki](loki--01a183832eba.md) - The Grafana Loki log store with the logcli client, built from source onto ubi9-micro; it joined in observe mode.
* [mssql](mssql--01a183832d44.md) - Microsoft SQL Server 2025 on RHEL 10, mirrored from MCR for amd64 only and verified with its Notary Project signature; trust class notation.
* [nats](nats--01a183832e00.md) - The NATS messaging server with JetStream, built from source onto ubi9-micro with our own config and the strongest binary cross-check anchor.
* [nexus3](nexus3--01a183832d26.md) - The Sonatype Nexus 3 repository manager, mirrored from Docker Hub on the 3.90 patch line with no verifiable signature; trust class none.
* [oathkeeper](oathkeeper--01a183832de0.md) - Ory Oathkeeper, the identity and access proxy, built from the pinned Ory source onto ubi9-micro in lockstep with the Ory images.
* [ollama](ollama--01a1dfaa6878.md) - Ollama for the HALO NVIDIA GPU nodes, mirrored from the DHI Debian 13 CUDA image with its DHI signature and attestations; trust class dhi (ADR-011).
* [omni-tuf-edge](omni-tuf-edge--01a2cd13a931.md) - Caddy with no routes for the read edge of the Omni TUF Registry, built first-party from a private pinned commit onto ubi9-micro.
* [omni-tuf-registry](omni-tuf-registry--01a2cd13a8db.md) - The ingestor, worker, symbol indexer, read proxy and bootstrap of the Omni TUF Registry, built first-party from a private pinned commit onto ubi9-micro.
* [omni-tuf-signer](omni-tuf-signer--01a2cd13a8c3.md) - The TUF signer of the Omni TUF Registry, alone in its image, built first-party from a private pinned commit onto ubi9-micro.
* [postgres](postgres--01a183832d06.md) - The PostgreSQL 16 database, mirrored from Docker Hardened Images in two variants for the hashistack collection; trust class dhi.
* [postgresql17](postgresql17--01a1dd2247ba.md) - PostgreSQL 17 from signed PGDG RPMs at pinned NEVRAs on our ubi9-minimal; package track, UID 26, the postgres env contract of the DHI image.
* [prometheus](prometheus--01a183832e94.md) - The Prometheus monitoring server with promtool and the prebuilt web UI of the vendor, built from source onto ubi9-micro.
* [prometheus-nats-exporter](prometheus-nats-exporter--01a183832f0f.md) - The Prometheus exporter for NATS monitoring endpoints, built from source onto ubi9-micro; PR #29 is the reason for the observe-is-not-a-pass rule.
* [seaweedfs](seaweedfs--01a183832ee2.md) - The SeaweedFS object store with an S3 gateway, the replacement for MinIO, built from source onto ubi9-micro; it joined in observe mode.
* [sshadowforge](sshadowforge--01a2246860da.md) - The application image of SSHadowForge: the gateway, projector, oneshots, probe, keytool and the two hooks, built first-party from a private pinned commit onto ubi9-micro with go1.27.
* [sshadowforge-build-agent](sshadowforge-build-agent--01a2cd13a902.md) - The build agent of SSHadowForge with cuix, built first-party from a private pinned commit onto ubi9-micro.
* [sshadowforge-git](sshadowforge-git--01a2246860db.md) - The git image of SSHadowForge: sfd-gitd, sfd-dispatcher, the two hooks and the probe with git-core and openssh-clients, built first-party from a private pinned commit onto ubi9-minimal.
* [sshadowforge-runner](sshadowforge-runner--01a2cd13a8ed.md) - The build runner of SSHadowForge with cuix, cuix-repo, git and ssh, built first-party from a private pinned commit onto ubi9-minimal.
* [traefik](traefik--01a183832cbc.md) - The traefik reverse proxy, mirrored from Docker Hardened Images with its DHI signature and attestations; trust class dhi.
* [valkey](valkey--01a1df5f8878.md) - Valkey 9.1 compiled with TLS from a pinned commit on UBI; native kind (ADR-010), UID 1001, protected mode on, persistence configurable off.
* [whoami](whoami--01a183832d61.md) - The traefik whoami echo server, a test backend, mirrored from Docker Hub on three platforms with no signature to verify; trust class none.

