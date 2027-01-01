---
x-okfw-id: "01a2b85d-e5e2-7407-bf76-db8c3e370d68"
title: "The etcd in dapr-scheduler serves a grpc-gateway v1 that has no fixed release"
type: "issue"
x-okfw-kind: "issue"
tags:
  - "issue"
  - "open"
  - "cve"
  - "waiver"
  - "dapr"
x-okfw-created: "2026-12-27T10:38:11-06:00"
x-okfw-timestamp: "2026-12-27T10:38:11-06:00"
description: "GHSA-6gx8-r37x-4vw8 (Critical) applies to code that dapr-scheduler runs, on an etcd client port that listens only on localhost in the known deployments."
---

# The etcd in dapr-scheduler serves a grpc-gateway v1 that has no fixed release

## Problem

dapr-scheduler embeds etcd v3.5. That etcd serves a `grpc-gateway` v1.16.0 mux on its client port. `GHSA-6gx8-r37x-4vw8` (Critical) applies to that mux, and v1 has no fixed release.

The advisory lets a `POST` request change its method with the `X-HTTP-Method-Override` header. Thus a request can pass a proxy that filters by method.

## Context

* The scheduler listens for etcd clients on `localhost:2379` by default. The option `--etcd-client-listen-address` changes the address.
* On 2026-12-27, a check of the deployment files found three deployments: the `artifact-governance` scheduler job, the `sshadowforge-workflow` job, and the demo pod of `cmdsp3`. None sets an etcd client option, and none publishes port 2379.
* The images that they pin listened on `127.0.0.1:2379` only, in a local run with the ports of each deployment. The check did not examine a live cluster.
* Only a container in the same network namespace can reach the port. No proxy filters that traffic.
* Waiver `EXC-2026-0059` accepts the finding until 2027-01-26.

WARNING: The waiver is not valid for a deployment that sets `--etcd-client-listen-address` to an address other than localhost.

## Acceptance criteria

- [ ] A dapr release in the track removes `grpc-gateway` v1, or stops the gateway of the embedded etcd, and a re-pin removes the waiver.
- [ ] Or, before 2027-01-26, a new review renews or removes the waiver.
