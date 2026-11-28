package tsc.pdp

# ===========================================================================
# Trusted Service Containers -- Policy Decision Point
#
# ONE file. ONE package. There are no other .rego files in this repository and
# there must never be. The reference repo (trusted-base-oci-images) carried six
# orphaned policy files that contradicted the live one; two of them would have
# denied every image had anything ever evaluated them.
# scripts/check-no-orphan-rego.sh keeps this true.
#
# ---------------------------------------------------------------------------
# TWO ENTRYPOINTS
#
#   data.tsc.pdp.repo_decision   Scope: the repository. Secret scanning,
#                                versions.json schema, track anchoring,
#                                exception-register hygiene. Once per PR.
#
#   data.tsc.pdp.decision        Scope: one leg. Handles BOTH tracks.
#                                Mirror legs are one {service, variant} over a
#                                whole multi-arch index; build legs are one
#                                {service, arch}.
#
# ---------------------------------------------------------------------------
# ONE CVE GATE, FOR EVERY IMAGE, REGARDLESS OF TRUST CLASS OR TRACK
#
#   Critical                       -> blocking
#   High with fix_state "fixed"    -> blocking (actionable: a newer upstream
#                                     digest or base bump clears it)
#   High with no available fix     -> recorded (non-blocking; no action we
#                                     control clears it, and blocking would
#                                     gate every image on a vendor's backport
#                                     schedule rather than on anything we own)
#
# A blocking finding is waived ONLY by an entry in the committed exception
# register that names it, carries a justification, and has not expired as of
# input.evaluated_at. Waived findings surface in a distinct `waived` state.
# They are never silently dropped.
#
# ---------------------------------------------------------------------------
# TRUST CLASS DRIVES SIGNATURE VERIFICATION ONLY. NEVER CVE POLICY.
#
#   dhi       Docker Hardened Images. MUST verify against the pinned copy of
#             registry.scout.docker.com/keyring/dhi/latest.pub.
#   internal  Our own ubi9-micro / ubi9-minimal from the sibling repo. MUST
#             verify against that repo's committed release public key.
#   none      nexus3, and the official Ory/Dapr images we cross-check a binary
#             hash against. Confirmed unverifiable: `cosign download signature
#             oryd/kratos:v26.2.0` yields Cert:false, Chain:false -- a keyed
#             signature whose public key the vendor does not publish. Records
#             "not-applicable"; carries no CVE relief whatsoever.
#   sigstore  A keyless Sigstore signature (Fulcio certificate, Rekor entry),
#             e.g. openbao-ubi. MUST verify OFFLINE against the committed,
#             TUF-pinned copy of the Sigstore public-good trusted root, with the
#             OIDC issuer from a closed set and an anchored identity regex from
#             versions.json. The live root is compared only to surface rotation.
#
# Grep for `trust_class` before merging any change to this file and confirm it
# appears in no CVE rule.
#
# ---------------------------------------------------------------------------
# DETERMINISM
#
# time.now_ns() is called NOWHERE in this file, including in the repo gate.
# Every temporal comparison uses input.evaluated_at, supplied by the caller.
# Re-running the gate on the same input a year later yields byte-identical
# output, which is what makes a signed verdict worth signing.
#
# ---------------------------------------------------------------------------
# FAIL-CLOSED CONTRACT. Read this before editing anything below.
#
#   1. NUMBERS. `> 0` against a missing or non-numeric value is *undefined* in
#      Rego, which is silently non-violating. Every numeric field has a
#      companion is_number() guard. Never rely on the comparison alone.
#
#   2. ENUMS. Every enum is read through object.get() with a "<missing>"
#      sentinel and tested against a closed set. Unknown or absent violates.
#
#   3. EQUALITY. When two fields must match, each side gets a *different*
#      sentinel default, so "both absent" compares unequal and denies rather
#      than trivially matching.
#
#   4. NEGATION. Never write `not <thing_is_bad>`. An undefined helper makes
#      `not` true, which fails open. Define the *positive* predicate and
#      negate that, so an undefined helper denies.
#
#   5. EXCEPTIONS. data.exceptions can only ever move a finding from
#      `blocking` to `waived`. No integrity, signature, attestation, track or
#      label rule consults it. This is structural: `waiver_for` is referenced
#      in exactly one place in this file.
# ===========================================================================

# ---------------------------------------------------------------------------
# Closed vocabularies
# ---------------------------------------------------------------------------

missing := "<missing>"

tracks := {"mirror", "build", "package", "native"}

# The tracks whose images WE build, and therefore label and base on a pinned
# base image. `build` compiles a pinned Go source commit; `package` installs
# signed RPMs at pinned NEVRAs (ADR-009); `native` compiles a pinned source
# commit on a pinned UBI builder (ADR-010). All carry the five required labels
# and all must land on the base that versions.json pins. Each reads its
# integrity block from input.<track>, so the shared rules below never confuse
# them.
built_tracks := {"build", "package", "native"}

# The legs that compile a pinned source commit share the source-ref rules
# below: every build leg, and a native leg of language c. A native python leg
# has no commit; its lock rules take that place. An unknown language matches
# neither and denies through NATIVE_LANGUAGE_INVALID and
# NATIVE_PROVENANCE_NOT_RECORDED.
compiles_source if track == "build"

compiles_source if {
	track == "native"
	object.get(input, ["native", "language"], missing) == "c"
}

# input.build.<field> on the build track, input.package.<field> on the package
# track, input.native.<field> on the native track. Only called where
# `track in built_tracks` holds.
built_field(field, fallback) := object.get(input, [track, field], fallback)

trust_classes := {"dhi", "none", "internal", "notation", "sigstore"}

# Three distinct states. Never collapse to a boolean.
#   verified        verification ran and succeeded, against the correct key
#   failed          verification ran and did NOT succeed -- fatal for EVERY
#                   class including `none`. A class may decline to verify;
#                   it may not verify and lose.
#   not-applicable  verification was not attempted because the class does not
#                   support it. Honoured ONLY where required is false.
signature_states := {"verified", "failed", "not-applicable"}

attestation_states := {"present", "absent", "not-applicable"}

enforcement_modes := {"enforce", "observe"}

class_requires_signature := {"dhi": true, "internal": true, "none": false, "notation": true, "sigstore": true}

# The exact key material each class must have verified against. An image that
# verified against the wrong key is not verified. `none` has no entry, so
# claiming `verified` for it is a contradiction and denies below.
class_keyring := {
	"dhi": ".github/pdp/keyring/dhi-latest.pub",
	"internal": ".github/pdp/public-keys/upstream/trusted-base-images-release.pub",
}

# `notation` is a signature FORMAT, not a vendor: each Notary-signed image
# names its own vendored root in versions.json (`keyring`), which the review
# actor re-reads from the CODEOWNERS-gated checkout and passes as
# image.keyring. The path must live under the keyring directory as a .crt.
# Absent gets a sentinel that can never equal a recorded verified_with.
notation_keyring_pattern := `^\.github/pdp/keyring/[A-Za-z0-9._-]+\.crt$`

expected_keyring := k if {
	k := class_keyring[trust_class]
}

expected_keyring := k if {
	trust_class == "notation"
	k := object.get(input, ["image", "keyring"], "<keyring-absent>")
}

# `sigstore` is keyless: the "key" is the Sigstore trusted root (Fulcio CAs,
# Rekor and CT log keys). Each image names the committed root it verified
# against in versions.json (`keyring`), a .json under the keyring directory.
# The same sentinel model as notation applies.
sigstore_keyring_pattern := `^\.github/pdp/keyring/[A-Za-z0-9._-]+\.json$`

# A closed set. Each new OIDC issuer is a policy decision with its own PR.
sigstore_issuers := {"https://token.actions.githubusercontent.com"}

expected_keyring := k if {
	trust_class == "sigstore"
	k := object.get(input, ["image", "keyring"], "<keyring-absent>")
}

# `notation` (Notary Project, used by mssql) verifies the vendor's x509 signature
# chain to a vendored root; Microsoft publishes no SBOM or provenance referrer,
# so attestations are not required of it.
# `sigstore` (openbao-ubi) publishes a signature referrer and no SBOM or
# provenance referrer, so attestations are not required of it either.
class_requires_attestations := {"dhi": true, "internal": true, "none": false, "notation": false, "sigstore": false}

required_attestation_kinds := {"sbom", "provenance"}

# Labels required on BUILT images only. Five labels, every one of which our own
# build sets. Contrast the reference's labels.rego, which demanded nine
# including io.openshift.expose-services that no image set -- it would have
# denied every image, which is why nothing ever evaluated it.
#
# MIRRORED images have NO label requirement. We do not add labels to a mirrored
# image; that would change its digest. Vendor labels stay untouched and our
# provenance lives in an attestation instead.
required_build_labels := {
	"org.opencontainers.image.source",
	"org.opencontainers.image.revision",
	"org.opencontainers.image.version",
	"io.infrashift.image.upstream.digest",
	"io.infrashift.image.upstream.source",
}

public_destination_prefixes := {
	"ghcr.io/infrashift/trusted-service-containers/development/",
	"ghcr.io/infrashift/trusted-service-containers/trusted/",
	"ghcr.io/infrashift/trusted-service-containers/quarantine/",
}

# ADR-013. An image built from a private source goes only here, into packages
# that GHCR reports private; a public image never goes here.
private_destination_prefixes := {
	"ghcr.io/infrashift/trusted-service-containers/development-private/",
	"ghcr.io/infrashift/trusted-service-containers/trusted-private/",
	"ghcr.io/infrashift/trusted-service-containers/quarantine-private/",
}

allowed_destination_prefixes := public_destination_prefixes | private_destination_prefixes

# A private Go module that a private source requires (ADR-013). Keep in step
# with PRIVATE_MODULE_RE in scripts/private-source.sh.
private_module_pattern := `^github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$`

# Uniform for every image. Trust class does not lengthen or shorten it.
max_exception_days := 90

min_justification_chars := 40

expiry_warning_days := 14

# Credential-shaped keys must never appear in an attestation we publish. The
# reference published a live sigstore-audience OIDC token at
# provenance.internalParameters.oidcToken as a public referrer on every image.
secret_key_pattern := `(?i)(token|secret|password|passwd|credential|authorization|bearer|private[-_]?key)`

ns_per_day := 86400000000000

# ---------------------------------------------------------------------------
# Safe accessors
# ---------------------------------------------------------------------------

track := object.get(input, ["track"], missing)

trust_class := object.get(input, ["upstream", "trust_class"], missing)

signature_state := object.get(input, ["upstream", "signature"], missing)

verified_with := object.get(input, ["upstream", "verified_with"], missing)

image_key := object.get(input, ["image", "key"], missing)

variant := object.get(input, ["image", "variant"], missing)

enforcement := object.get(input, ["image", "enforcement"], "enforce")

image_id := sprintf("%s/%s", [image_key, variant])

attestation_state(kind) := object.get(input, ["upstream", "attestations", kind], missing)

label(name) := object.get(input, ["image", "labels", name], missing)

is_digest(s) if {
	is_string(s)
	startswith(s, "sha256:")
	count(s) == 71
}

# Deliberately NOT defaulted. A default would make every `expiry > default`
# comparison succeed, which fails open. Undefined here means no exception can
# apply to anything, and INPUT_TIMESTAMP_INVALID fires.
evaluated_at_ns := ns if {
	ns := time.parse_rfc3339_ns(object.get(input, ["evaluated_at"], ""))
	ns > 0
}

evaluated_at_str := object.get(input, ["evaluated_at"], missing)

numeric_scan_fields := [
	"critical_count",
	"high_count",
	"medium_count",
	"low_count",
	"fixable_critical_count",
	"fixable_high_count",
]

# Undefined -- not zero -- when absent or non-numeric. Every use is paired with
# the INPUT_SCAN_FIELD_MALFORMED rule.
scan_count(field) := n if {
	n := object.get(input, ["scan_results", field], null)
	is_number(n)
}

# ===========================================================================
# EXCEPTIONS
# ===========================================================================
# Loaded via `opa eval --data .github/pdp/exceptions.yaml`, whose top-level
# `exceptions:` key lands at data.exceptions. If the file fails to load,
# data.exceptions is undefined, the default [] applies, and nothing is waived.

default exception_list := []

exception_list := data.exceptions if is_array(data.exceptions)

# --- Validity: all positive predicates, so undefined => does not waive ------

exception_has_required_fields(exc) if {
	is_string(exc.id)
	is_string(exc.image)
	is_string(exc.variant)
	is_string(exc.package)
	is_string(exc.owner)
	is_string(exc.ticket)
	is_string(exc.issued)
	is_string(exc.expires)
	is_array(exc.cves)
	count(exc.cves) > 0
	every c in exc.cves { is_string(c) }
}

# MANDATORY and substantive. "n/a", "", or a bare "false positive" fails here.
exception_has_justification(exc) if {
	is_string(exc.justification)
	count(trim_space(exc.justification)) >= min_justification_chars
}

exception_dates_parse(exc) if {
	time.parse_rfc3339_ns(exc.issued)
	time.parse_rfc3339_ns(exc.expires)
}

# The maximum lifetime is enforced in policy, not left to reviewer discipline.
exception_window_valid(exc) if {
	issued := time.parse_rfc3339_ns(exc.issued)
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry > issued
	expiry - issued <= max_exception_days * ns_per_day
}

# Deterministic: compares against the caller-supplied evaluated_at, never a
# wall clock. If evaluated_at_ns is undefined this is undefined, so nothing is
# waived.
exception_unexpired(exc) if {
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry > evaluated_at_ns
}

# A structurally valid exception. MISSING `expires` or MISSING/short
# `justification` fails here, so such an entry waives NOTHING -- and it also
# raises EXCEPTION_INVALID below so the author finds out why.
exception_valid(exc) if {
	exception_has_required_fields(exc)
	exception_has_justification(exc)
	exception_dates_parse(exc)
	exception_window_valid(exc)
}

# --- Scope matching --------------------------------------------------------

exception_variant_matches(exc) if exc.variant == variant

exception_variant_matches(exc) if exc.variant == "*"

exception_covers(exc, f) if {
	some c in exc.cves
	c == f.id
}

exception_package_matches(exc, _) if exc.package == "*"

exception_package_matches(exc, f) if exc.package == f.package

# The ONLY bridge between the exception register and the gate. If you find
# yourself calling this from a rule that is not about a CVE finding, stop.
waiver_for(f) := exc if {
	some exc in exception_list
	exc.image == image_key
	exception_variant_matches(exc)
	exception_covers(exc, f)
	exception_package_matches(exc, f)
	exception_valid(exc)
	exception_unexpired(exc)
}

# ===========================================================================
# FINDINGS -- the three-state machine
# ===========================================================================
# input.scan_results.findings carries EVERY Critical and High grype match,
# unfiltered. Classification happens here, not in the jq that built the input,
# so the gate logic lives in one reviewable place.

raw_findings := object.get(input, ["scan_results", "findings"], null)

findings := [f |
	some f in raw_findings
	is_string(f.id)
	is_string(f.severity)
	is_string(f.fix_state)
	is_string(f.package)
]

# ONE gate for every image. No trust class appears in these two rules, and none
# ever should.
gate_relevant(f) if f.severity == "Critical"

gate_relevant(f) if {
	f.severity == "High"
	f.fix_state == "fixed"
}

classify(f) := c if {
	gate_relevant(f)
	exc := waiver_for(f)
	c := {
		"id": f.id, "severity": f.severity, "fix_state": f.fix_state,
		"package": f.package, "state": "waived",
		"waiver_id": exc.id, "waiver_expires": exc.expires,
		"waiver_owner": exc.owner, "waiver_ticket": exc.ticket,
	}
}

# Positive predicate, then negated: an undefined waiver_for leaves the finding
# blocking, which is the safe direction.
classify(f) := c if {
	gate_relevant(f)
	not waiver_for(f)
	c := {
		"id": f.id, "severity": f.severity, "fix_state": f.fix_state,
		"package": f.package, "state": "blocking",
	}
}

classify(f) := c if {
	not gate_relevant(f)
	c := {
		"id": f.id, "severity": f.severity, "fix_state": f.fix_state,
		"package": f.package, "state": "recorded",
	}
}

classified_findings := [classify(f) | some f in findings]

findings_in(state) := [c | some c in classified_findings; c.state == state]

blocking_findings := findings_in("blocking")

waived_findings := findings_in("waived")

recorded_findings := findings_in("recorded")

# ===========================================================================
# LEG GATE -- fail-closed input validation
# ===========================================================================

violations contains v if {
	not track in tracks
	v := {"code": "INPUT_TRACK_UNKNOWN", "value": track, "message": sprintf("input.track %q is not one of %v. Denying.", [track, tracks])}
}

violations contains v if {
	not trust_class in trust_classes
	v := {"code": "INPUT_TRUST_CLASS_UNKNOWN", "value": trust_class, "message": sprintf("upstream.trust_class %q is not one of %v. An unrecognised or missing class denies. Denying.", [trust_class, trust_classes])}
}

violations contains v if {
	not signature_state in signature_states
	v := {"code": "INPUT_SIGNATURE_STATE_UNKNOWN", "value": signature_state, "message": sprintf("upstream.signature %q is not one of %v. Denying.", [signature_state, signature_states])}
}

violations contains v if {
	some kind in {"sbom", "provenance", "vex"}
	not attestation_state(kind) in attestation_states
	v := {"code": "INPUT_ATTESTATION_STATE_UNKNOWN", "kind": kind, "value": attestation_state(kind), "message": sprintf("upstream.attestations.%v is %q, not one of %v. Denying.", [kind, attestation_state(kind), attestation_states])}
}

violations contains v if {
	not enforcement in enforcement_modes
	v := {"code": "INPUT_ENFORCEMENT_UNKNOWN", "value": enforcement, "message": sprintf("image.enforcement %q is not one of %v. Denying.", [enforcement, enforcement_modes])}
}

violations contains v if {
	not is_string(image_key)
	v := {"code": "INPUT_IMAGE_KEY_MISSING", "message": "image.key is missing or not a string. Denying."}
}

violations contains v if {
	not is_string(variant)
	v := {"code": "INPUT_VARIANT_MISSING", "message": "image.variant is missing or not a string. Denying."}
}

# Without a parseable evaluated_at no exception can be evaluated and no
# decision is reproducible. Both are fatal.
violations contains v if {
	not evaluated_at_ns
	v := {"code": "INPUT_TIMESTAMP_INVALID", "value": evaluated_at_str, "message": "input.evaluated_at is missing or not RFC3339. Exception expiry cannot be evaluated deterministically. Denying."}
}

violations contains v if {
	some field in numeric_scan_fields
	not is_number(object.get(input, ["scan_results", field], null))
	v := {"code": "INPUT_SCAN_FIELD_MALFORMED", "field": field, "message": sprintf("scan_results.%v is missing or not a number. Denying.", [field])}
}

violations contains v if {
	not is_array(raw_findings)
	v := {"code": "INPUT_FINDINGS_MALFORMED", "message": "scan_results.findings is missing or not an array. Denying."}
}

violations contains v if {
	is_array(raw_findings)
	count(raw_findings) != count(findings)
	v := {"code": "INPUT_FINDING_MALFORMED", "message": sprintf("%v of %v entries in scan_results.findings lack a string id/severity/fix_state/package. Denying.", [count(raw_findings) - count(findings), count(raw_findings)])}
}

# The list and the counts must tell the same story. Catches a truncated list, a
# buggy jq filter, and anyone hand-editing an input document.
violations contains v if {
	c := scan_count("critical_count")
	h := scan_count("high_count")
	count(findings) != c + h
	v := {"code": "INPUT_FINDINGS_INCONSISTENT", "message": sprintf("scan_results.findings holds %v entries but critical_count + high_count is %v. findings must carry every Critical and every High, unfiltered. Denying.", [count(findings), c + h])}
}

violations contains v if {
	not is_digest(object.get(input, ["image", "destination_digest"], null))
	v := {"code": "INPUT_DIGEST_MALFORMED", "field": "image.destination_digest", "message": "image.destination_digest is not a sha256: digest. Denying."}
}

# ===========================================================================
# LEG GATE -- upstream signature verification
# ===========================================================================
# This is the ONLY place trust_class does any work.

# Fatal for every class, including `none`.
violations contains v if {
	signature_state == "failed"
	v := {"code": "UPSTREAM_SIGNATURE_FAILED", "message": sprintf("Signature verification was attempted for %v and did not succeed. A class may decline to verify; it may not verify and lose. Denying.", [image_id])}
}

# The fail-open hole that `none` could otherwise open, closed.
violations contains v if {
	signature_state == "not-applicable"
	class_requires_signature[trust_class] == true
	v := {"code": "UPSTREAM_SIGNATURE_REQUIRED", "trust_class": trust_class, "expected_keyring": expected_keyring, "message": sprintf("Trust class %q requires a verified signature against %v, but the reported state is not-applicable. Verification was skipped where it is mandatory. Denying.", [trust_class, expected_keyring])}
}

# Verified against the WRONG key is not verified. Without this rule, anyone who
# can influence the verification step could point cosign at a key they control
# and still report `verified`.
violations contains v if {
	signature_state == "verified"
	class_requires_signature[trust_class] == true
	expected := expected_keyring
	verified_with != expected
	v := {"code": "UPSTREAM_KEYRING_MISMATCH", "expected": expected, "actual": verified_with, "message": sprintf("Trust class %q must verify against %v but the recorded keyring was %q. Denying.", [trust_class, expected, verified_with])}
}

# A class declared unverifiable in versions.json cannot report `verified`. The
# contradiction means versions.json is wrong, and a wrong trust declaration is
# exactly what this gate exists to catch.
violations contains v if {
	signature_state == "verified"
	class_requires_signature[trust_class] == false
	v := {"code": "UPSTREAM_TRUST_CLASS_CONTRADICTION", "trust_class": trust_class, "message": sprintf("versions.json declares trust class %q (unverifiable) but the pipeline reports signature state `verified`. Either the class is stale or the verification is bogus. Denying.", [trust_class])}
}

violations contains v if {
	class_requires_attestations[trust_class] == true
	some kind in required_attestation_kinds
	attestation_state(kind) != "present"
	v := {"code": "UPSTREAM_ATTESTATION_MISSING", "kind": kind, "state": attestation_state(kind), "message": sprintf("Trust class %q requires an upstream %v attestation; the state is %q. Either --referrers did not carry it across or upstream stopped publishing it. Denying.", [trust_class, kind, attestation_state(kind)])}
}

# TOFU-every-time is not a trust model. The workflow fetches the live keyring
# and compares it against the committed copy under .github/pdp/keyring/, which
# is CODEOWNERS-gated. An upstream key rotation therefore becomes a visible,
# reviewed pull request rather than a silent substitution.
# Different sentinels on each side so "both absent" denies.
violations contains v if {
	trust_class == "dhi"
	fetched := object.get(input, ["upstream", "keyring_fetched_sha256"], "<fetched-absent>")
	pinned := object.get(input, ["upstream", "keyring_pinned_sha256"], "<pinned-absent>")
	fetched != pinned
	v := {"code": "DHI_KEYRING_DRIFT", "fetched": fetched, "pinned": pinned, "message": sprintf("Live DHI keyring digest %v does not match the committed copy %v. Upstream may have rotated its signing key. Review and update .github/pdp/keyring/dhi-latest.pub in a PR. Denying.", [fetched, pinned])}
}

# A notation image whose declared keyring is not a vendored .crt under the
# keyring directory has nothing the repo gate protects; the leg-side check
# closes the gap if the repo gate was somehow bypassed.
violations contains v if {
	trust_class == "notation"
	not regex.match(notation_keyring_pattern, expected_keyring)
	v := {"code": "NOTATION_KEYRING_PATH_INVALID", "keyring": expected_keyring, "message": sprintf("Trust class notation must verify against a vendored root under .github/pdp/keyring/ (*.crt); versions.json declares %q. Denying.", [expected_keyring])}
}

# Same model for the Notary Project root: the vendor serves the root CA over its
# PKI endpoint, the workflow fetches it and compares against the committed root certificate.
violations contains v if {
	trust_class == "notation"
	fetched := object.get(input, ["upstream", "keyring_fetched_sha256"], "<fetched-absent>")
	pinned := object.get(input, ["upstream", "keyring_pinned_sha256"], "<pinned-absent>")
	fetched != pinned
	v := {"code": "NOTATION_ROOT_DRIFT", "fetched": fetched, "pinned": pinned, "message": sprintf("Live Notary root CA digest %v does not match the committed copy %v. The vendor may have rotated its root. Review and update the root certificate under .github/pdp/keyring/ in a PR. Denying.", [fetched, pinned])}
}

# A sigstore image must verify against a committed root under the keyring
# directory; the leg-side check closes the gap if the repo gate was bypassed.
violations contains v if {
	trust_class == "sigstore"
	not regex.match(sigstore_keyring_pattern, expected_keyring)
	v := {"code": "SIGSTORE_KEYRING_PATH_INVALID", "keyring": expected_keyring, "message": sprintf("Trust class sigstore must verify against a committed trusted root under .github/pdp/keyring/ (*.json); versions.json declares %q. Denying.", [expected_keyring])}
}

# The workflow reads the sha256 of the live trusted root from the Sigstore TUF
# metadata and compares it with the committed copy, so a root rotation (new
# Fulcio CA, new log key) arrives as a reviewed PR. Different sentinels on
# each side so "both absent" denies.
violations contains v if {
	trust_class == "sigstore"
	fetched := object.get(input, ["upstream", "keyring_fetched_sha256"], "<fetched-absent>")
	pinned := object.get(input, ["upstream", "keyring_pinned_sha256"], "<pinned-absent>")
	fetched != pinned
	v := {"code": "SIGSTORE_ROOT_DRIFT", "fetched": fetched, "pinned": pinned, "message": sprintf("Live Sigstore trusted root digest %v does not match the committed copy %v. Sigstore may have rotated a CA or a log key. Fetch the root with a TUF client, review it, and update the root under .github/pdp/keyring/ in a PR. Denying.", [fetched, pinned])}
}

# ===========================================================================
# LEG GATE -- destination, common to both tracks
# ===========================================================================

destination_allowed(dest) if {
	some p in allowed_destination_prefixes
	startswith(dest, p)
}

violations contains v if {
	dest := object.get(input, ["image", "destination_repo"], missing)
	not destination_allowed(dest)
	v := {"code": "DESTINATION_NAMESPACE_INVALID", "value": dest, "message": sprintf("Destination %q is not under a permitted namespace %v. Denying.", [dest, allowed_destination_prefixes])}
}

# ===========================================================================
# LEG GATE -- the private source path (ADR-013)
#
# The review actor reads `private_source` from the checked-out versions.json
# and `package_visibility` live from the GHCR API, never from the evidence.
# Both are closed: an absent or unknown value denies.
# ===========================================================================

private_source := object.get(input, ["image", "private_source"], missing)

private_destination(dest) if {
	some p in private_destination_prefixes
	startswith(dest, p)
}

violations contains v if {
	not private_source in {true, false}
	v := {"code": "PRIVATE_SOURCE_FLAG_INVALID", "value": private_source, "message": "image.private_source is missing or not a boolean. The review actor must say whether versions.json declares the source private. Denying."}
}

violations contains v if {
	private_source == true
	dest := object.get(input, ["image", "destination_repo"], missing)
	not private_destination(dest)
	v := {"code": "PRIVATE_SOURCE_PUBLIC_DESTINATION", "value": dest, "message": sprintf("The source is private, but the image is in %q, which is not under a -private namespace %v. A private image never goes to a public package. Denying.", [dest, private_destination_prefixes])}
}

violations contains v if {
	private_source == false
	dest := object.get(input, ["image", "destination_repo"], missing)
	private_destination(dest)
	v := {"code": "PUBLIC_SOURCE_PRIVATE_DESTINATION", "value": dest, "message": sprintf("The source is public, but the image is in the private namespace %q. Public images go to the public namespaces. Denying.", [dest])}
}

violations contains v if {
	private_source == true
	vis := object.get(input, ["image", "package_visibility"], missing)
	vis != "private"
	v := {"code": "PRIVATE_PACKAGE_NOT_PRIVATE", "value": vis, "message": sprintf("The source is private, but GHCR reports the package visibility %q, not \"private\". Make the package private before the image is reviewed. Denying.", [vis])}
}

violations contains v if {
	some key, _ in object.get(input, ["published_attestation_keys"], {})
	regex.match(secret_key_pattern, key)
	v := {"code": "ATTESTATION_PREDICATE_LEAK", "key": key, "message": sprintf("Attestation predicate contains a credential-shaped key %q. Strip it before publishing. Denying.", [key])}
}

# ===========================================================================
# TRACK: mirror
# ===========================================================================
# Assertion: pinned_digest == source_digest == destination_digest, and the full
# multi-arch index landed intact. This is the content-addressed replacement for
# the reference repo's io.infrashift.image.upstream.digest label -- stronger,
# because it is a fact anyone can re-derive rather than a claim we assert.

violations contains v if {
	track == "mirror"
	some field in ["pinned_digest", "source_digest"]
	not is_digest(object.get(input, ["mirror", field], null))
	v := {"code": "INPUT_DIGEST_MALFORMED", "field": sprintf("mirror.%v", [field]), "message": sprintf("mirror.%v is not a sha256: digest. Denying.", [field])}
}

violations contains v if {
	track == "mirror"
	pinned := object.get(input, ["mirror", "pinned_digest"], "<pin-absent>")
	resolved := object.get(input, ["mirror", "source_digest"], "<resolved-absent>")
	pinned != resolved
	v := {"code": "PIN_MISMATCH", "pinned": pinned, "resolved": resolved, "message": sprintf("versions.json pins %v but the upstream tag now resolves to %v. Either the tag moved or the pin is wrong. Denying.", [pinned, resolved])}
}

violations contains v if {
	track == "mirror"
	src := object.get(input, ["mirror", "source_digest"], "<source-absent>")
	dst := object.get(input, ["image", "destination_digest"], "<dest-absent>")
	src != dst
	v := {"code": "MIRROR_DIGEST_DRIFT", "source": src, "destination": dst, "message": sprintf("Mirrored digest %v does not equal source digest %v. The copy was not content-preserving. Check that regctl image copy ran with --referrers, that the INDEX (not a platform child manifest) was copied, and that nothing re-tagged or re-annotated the manifest. Denying.", [dst, src])}
}

violations contains v if {
	track == "mirror"
	pinned_repo := object.get(input, ["mirror", "pinned_source_repo"], "<pin-absent>")
	actual_repo := object.get(input, ["mirror", "source_repo"], "<actual-absent>")
	pinned_repo != actual_repo
	v := {"code": "UPSTREAM_REPO_MISMATCH", "message": sprintf("Mirrored from %v but versions.json declares %v. Denying.", [actual_repo, pinned_repo])}
}

# An index that lost a platform in transit is a broken mirror even though its
# digest would also have changed. Belt and braces, and it produces a far clearer
# message than a bare digest mismatch.
violations contains v if {
	track == "mirror"
	src_platforms := object.get(input, ["mirror", "source_platforms"], ["<source-absent>"])
	dst_platforms := object.get(input, ["mirror", "destination_platforms"], ["<dest-absent>"])
	sort(src_platforms) != sort(dst_platforms)
	v := {"code": "INDEX_PLATFORM_DRIFT", "source_platforms": sort(src_platforms), "destination_platforms": sort(dst_platforms), "message": sprintf("Source index advertises %v but the destination advertises %v. Copy the index, never a platform child manifest. Denying.", [sort(src_platforms), sort(dst_platforms)])}
}

violations contains v if {
	track == "mirror"
	declared := object.get(input, ["mirror", "declared_platforms"], ["<declared-absent>"])
	actual := object.get(input, ["mirror", "destination_platforms"], ["<dest-absent>"])
	sort(declared) != sort(actual)
	v := {"code": "PLATFORM_SET_MISMATCH", "message": sprintf("versions.json declares platforms %v but the mirrored index carries %v. An upstream silently dropping an architecture must not produce a green build. Denying.", [sort(declared), sort(actual)])}
}

# --- Track constraint ------------------------------------------------------
# `track_constraint` is an anchored RE2 pattern the pinned tag must match. It is
# the machine-readable form of "this image follows the 3.90 patch line".
# Widening it is a policy change, not a digest bump -- hence versions.json sits
# behind @infrashift/security-admins.

tag_within_track if {
	regex.match(object.get(input, ["mirror", "track_constraint"], missing), object.get(input, ["mirror", "resolved_tag"], missing))
}

violations contains v if {
	track == "mirror"
	not tag_within_track
	v := {"code": "TRACK_VIOLATION", "track_constraint": object.get(input, ["mirror", "track_constraint"], missing), "resolved_tag": object.get(input, ["mirror", "resolved_tag"], missing), "message": sprintf("Resolved tag %q does not match the declared track %q. A move off-track is a version-line change and needs an explicit review, not an automated bump. Denying.", [object.get(input, ["mirror", "resolved_tag"], missing), object.get(input, ["mirror", "track_constraint"], missing)])}
}

# ===========================================================================
# TRACK: build
# ===========================================================================
# Assertion: the base-image digest recorded in the built image's
# io.infrashift.image.upstream.digest label equals the base digest pinned in
# versions.json, and the source revision equals the pinned commit. The label
# cross-check is the build-track analogue of the mirror track's digest chain --
# it is what stops a build silently landing on a stale or substituted base.

violations contains v if {
	track in built_tracks
	some name in required_build_labels
	label(name) == missing
	v := {"code": "BUILD_LABEL_MISSING", "label": name, "message": sprintf("Built image is missing required label %v. Denying.", [name])}
}

violations contains v if {
	track in built_tracks
	some name in required_build_labels
	label(name) != missing
	trim_space(label(name)) == ""
	v := {"code": "BUILD_LABEL_EMPTY", "label": name, "message": sprintf("Built image label %v is present but empty -- the classic symptom of a pre-FROM ARG not re-declared after FROM. Denying.", [name])}
}

violations contains v if {
	track in built_tracks
	not is_digest(built_field("base_image_digest", null))
	v := {"code": "INPUT_DIGEST_MALFORMED", "field": sprintf("%v.base_image_digest", [track]), "message": sprintf("%v.base_image_digest is not a sha256: digest. Denying.", [track])}
}

# The label and the observed base digest must agree. If they diverge, either the
# label was hand-written or the build did not use the base it claims.
violations contains v if {
	track in built_tracks
	labelled := object.get(input, ["image", "labels", "io.infrashift.image.upstream.digest"], "<label-absent>")
	observed := built_field("base_image_digest", "<observed-absent>")
	labelled != observed
	v := {"code": "BUILD_LABEL_DIGEST_DISAGREES", "labelled": labelled, "observed": observed, "message": sprintf("Label io.infrashift.image.upstream.digest says %v but the build recorded base digest %v. Denying.", [labelled, observed])}
}

# ...and both must equal the pin.
violations contains v if {
	track in built_tracks
	pinned := built_field("pinned_base_digest", "<pin-absent>")
	observed := built_field("base_image_digest", "<observed-absent>")
	pinned != observed
	v := {"code": "BUILD_BASE_DIGEST_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins base digest %v but the image was built on %v. Bump the pin deliberately or rebuild on the pinned base. Denying.", [pinned, observed])}
}

violations contains v if {
	track in built_tracks
	pinned := built_field("pinned_base_repo", "<pin-absent>")
	actual := built_field("base_image_repo", "<actual-absent>")
	pinned != actual
	v := {"code": "BUILD_BASE_REPO_MISMATCH", "message": sprintf("Built on %v but versions.json pins base repo %v. Denying.", [actual, pinned])}
}

# The check that gives the build track its meaning: the review actor
# independently confirms the artifact was built from the reviewed source pin.
violations contains v if {
	compiles_source
	pinned := built_field("pinned_source_ref", "<pin-absent>")
	actual := built_field("source_revision", "<actual-absent>")
	pinned != actual
	v := {"code": "BUILD_SOURCE_REF_MISMATCH", "pinned": pinned, "actual": actual, "message": sprintf("versions.json pins source ref %v but the build used %v. Denying.", [pinned, actual])}
}

# A git tag or branch is not a pin -- it can be moved or force-pushed. Build
# and native entries pin a 40-character commit SHA.
violations contains v if {
	compiles_source
	ref := built_field("source_revision", missing)
	not regex.match(`^[0-9a-f]{40}$`, ref)
	v := {"code": "BUILD_SOURCE_REF_NOT_PINNED", "value": ref, "message": sprintf("%v.source_revision %q is not a 40-character commit SHA. Tags and branches move; commits do not. Denying.", [track, ref])}
}

violations contains v if {
	compiles_source
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.revision"], "<label-absent>")
	actual := built_field("source_revision", "<actual-absent>")
	labelled != actual
	v := {"code": "BUILD_REVISION_LABEL_DISAGREES", "message": sprintf("Label org.opencontainers.image.revision says %v but the build recorded revision %v. Denying.", [labelled, actual])}
}

# --- Dual provenance: recorded, never gated --------------------------------
# The build records BOTH the hash of the binary it built from source AND the
# hash of the binary extracted from the vendor's official image. Go builds are
# rarely bit-reproducible, so a MISMATCH IS NOT A VIOLATION and must never be
# made one. See .ai/skills/dual-provenance.md.
#
# What IS gated is that the observation was recorded at all, and recorded
# well-formed. A build that quietly skips the comparison must not pass as though
# it performed one.

# The ONLY way past this rule without a comparison is the first-party mode
# below, and only when EVERY one of its conditions holds. `not` is applied to
# the POSITIVE predicate first_party_mode_valid, so an undefined or partly
# satisfied predicate keeps this rule firing (contract point 4).
violations contains v if {
	track == "build"
	object.get(input, ["build", "dual_provenance", "performed"], false) != true
	not first_party_mode_valid
	v := {"code": "DUAL_PROVENANCE_NOT_RECORDED", "message": "build.dual_provenance.performed is not true and no valid first-party declaration applies. The from-source / official-image binary hash comparison is a mandatory recorded observation. Denying."}
}

violations contains v if {
	track == "build"
	object.get(input, ["build", "dual_provenance", "performed"], false) == true
	some field in ["from_source_sha256", "official_image_sha256"]
	not regex.match(`^[0-9a-f]{64}$`, object.get(input, ["build", "dual_provenance", field], ""))
	v := {"code": "DUAL_PROVENANCE_MALFORMED", "field": field, "message": sprintf("build.dual_provenance.%v is missing or not a 64-hex sha256. Denying.", [field])}
}

violations contains v if {
	track == "build"
	object.get(input, ["build", "dual_provenance", "performed"], false) == true
	not is_digest(object.get(input, ["build", "dual_provenance", "official_image_digest"], null))
	v := {"code": "DUAL_PROVENANCE_MALFORMED", "field": "official_image_digest", "message": "build.dual_provenance.official_image_digest is not a sha256: digest. Denying."}
}

# The reference image must be the one versions.json pins, or the comparison is
# against something nobody reviewed.
violations contains v if {
	track == "build"
	object.get(input, ["build", "dual_provenance", "performed"], false) == true
	pinned := object.get(input, ["build", "pinned_crosscheck_digest"], "<pin-absent>")
	used := object.get(input, ["build", "dual_provenance", "official_image_digest"], "<used-absent>")
	pinned != used
	v := {"code": "DUAL_PROVENANCE_REFERENCE_UNPINNED", "pinned": pinned, "used": used, "message": sprintf("Cross-check compared against %v but versions.json pins %v. Denying.", [used, pinned])}
}

# --- First-party build mode: no vendor binary exists -----------------------
# Our own services (infrashift/*) have no vendor image to compare against: we
# ARE the vendor. versions.json declares that explicitly with
# `firstParty: {noVendorBinary: true, reason}` IN PLACE OF `crosscheck`. Three
# properties keep the mode from becoming a way to skip the comparison:
#
#   1. Absence never means first-party. A build entry without `crosscheck`
#      and without a valid declaration still hits DUAL_PROVENANCE_NOT_RECORDED.
#   2. Only a source under https://github.com/infrashift/ may declare it.
#      Otherwise anyone could mark a vendor image first-party.
#   3. The review actor re-derives declared, crosscheck_pinned, reason and
#      source_url from the CHECKED-OUT versions.json, never from the evidence
#      bundle. Only evidence_mode and built_source_url come from the build
#      actor: they are what it REPORTS it did, and they must agree with what
#      versions.json declares.
#
# The binary hash we built is still recorded (from_source_sha256), so the
# change-over-time signal of ADR-004 survives without a vendor reference.

first_party_source_pattern := `^https://github\.com/infrashift/[A-Za-z0-9][A-Za-z0-9._-]*$`

min_first_party_reason_chars := 40

first_party_reason_valid(r) if {
	is_string(r)
	count(trim_space(r)) >= min_first_party_reason_chars
}

first_party_declared if object.get(input, ["build", "first_party", "declared"], false) == true

# What versions.json declares. Absent or false gives the STRICT mode, as an
# absent `enforcement` gives `enforce`.
declared_provenance_mode := "first-party" if {
	first_party_declared
} else := "vendor-crosscheck"

# Positive predicate: every condition of the mode holds. Each condition also
# has its own rule below, so the verdict says WHICH one failed; this predicate
# is what DUAL_PROVENANCE_NOT_RECORDED negates.
first_party_mode_valid if {
	track == "build"
	first_party_declared
	object.get(input, ["build", "first_party", "crosscheck_pinned"], true) == false
	regex.match(first_party_source_pattern, object.get(input, ["build", "first_party", "source_url"], missing))
	first_party_reason_valid(object.get(input, ["build", "first_party", "reason"], missing))
	object.get(input, ["build", "first_party", "source_url"], "<pin-absent>") == object.get(input, ["build", "first_party", "built_source_url"], "<built-absent>")
	object.get(input, ["build", "first_party", "evidence_mode"], "<evidence-mode-absent>") == "first-party"
	object.get(input, ["build", "dual_provenance", "performed"], "<performed-absent>") == false
	regex.match(`^[0-9a-f]{64}$`, object.get(input, ["build", "dual_provenance", "from_source_sha256"], ""))
}

# The build actor reports the mode it ran in; versions.json (re-read by the
# review actor) declares the mode it must run in. Different sentinels, so an
# absent report never matches.
violations contains v if {
	track == "build"
	reported := object.get(input, ["build", "first_party", "evidence_mode"], "<evidence-mode-absent>")
	declared_provenance_mode != reported
	v := {"code": "PROVENANCE_MODE_MISMATCH", "declared": declared_provenance_mode, "reported": reported, "message": sprintf("versions.json declares provenance mode %q but the build evidence reports %q. The build actor cannot choose the mode. Denying.", [declared_provenance_mode, reported])}
}

violations contains v if {
	track == "build"
	first_party_declared
	url := object.get(input, ["build", "first_party", "source_url"], missing)
	not regex.match(first_party_source_pattern, url)
	v := {"code": "FIRST_PARTY_SOURCE_NOT_INFRASHIFT", "source_url": url, "message": sprintf("versions.json declares this image first-party, but its source %q is not under https://github.com/infrashift/. Only our own sources have no vendor binary. Denying.", [url])}
}

violations contains v if {
	track == "build"
	first_party_declared
	not first_party_reason_valid(object.get(input, ["build", "first_party", "reason"], missing))
	v := {"code": "FIRST_PARTY_REASON_MISSING", "message": sprintf("versions.json declares this image first-party without a reason of at least %v characters. Denying.", [min_first_party_reason_chars])}
}

violations contains v if {
	track == "build"
	first_party_declared
	object.get(input, ["build", "first_party", "crosscheck_pinned"], true) != false
	v := {"code": "FIRST_PARTY_WITH_CROSSCHECK", "message": "versions.json declares this image first-party and also pins a crosscheck reference, or the review did not state that it pins none. The two modes exclude each other. Denying."}
}

violations contains v if {
	track == "build"
	first_party_declared
	pinned := object.get(input, ["build", "first_party", "source_url"], "<pin-absent>")
	built := object.get(input, ["build", "first_party", "built_source_url"], "<built-absent>")
	pinned != built
	v := {"code": "FIRST_PARTY_SOURCE_URL_DISAGREES", "pinned": pinned, "built": built, "message": sprintf("versions.json pins source %v but the provenance says the build used %v. The first-party claim covers the pinned source only. Denying.", [pinned, built])}
}

violations contains v if {
	track == "build"
	first_party_declared
	object.get(input, ["build", "dual_provenance", "performed"], false) != true
	not regex.match(`^[0-9a-f]{64}$`, object.get(input, ["build", "dual_provenance", "from_source_sha256"], ""))
	v := {"code": "DUAL_PROVENANCE_MALFORMED", "field": "from_source_sha256", "message": "A first-party build records no vendor hash, but it must still record a 64-hex sha256 of the binary it built. Denying."}
}

# ===========================================================================
# TRACK: package
# ===========================================================================
# A package image installs signed RPMs at pinned NEVRAs from one pinned
# repository onto our base (ADR-009). It answers P-TSC-4 for software that a
# vendor ships as signed packages: no compiler runs, so there is no binary to
# cross-check, and the provenance is the package set instead:
#
#   the base image      shared rules above (BUILD_BASE_*, BUILD_LABEL_*)
#   the repository      PACKAGE_REPO_MISMATCH, PACKAGE_GPGCHECK_DISABLED
#   the key             PACKAGE_KEY_FINGERPRINT_MISMATCH, PACKAGE_KEY_SHA256_MISMATCH
#   the pinned NEVRAs   PACKAGE_NEVRA_NOT_INSTALLED, PACKAGE_NEVRA_NOT_VERIFIED,
#                       PACKAGE_SIGNATURE_UNVERIFIED, PACKAGE_UNPINNED_FROM_REPO,
#                       PACKAGE_SIGNATURE_SET_INCOMPLETE
#
# Where each value comes from (scripts/review-leg.sh):
#
#   pinned_*          the CHECKED-OUT versions.json, re-read by the review
#                     actor. Never the evidence bundle.
#   repo_url, gpgcheck, repo_gpgcheck, key_sha256, key_fingerprint,
#   installed_nevras  re-derived LIVE from the image on GHCR by the review
#                     actor: the repository file and the key file it carries,
#                     and its rpm database through syft.
#   verified_nevras, signatures, base_image_*
#                     the build actor's signed evidence: what `rpm -q` said
#                     inside the image, and the base the build used. The
#                     review cannot run rpm, so these are observations it
#                     holds against the pins, as it does build.source_revision.
#
# PACKAGE_VERIFICATION_NOT_RECORDED negates the POSITIVE predicate
# package_mode_valid, which repeats every condition. A deleted or weakened
# specific rule therefore still denies (contract point 4).

# NAME-VERSION-RELEASE.ARCH. Name may contain '-'; version and release may not.
nevra_pattern := `^([A-Za-z0-9][A-Za-z0-9._+-]*)-([0-9][A-Za-z0-9._+~^]*)-([A-Za-z0-9._+~^]+)\.(x86_64|aarch64|noarch)$`

nevra_parts(n) := m if {
	is_string(n)
	m := regex.find_all_string_submatch_n(nevra_pattern, n, 1)[0]
}

# VERSION-RELEASE of a NEVRA: what `track` bounds and what the revision label
# carries.
nevra_vr(n) := concat("-", [p[2], p[3]]) if p := nevra_parts(n)

# For messages and comparisons that must still fire when the NEVRA is
# malformed: an undefined value inside a rule body silences the rule.
nevra_vr_or_absent(n) := vr if {
	vr := nevra_vr(n)
} else := "<vr-absent>"

package_field(f, fallback) := object.get(input, ["package", f], fallback)

pinned_nevras := ns if {
	ns := package_field("pinned_nevras", null)
	is_array(ns)
} else := []

pinned_nevra_set := {n | some n in pinned_nevras}

installed_nevra_set := {n | some n in package_field("installed_nevras", [])}

verified_nevra_set := {n | some n in package_field("verified_nevras", [])}

package_signatures := ss if {
	ss := package_field("signatures", null)
	is_array(ss)
} else := []

# The long key ID that every pinned RPM header must name: the last 16 hex
# characters of the pinned v4 fingerprint, lower-case as rpm prints it.
# Undefined for a malformed fingerprint, so nothing can match it.
pinned_key_id := lower(substring(fp, 24, 16)) if {
	fp := package_field("pinned_key_fingerprint", missing)
	regex.match(`^[0-9A-F]{40}$`, fp)
}

reported_key_id := k if {
	k := pinned_key_id
} else := missing

package_signed_by_pinned_key(n) if {
	some s in package_signatures
	s.nevra == n
	lower(s.key_id) == pinned_key_id
}

# A recorded signature is acceptable when it is NOT the pinned key, or when
# the package it covers is pinned. Written positively, so an undefined key ID
# makes every package with a signature fail the second clause.
package_signature_allowed(s) if lower(s.key_id) != pinned_key_id

package_signature_allowed(s) if s.nevra in pinned_nevra_set

package_signature_wellformed(s) if {
	is_string(s.nevra)
	is_string(s.key_id)
}

package_pins_wellformed if {
	count(pinned_nevras) > 0
	every n in pinned_nevras {
		nevra_parts(n)
	}
	regex.match(`^[0-9A-F]{40}$`, package_field("pinned_key_fingerprint", ""))
	regex.match(`^[0-9a-f]{64}$`, package_field("pinned_key_sha256", ""))
	regex.match(`^https://`, package_field("pinned_repo_url", ""))
	is_string(package_field("pinned_version", null))
}

package_evidence_wellformed if {
	is_array(package_field("installed_nevras", null))
	is_array(package_field("verified_nevras", null))
	is_array(package_field("signatures", null))
	every s in package_signatures {
		package_signature_wellformed(s)
	}
}

# The build's signature list covers exactly the packages the review sees in
# the live image. Otherwise the build actor could leave a package out of the
# list and PACKAGE_UNPINNED_FROM_REPO would never see it.
package_signature_set_complete if {
	count(installed_nevra_set) > 0
	{s.nevra | some s in package_signatures} == installed_nevra_set
}

package_mode_valid if {
	track == "package"
	object.get(input, ["package", "verification", "performed"], false) == true
	package_pins_wellformed
	package_evidence_wellformed
	package_field("pinned_repo_url", "<pin-absent>") == package_field("repo_url", "<observed-absent>")
	package_field("gpgcheck", missing) == "1"
	package_field("repo_gpgcheck", missing) == "1"
	package_field("pinned_key_fingerprint", "<pin-absent>") == package_field("key_fingerprint", "<observed-absent>")
	package_field("pinned_key_sha256", "<pin-absent>") == package_field("key_sha256", "<observed-absent>")

	# "n is installed" is not repeated here: every pinned n must carry a
	# recorded signature, and the recorded set must equal the installed set
	# (package_signature_set_complete), so it follows. The deliberate-break run
	# found the repeated condition was not load-bearing.
	every n in pinned_nevras {
		n in verified_nevra_set
		package_signed_by_pinned_key(n)
	}
	every s in package_signatures {
		package_signature_allowed(s)
	}
	package_signature_set_complete
}

violations contains v if {
	track == "package"
	not package_mode_valid
	v := {"code": "PACKAGE_VERIFICATION_NOT_RECORDED", "message": "The package provenance is not complete: the repository, the key, and every pinned NEVRA (installed, verified with rpm -q, signed by the pinned key) must all agree with the checked-out versions.json. The specific violations say which part failed. Denying."}
}

violations contains v if {
	track == "package"
	not package_pins_wellformed
	v := {"code": "PACKAGE_PIN_MALFORMED", "message": "The review passed no well-formed package pins: pinned_nevras must be a non-empty list of NAME-VERSION-RELEASE.ARCH, with a 40-hex key fingerprint, a sha256 of the key file, an https repository and a version. Denying."}
}

violations contains v if {
	track == "package"
	not package_evidence_wellformed
	v := {"code": "PACKAGE_EVIDENCE_MALFORMED", "message": "package.installed_nevras, package.verified_nevras and package.signatures must be lists, and each signature must name a nevra and a key_id. Denying."}
}

violations contains v if {
	track == "package"
	pinned := package_field("pinned_repo_url", "<pin-absent>")
	observed := package_field("repo_url", "<observed-absent>")
	pinned != observed
	v := {"code": "PACKAGE_REPO_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins repository %v but the image's repository file names %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "package"
	some f in ["gpgcheck", "repo_gpgcheck"]
	package_field(f, missing) != "1"
	v := {"code": "PACKAGE_GPGCHECK_DISABLED", "field": f, "value": package_field(f, missing), "message": sprintf("The image's repository file sets %v=%v. Every package and the repository metadata must verify against the pinned key. Denying.", [f, package_field(f, missing)])}
}

violations contains v if {
	track == "package"
	pinned := package_field("pinned_key_fingerprint", "<pin-absent>")
	observed := package_field("key_fingerprint", "<observed-absent>")
	pinned != observed
	v := {"code": "PACKAGE_KEY_FINGERPRINT_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins key fingerprint %v but the key in the image has %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "package"
	pinned := package_field("pinned_key_sha256", "<pin-absent>")
	observed := package_field("key_sha256", "<observed-absent>")
	pinned != observed
	v := {"code": "PACKAGE_KEY_SHA256_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins key file sha256 %v but the key file in the image has %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "package"
	some n in pinned_nevras
	not n in installed_nevra_set
	v := {"code": "PACKAGE_NEVRA_NOT_INSTALLED", "nevra": n, "message": sprintf("versions.json pins %v but the rpm database of the live image does not hold it at that NEVRA. Denying.", [n])}
}

violations contains v if {
	track == "package"
	some n in pinned_nevras
	not n in verified_nevra_set
	v := {"code": "PACKAGE_NEVRA_NOT_VERIFIED", "nevra": n, "message": sprintf("The build evidence does not record `rpm -q` finding %v at exactly that NEVRA. Denying.", [n])}
}

violations contains v if {
	track == "package"
	some n in pinned_nevras
	not package_signed_by_pinned_key(n)
	v := {"code": "PACKAGE_SIGNATURE_UNVERIFIED", "nevra": n, "expected_key_id": reported_key_id, "message": sprintf("%v has no recorded header signature by the pinned key. Denying.", [n])}
}

violations contains v if {
	track == "package"
	some s in package_signatures
	not package_signature_allowed(s)
	v := {"code": "PACKAGE_UNPINNED_FROM_REPO", "nevra": object.get(s, "nevra", missing), "message": sprintf("%v is signed by the pinned repository key but is not pinned. Every package from the repository must be pinned by NEVRA. Denying.", [object.get(s, "nevra", missing)])}
}

violations contains v if {
	track == "package"
	not package_signature_set_complete
	v := {"code": "PACKAGE_SIGNATURE_SET_INCOMPLETE", "recorded": count(package_signatures), "installed": count(installed_nevra_set), "message": "The build recorded signatures for a different set of packages than the review finds in the live image. Denying."}
}

violations contains v if {
	track == "package"
	pinned := package_field("pinned_version", "<pin-absent>")
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.version"], "<label-absent>")
	pinned != labelled
	v := {"code": "PACKAGE_VERSION_LABEL_DISAGREES", "pinned": pinned, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.version says %v but versions.json pins version %v. Denying.", [labelled, pinned])}
}

violations contains v if {
	track == "package"
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.revision"], "<label-absent>")
	some n in pinned_nevras
	nevra_vr_or_absent(n) != labelled
	v := {"code": "PACKAGE_REVISION_LABEL_DISAGREES", "nevra": n, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.revision says %v but the pinned %v has another version-release. Denying.", [labelled, n])}
}

violations contains v if {
	track == "package"
	pinned := package_field("pinned_repo_url", "<pin-absent>")
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.source"], "<label-absent>")
	pinned != labelled
	v := {"code": "PACKAGE_SOURCE_LABEL_DISAGREES", "pinned": pinned, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.source says %v but versions.json pins repository %v. Denying.", [labelled, pinned])}
}

# ===========================================================================
# TRACK: native
# ===========================================================================
# A native image is built on a pinned UBI builder, with the compiler or the
# interpreter from the Red Hat signed UBI repositories, onto our base
# (ADR-010). Language `c` compiles a pinned source commit (Valkey). Language
# `python` installs a committed hash-locked wheel set into a venv (LiteLLM);
# its rules are in the second half of this section. The provenance of `c` is:
#
#   the runtime base    shared rules above (BUILD_BASE_*, BUILD_LABEL_*)
#   the source commit   shared rules above (BUILD_SOURCE_REF_*,
#                       BUILD_REVISION_LABEL_DISAGREES), NATIVE_SOURCE_*
#   the builder         NATIVE_BUILDER_DIGEST_MISMATCH, NATIVE_BUILDER_REPO_MISMATCH
#   the archive         NATIVE_ARCHIVE_SHA256_MISMATCH, NATIVE_ARCHIVE_URL_MISMATCH,
#                       NATIVE_ARCHIVE_TREE_MISMATCH
#   our binary          NATIVE_BINARY_HASH_MALFORMED
#
# There is NO vendor binary comparison: the vendor builds on another
# distribution with another compiler and glibc, so a mismatch is certain and
# proves nothing (ADR-004). The hash of our binary is the change detector.
#
# Where each value comes from (scripts/review-leg.sh):
#
#   pinned_*, language   the CHECKED-OUT versions.json, re-read by the review
#                        actor. Never the evidence bundle.
#   source_revision, source_url, base_image_*, builder_image_*
#                        the build actor's signed SLSA provenance.
#   archive_*, from_source_sha256
#                        the build actor's signed native-verification.json:
#                        what scripts/fetch-archive.sh measured and the hash
#                        of the binary in the pushed image.
#
# NATIVE_PROVENANCE_NOT_RECORDED negates the POSITIVE predicate
# native_mode_valid, which repeats every condition. A deleted or weakened
# specific rule therefore still denies (contract point 4).

native_languages := {"c", "python"}

native_field(f, fallback) := object.get(input, ["native", f], fallback)

native_language := native_field("language", missing)

# The pins and conditions every language shares: the builder and the version.
native_common_pins_wellformed if {
	native_language in native_languages
	regex.match(`^https://`, native_field("pinned_source_url", ""))
	is_digest(native_field("pinned_builder_digest", null))
	is_string(native_field("pinned_builder_repo", null))
	is_string(native_field("pinned_version", null))
}

native_pins_wellformed if {
	native_language == "c"
	native_common_pins_wellformed
	regex.match(`^[0-9a-f]{40}$`, native_field("pinned_source_ref", ""))
	regex.match(`^[0-9a-f]{64}$`, native_field("pinned_archive_sha256", ""))
	regex.match(`^https://`, native_field("pinned_archive_url", ""))
}

native_pins_wellformed if {
	native_language == "python"
	native_common_pins_wellformed
	regex.match(`^[0-9a-f]{64}$`, native_field("pinned_lock_sha256", ""))
	regex.match(`^[a-z0-9][a-z0-9.-]*$`, native_field("pinned_distribution", ""))
	native_locked_wellformed
}

native_common_valid if {
	track == "native"
	native_pins_wellformed
	object.get(input, ["native", "verification", "performed"], false) == true
	native_field("pinned_builder_digest", "<pin-absent>") == native_field("builder_image_digest", "<observed-absent>")
	native_field("pinned_builder_repo", "<pin-absent>") == native_field("builder_image_repo", "<observed-absent>")
}

native_mode_valid if {
	native_language == "c"
	native_common_valid
	native_field("pinned_source_url", "<pin-absent>") == native_field("source_url", "<observed-absent>")
	native_field("pinned_archive_sha256", "<pin-absent>") == native_field("archive_sha256", "<observed-absent>")
	native_field("pinned_archive_url", "<pin-absent>") == native_field("archive_url", "<observed-absent>")
	native_field("archive_tree_match", "<observed-absent>") == true
	regex.match(`^[0-9a-f]{64}$`, native_field("from_source_sha256", ""))
}

native_mode_valid if {
	native_language == "python"
	native_common_valid
	native_field("pinned_lock_sha256", "<pin-absent>") == native_field("lock_sha256", "<observed-absent>")
	native_field("pinned_lock_sha256", "<pin-absent>") == native_field("checkout_lock_sha256", "<checkout-absent>")
	native_field("pinned_lock_sha256", "<pin-absent>") == object.get(input, ["image", "labels", "org.opencontainers.image.revision"], "<label-absent>")
	native_locked_set == native_installed_set
	native_locked_set == native_verified_set
	native_pinned_requirement in native_locked_set
}

violations contains v if {
	track == "native"
	not native_mode_valid
	v := {"code": "NATIVE_PROVENANCE_NOT_RECORDED", "message": "The native provenance is not complete: the builder, the source URL, the release archive (sha256, URL and file tree) and the hash of the built binary must all agree with the checked-out versions.json. The specific violations say which part failed. Denying."}
}

violations contains v if {
	track == "native"
	not native_pins_wellformed
	v := {"code": "NATIVE_PIN_MALFORMED", "message": "The review passed no well-formed native pins: a known language, a 40-hex commit, https source and archive URLs, a 64-hex archive sha256, a builder repository and digest, and a version. Denying."}
}

violations contains v if {
	track == "native"
	not native_field("language", missing) in native_languages
	v := {"code": "NATIVE_LANGUAGE_INVALID", "value": native_field("language", missing), "message": sprintf("native.language %q is not one of %v. Denying.", [native_field("language", missing), native_languages])}
}

violations contains v if {
	track == "native"
	not is_digest(native_field("builder_image_digest", null))
	v := {"code": "INPUT_DIGEST_MALFORMED", "field": "native.builder_image_digest", "message": "native.builder_image_digest is not a sha256: digest. Denying."}
}

violations contains v if {
	track == "native"
	pinned := native_field("pinned_builder_digest", "<pin-absent>")
	observed := native_field("builder_image_digest", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_BUILDER_DIGEST_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins builder digest %v but the build compiled on %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "native"
	pinned := native_field("pinned_builder_repo", "<pin-absent>")
	observed := native_field("builder_image_repo", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_BUILDER_REPO_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("Compiled on %v but versions.json pins builder repository %v. Denying.", [observed, pinned])}
}

violations contains v if {
	track == "native"
	native_language == "c"
	pinned := native_field("pinned_source_url", "<pin-absent>")
	observed := native_field("source_url", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_SOURCE_URL_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins source %v but the provenance says the build fetched %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "native"
	pinned := native_field("pinned_source_url", "<pin-absent>")
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.source"], "<label-absent>")
	pinned != labelled
	v := {"code": "NATIVE_SOURCE_LABEL_DISAGREES", "pinned": pinned, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.source says %v but versions.json pins source %v. Denying.", [labelled, pinned])}
}

violations contains v if {
	track == "native"
	pinned := native_field("pinned_version", "<pin-absent>")
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.version"], "<label-absent>")
	pinned != labelled
	v := {"code": "NATIVE_VERSION_LABEL_DISAGREES", "pinned": pinned, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.version says %v but versions.json pins ref %v. Denying.", [labelled, pinned])}
}

violations contains v if {
	track == "native"
	native_language == "c"
	pinned := native_field("pinned_archive_sha256", "<pin-absent>")
	observed := native_field("archive_sha256", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_ARCHIVE_SHA256_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins release archive sha256 %v but the build verified %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "native"
	native_language == "c"
	pinned := native_field("pinned_archive_url", "<pin-absent>")
	observed := native_field("archive_url", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_ARCHIVE_URL_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins release archive %v but the build fetched %v. Denying.", [pinned, observed])}
}

# `!= true`, never `not ... == true` on a helper: an absent value is the
# sentinel string, which is not true, so absence denies.
violations contains v if {
	track == "native"
	native_language == "c"
	native_field("archive_tree_match", "<observed-absent>") != true
	v := {"code": "NATIVE_ARCHIVE_TREE_MISMATCH", "value": native_field("archive_tree_match", missing), "message": "The build did not record that the file tree of the pinned commit equals the file tree of the pinned release archive. The archive sha256 is the independent check on the commit; without the comparison it checks nothing. Denying."}
}

violations contains v if {
	track == "native"
	native_language == "c"
	not regex.match(`^[0-9a-f]{64}$`, native_field("from_source_sha256", ""))
	v := {"code": "NATIVE_BINARY_HASH_MALFORMED", "message": "native.from_source_sha256 is missing or not a 64-hex sha256. A native build records the hash of the binary it built as its change detector (ADR-004). Denying."}
}

# --- native, language python ---------------------------------------------
# The pinned input is a committed lock (`pip-compile --generate-hashes`
# format): every requirement is name==version with sha256 hashes. pip
# installs it with --require-hashes --no-deps --only-binary=:all: into a venv
# created --without-pip. The facts and where they come from:
#
#   pinned_lock_sha256, pinned_distribution, pinned_version
#                       the CHECKED-OUT versions.json
#   checkout_lock_sha256, locked_distributions
#                       the lock file in the checkout, read by the review
#   lock_sha256, installed_distributions
#                       LIVE from the image on GHCR: the copy of the lock in
#                       the venv, and the Python distributions under the venv
#                       (syft) -- scripts/native-python-observe.sh
#   verified_distributions
#                       the build actor's signed evidence: what the venv's
#                       own interpreter listed inside the pushed image
#
# Every distribution set is normalised (PEP 503 name, lower case) as
# "name==version". The image holds exactly the lock: nothing missing, nothing
# extra.

native_dist_pattern := `^[a-z0-9]([a-z0-9.-]*[a-z0-9])?==[A-Za-z0-9.+!_-]+$`

native_dists_wellformed(field) if {
	ds := native_field(field, null)
	is_array(ds)
	count(ds) > 0
	every d in ds {
		is_string(d)
		regex.match(native_dist_pattern, d)
	}
}

native_locked_wellformed if native_dists_wellformed("locked_distributions")

native_installed_wellformed if native_dists_wellformed("installed_distributions")

native_verified_wellformed if native_dists_wellformed("verified_distributions")

native_set(field) := {d | some d in native_field(field, [])}

native_locked_set := native_set("locked_distributions")

native_installed_set := native_set("installed_distributions")

native_verified_set := native_set("verified_distributions")

native_pinned_requirement := concat("==", [native_field("pinned_distribution", "<pin-absent>"), native_field("pinned_version", "<pin-absent>")])

violations contains v if {
	track == "native"
	native_language == "python"
	pinned := native_field("pinned_lock_sha256", "<pin-absent>")
	observed := native_field("lock_sha256", "<observed-absent>")
	pinned != observed
	v := {"code": "NATIVE_LOCK_SHA256_MISMATCH", "pinned": pinned, "observed": observed, "message": sprintf("versions.json pins lock sha256 %v but the lock in the image has %v. Denying.", [pinned, observed])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	pinned := native_field("pinned_lock_sha256", "<pin-absent>")
	checkout := native_field("checkout_lock_sha256", "<checkout-absent>")
	pinned != checkout
	v := {"code": "NATIVE_LOCK_CHECKOUT_MISMATCH", "pinned": pinned, "checkout": checkout, "message": sprintf("versions.json pins lock sha256 %v but the lock file in the checkout has %v. Regenerate the pin with the lock. Denying.", [pinned, checkout])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	pinned := native_field("pinned_lock_sha256", "<pin-absent>")
	labelled := object.get(input, ["image", "labels", "org.opencontainers.image.revision"], "<label-absent>")
	pinned != labelled
	v := {"code": "NATIVE_REVISION_LABEL_DISAGREES", "pinned": pinned, "labelled": labelled, "message": sprintf("Label org.opencontainers.image.revision says %v but versions.json pins lock sha256 %v. Denying.", [labelled, pinned])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	some field in ["locked_distributions", "installed_distributions", "verified_distributions"]
	not native_dists_wellformed(field)
	v := {"code": "NATIVE_DISTRIBUTIONS_MALFORMED", "field": field, "message": sprintf("native.%v must be a non-empty list of normalised name==version strings. Denying.", [field])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	some d in (native_locked_set - native_installed_set)
	v := {"code": "NATIVE_DISTRIBUTION_NOT_INSTALLED", "distribution": d, "message": sprintf("The lock pins %v, but the image on GHCR does not hold it at that version. Denying.", [d])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	some d in (native_installed_set - native_locked_set)
	v := {"code": "NATIVE_DISTRIBUTION_UNLOCKED", "distribution": d, "message": sprintf("The image on GHCR holds %v, which the lock does not pin. Every distribution in the venv must come from the lock. Denying.", [d])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	some d in (native_locked_set - native_verified_set)
	v := {"code": "NATIVE_DISTRIBUTION_NOT_VERIFIED", "distribution": d, "message": sprintf("The build did not find %v at that version with the venv's own interpreter. Denying.", [d])}
}

violations contains v if {
	track == "native"
	native_language == "python"
	not native_pinned_requirement in native_locked_set
	v := {"code": "NATIVE_VERSION_NOT_LOCKED", "requirement": native_pinned_requirement, "message": sprintf("versions.json pins %v, but the lock does not hold it. The image version must be the locked release. Denying.", [native_pinned_requirement])}
}

observations contains o if {
	native_mode_valid
	native_language == "python"
	o := {
		"code": "NATIVE_BUILD",
		"language": "python",
		"source_url": input.native.pinned_source_url,
		"requirement": native_pinned_requirement,
		"lock_sha256": input.native.pinned_lock_sha256,
		"distributions": count(native_locked_set),
		"builder": sprintf("%v@%v", [input.native.pinned_builder_repo, input.native.pinned_builder_digest]),
		"gating": false,
		"message": "Native build, python: the venv holds exactly the distributions of the pinned lock, each installed by pip from a file whose sha256 is in the lock (--require-hashes --no-deps --only-binary=:all:). The review re-derived the lock in the checkout, its copy in the image and the installed distributions from the image on GHCR. The wheels are binaries that their PyPI publishers built; the lock pins their bytes.",
	}
}

# ===========================================================================
# THE CVE GATE
# ===========================================================================
# One gate. Same thresholds for dhi, internal and none; same for mirror and
# build. The only per-image variation permitted is a named, expiring, justified
# waiver in the committed register.

# Advice only -- it steers triage, it does not alter the gate.
remediation_hint := "DHI advertises a near-zero known-CVE baseline, so a finding here is far more likely a stale pin than an acceptable risk. Re-resolve the upstream digest (make -f Ops.mk verify-pins) before considering an exception." if {
	trust_class == "dhi"
} else := "Rebuild on a current base (check the sibling repo for a newer trusted ubi9-micro digest) or bump the pinned upstream source before considering an exception." if {
	track == "build"
} else := "A package image installs its base packages from the signed UBI repositories at build time, so a rebuild picks up every fix UBI has published; a pinned package clears only with a newer NEVRA in the pinned repository (scripts/drift-upstream.sh proposes it). Check both before considering an exception: a fix that RHEL has shipped can take days to reach the UBI repositories." if {
	track == "package"
} else := "A native python image installs a hash-locked wheel set onto the Python of UBI. A finding in a Python distribution clears with a new lock (bump the requirement, regenerate the lock with its hashes, re-pin lock.sha256) in a reviewed PR; a finding in a UBI package clears with a rebuild once UBI publishes the fix (check the UBI repodata first)." if {
	track == "native"
	native_language == "python"
} else := "A native image compiles a pinned source commit on UBI and upgrades its UBI base at build time. A finding in a UBI package clears with a rebuild once UBI publishes the fix (check the UBI repodata first); a finding in the program clears with a source bump inside its track." if {
	track == "native"
} else := "Check whether a newer release on the declared track clears this before considering an exception."

# Per finding. On the build track `stdlib` is the Go standard library, and it
# comes from OUR compiler, not from the source or the base: neither bump clears
# it. Go 1.26.9 fixed GO-2026-6603..6613 five days before PR #29's review
# flagged them, and the generic hint pointed at the base and the source.
cve_hint(pkg) := "stdlib is compiled in by the pinned Go toolchain, so neither a base nor a source bump clears it. Re-pin versions.json toolchains to a Go patch that carries the fix (make -f Ops.mk verify-build-pins shows whether the pin is stale); scripts/drift-upstream.sh proposes this automatically." if {
	track == "build"
	pkg == "stdlib"
} else := remediation_hint

violations contains v if {
	some f in blocking_findings
	f.severity == "Critical"
	v := {"code": "CVE_CRITICAL", "cve": f.id, "package": f.package, "fix_state": f.fix_state, "remediation_hint": cve_hint(f.package), "message": sprintf("Critical %v in %v (fix: %v). Criticals block unconditionally, fix available or not. Denying.", [f.id, f.package, f.fix_state])}
}

violations contains v if {
	some f in blocking_findings
	f.severity == "High"
	v := {"code": "CVE_HIGH_FIXABLE", "cve": f.id, "package": f.package, "remediation_hint": cve_hint(f.package), "message": sprintf("High %v in %v has an available upstream fix, so it is actionable. Denying.", [f.id, f.package])}
}

# --- Exception hygiene, leg-scoped -----------------------------------------
# A malformed entry already fails closed -- it simply does not waive. This rule
# exists so the author learns WHY, instead of losing an hour to "why isn't my
# exception working".

violations contains v if {
	some exc in exception_list
	object.get(exc, "image", missing) == image_key
	not exception_valid(exc)
	v := {"code": "EXCEPTION_INVALID", "exception_id": object.get(exc, "id", missing), "message": sprintf("Exception %v for %v is malformed and waives nothing. Required: id, image, variant, package, non-empty cves[], owner, ticket, issued, expires, and a justification of at least %v characters; expires must be after issued and within %v days of it.", [object.get(exc, "id", missing), image_key, min_justification_chars, max_exception_days])}
}

# ===========================================================================
# Warnings -- recorded in the verdict, never blocking
# ===========================================================================

warnings contains w if {
	count(recorded_findings) > 0
	w := {"code": "CVE_HIGH_UNFIXABLE", "count": count(recorded_findings), "message": sprintf("%v High vulnerabilities with no available upstream fix. Recorded, not blocking: no action we control clears them, and blocking would gate every image on a vendor backport schedule.", [count(recorded_findings)])}
}

warnings contains w if {
	m := scan_count("medium_count")
	m > 0
	w := {"code": "CVE_MEDIUM_PRESENT", "count": m, "message": sprintf("%v Medium vulnerabilities.", [m])}
}

# Every waived finding surfaces here as well as in decision.waived, so a reader
# of the warnings list alone still sees them. Nothing is silently dropped.
warnings contains w if {
	some f in waived_findings
	w := {"code": "CVE_WAIVED", "cve": f.id, "severity": f.severity, "package": f.package, "waiver_id": f.waiver_id, "expires": f.waiver_expires, "owner": f.waiver_owner, "message": sprintf("%v %v in %v waived by %v (owner %v, expires %v).", [f.severity, f.id, f.package, f.waiver_id, f.waiver_owner, f.waiver_expires])}
}

warnings contains w if {
	some exc in exception_list
	object.get(exc, "image", missing) == image_key
	exception_valid(exc)
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry > evaluated_at_ns
	expiry < evaluated_at_ns + (expiry_warning_days * ns_per_day)
	w := {"code": "EXCEPTION_EXPIRING_SOON", "exception_id": exc.id, "expires": exc.expires, "owner": exc.owner, "message": sprintf("Exception %v expires %v, under %v days away. Re-triage or it will start blocking.", [exc.id, exc.expires, expiry_warning_days])}
}

# An expired exception stops waiving, which surfaces as a CVE_* violation. This
# warning names the lapsed entry so the cause is obvious from the verdict.
warnings contains w if {
	some exc in exception_list
	object.get(exc, "image", missing) == image_key
	exception_has_required_fields(exc)
	exception_dates_parse(exc)
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry <= evaluated_at_ns
	w := {"code": "EXCEPTION_EXPIRED", "exception_id": exc.id, "expires": exc.expires, "message": sprintf("Exception %v expired on %v and no longer waives anything. Re-triage or prune it.", [exc.id, exc.expires])}
}

warnings contains w if {
	class_requires_attestations[trust_class] == true
	attestation_state("vex") != "present"
	w := {"code": "UPSTREAM_VEX_ABSENT", "message": "No upstream VEX attestation found. Scan results are un-suppressed and may overcount."}
}

# A variant is a DEV variant when its key is `dev` or `dev<major>`.
#
# This was written as the literal `variant != "dev"`, which was correct while
# the only variants were `runtime` and `dev`. The postgres 17 pair added
# `runtime17` and `dev17`, and the literal silently stopped covering the dev
# one: postgres-dev was exempt from RUNTIME_RUNS_AS_ROOT and postgres-dev17 --
# the SAME upstream dev image, one major apart -- was not.
#
# It is only a warning today, so the damage is a spurious line in a report. It
# stops being cosmetic the moment anyone takes up the invitation four lines
# down and moves this block to `violations contains`: that denies the 17 dev
# image and passes the 16 one, for no reason a reader could find.
#
# `default false` matters. A bare `dev_variant if ...` is UNDEFINED rather than
# false when the body fails, which would make the `decision` object that reads
# it undefined too, collapsing it to the terse default and losing every
# violation detail. With the default, `not dev_variant` is exactly "this is a
# runtime variant", and an unrecognised or missing variant lands there -- the
# conservative side, where the rule fires.
default dev_variant := false

dev_variant if regex.match(`^dev[0-9]*$`, variant)

# Runtime variants should not run as root. Dev variants legitimately ship a
# shell, a package manager and root -- that is what they are for -- so they are
# exempt from THIS rule and from nothing else. Note this is a surface rule, not
# a CVE rule: the CVE gate is identical for both variants.
#
# Shipped as a WARNING for the first cycle because the DHI runtime config user
# is unverified at design time. To promote it, move this block from
# `warnings contains` to `violations contains` verbatim. That is the whole change.
warnings contains w if {
	not dev_variant
	u := object.get(input, ["image", "config_user"], missing)
	u in {"", "0", "root", missing}
	w := {"code": "RUNTIME_RUNS_AS_ROOT", "value": u, "message": sprintf("Runtime variant %v reports config user %q. Runtime variants are expected to be non-root.", [image_id, u])}
}

# ===========================================================================
# Observations -- neither gate nor warning. Recorded into the signed verdict.
# ===========================================================================

observations contains o if {
	track == "build"
	object.get(input, ["build", "dual_provenance", "performed"], false) == true
	dp := input.build.dual_provenance
	o := {
		"code": "DUAL_PROVENANCE",
		"from_source_sha256": dp.from_source_sha256,
		"official_image_sha256": dp.official_image_sha256,
		"official_image_digest": dp.official_image_digest,
		"reproducibility_tier": object.get(dp, "reproducibility_tier", "unknown"),
		"match": dp.from_source_sha256 == dp.official_image_sha256,
		"gating": false,
		"message": "Recorded comparison of our from-source binary against the binary in the vendor's official image. This is an OBSERVATION, NOT A GATE: Go builds are rarely bit-reproducible, so a mismatch is expected and proves nothing on its own. A match is weak corroboration that the same source produced both. Neither outcome affects the decision.",
	}
}

# A first-party build has no vendor binary, so there is no comparison. Record
# that fact, the declared reason and our own binary hash, so the verdict says
# what was NOT done and why, rather than going silent.
observations contains o if {
	first_party_mode_valid
	o := {
		"code": "FIRST_PARTY_BUILD",
		"from_source_sha256": input.build.dual_provenance.from_source_sha256,
		"source_url": input.build.first_party.source_url,
		"reason": input.build.first_party.reason,
		"gating": false,
		"message": "First-party build: no vendor binary exists, so no comparison was made. versions.json declares this for a source under https://github.com/infrashift/, and the review actor re-derived the declaration from the checked-out versions.json. The hash of our binary is recorded as a change detector over time.",
	}
}

# A package image has no binary to cross-check. Record what it DOES prove, so
# the signed verdict and the PR comment name the repository, the key and the
# NEVRAs that the review re-derived.
observations contains o if {
	package_mode_valid
	o := {
		"code": "PACKAGE_PROVENANCE",
		"repository": input.package.pinned_repo_url,
		"key_fingerprint": input.package.pinned_key_fingerprint,
		"nevras": sort(pinned_nevras),
		"gating": false,
		"message": "Package build: every pinned NEVRA is installed in the live image, `rpm -q` found it at exactly that NEVRA during the build, and its header signature names the pinned key. No other package carries that key. The review actor re-derived the pins from the checked-out versions.json and the repository file, the key and the rpm database from the image on GHCR.",
	}
}

# A native image has no vendor binary to compare. Record what it DOES prove.
observations contains o if {
	native_mode_valid
	native_language == "c"
	o := {
		"code": "NATIVE_BUILD",
		"language": input.native.language,
		"source_url": input.native.pinned_source_url,
		"source_ref": input.native.pinned_source_ref,
		"archive_sha256": input.native.pinned_archive_sha256,
		"builder": sprintf("%v@%v", [input.native.pinned_builder_repo, input.native.pinned_builder_digest]),
		"from_source_sha256": input.native.from_source_sha256,
		"gating": false,
		"message": "Native build: compiled from the pinned commit on the pinned UBI builder. The file tree of the commit equals the release archive whose sha256 the vendor publishes separately. No vendor binary was compared: the vendor builds on another distribution, so a mismatch would be certain. The hash of our binary is a change detector over time (ADR-004).",
	}
}

# ===========================================================================
# Decision
# ===========================================================================

default decision := {
	"allow": false,
	"namespace": "quarantine",
	"violations": [],
	"warnings": [],
	"observations": [],
	"findings": [],
	"error": "policy did not evaluate",
}

decision := {
	"allow": promote_allowed,
	"namespace": target_namespace,
	"image": image_id,
	"image_key": image_key,
	"variant": variant,
	"dev_variant": dev_variant,
	"track": track,
	"trust_class": trust_class,
	"signature_state": signature_state,
	"enforcement": enforcement,
	"evaluated_at": evaluated_at_str,
	"counts": {
		"blocking": count(blocking_findings),
		"waived": count(waived_findings),
		"recorded": count(recorded_findings),
		"violations": count(violations),
		"warnings": count(warnings),
	},
	"findings": sort(classified_findings),
	"violations": sort([v | some v in violations]),
	"warnings": sort([w | some w in warnings]),
	"observations": sort([o | some o in observations]),
	"waived": waived_findings,
}

# MUST have a default. Without one, promote_allowed is undefined whenever there
# are violations, which makes the whole `decision` object undefined and falls
# back to the terse default -- losing every violation detail exactly when the
# operator needs it most. Fail-closed AND informative.
default promote_allowed := false

promote_allowed if count(violations) == 0

# `observe` still computes and publishes every violation and still routes the
# image to quarantine. It only stops the pipeline hard-failing, so a new
# upstream can be onboarded and triaged without red-lighting main. It is NOT a
# route into trusted/.
promote_allowed if {
	enforcement == "observe"
	count(violations) > 0
}

target_namespace := "trusted" if {
	count(violations) == 0
} else := "quarantine"

# ===========================================================================
# REPO GATE -- scope: the repository, not an image
# ===========================================================================

default repo_decision := {
	"allow": false,
	"violations": [],
	"warnings": [],
	"error": "policy did not evaluate",
}

repo_decision := {
	"allow": count(repo_violations) == 0,
	"counts": {"violations": count(repo_violations), "warnings": count(repo_warnings)},
	"evaluated_at": evaluated_at_str,
	"violations": sort([v | some v in repo_violations]),
	"warnings": sort([w | some w in repo_warnings]),
}

repo_violations contains v if {
	not evaluated_at_ns
	v := {"code": "INPUT_TIMESTAMP_INVALID", "message": "input.evaluated_at is missing or not RFC3339. Denying."}
}

# --- Secret scanning -------------------------------------------------------
# The reference asserted "gitleaks_passed": true as a hardcoded literal in a
# shell heredoc while .gitleaks.toml was 0 bytes and every rule was disabled.
# These rules consume MEASURED facts instead: the tool ran, the config is
# non-trivial, it extends the defaults, and the findings list is a real array.

repo_violations contains v if {
	object.get(input, ["gitleaks", "status"], missing) != "ran"
	v := {"code": "GITLEAKS_DID_NOT_RUN", "message": "gitleaks.status is not \"ran\". A gate that did not execute is not a pass. Denying."}
}

repo_violations contains v if {
	not is_array(object.get(input, ["gitleaks", "findings"], null))
	v := {"code": "GITLEAKS_REPORT_MALFORMED", "message": "gitleaks.findings is missing or not an array. Denying."}
}

repo_violations contains v if {
	not is_number(object.get(input, ["gitleaks", "config_bytes"], null))
	v := {"code": "GITLEAKS_CONFIG_UNKNOWN", "message": "gitleaks.config_bytes is missing or not a number. Denying."}
}

repo_violations contains v if {
	b := object.get(input, ["gitleaks", "config_bytes"], null)
	is_number(b)
	b < 64
	v := {"code": "GITLEAKS_CONFIG_EMPTY", "bytes": b, "message": sprintf(".gitleaks.toml is %v bytes. An empty config silently disables every rule and exits 0. Denying.", [b])}
}

repo_violations contains v if {
	object.get(input, ["gitleaks", "uses_default_ruleset"], false) != true
	v := {"code": "GITLEAKS_DEFAULTS_DISABLED", "message": ".gitleaks.toml must set [extend] useDefault = true. Denying."}
}

repo_violations contains v if {
	some leak in object.get(input, ["gitleaks", "findings"], [])
	v := {"code": "SECRET_DETECTED", "file": object.get(leak, "File", missing), "rule": object.get(leak, "RuleID", missing), "message": sprintf("Secret detected in %v (rule %v). Denying.", [object.get(leak, "File", missing), object.get(leak, "RuleID", missing)])}
}

# --- versions.json schema --------------------------------------------------
# Validated in policy as well as in JSON Schema, so a bad trust class, an
# unpinned digest, or a widened track can never reach the leg gate at all.

versions_images := object.get(input, ["versions", "images"], {})

repo_violations contains v if {
	not is_object(object.get(input, ["versions", "images"], null))
	v := {"code": "VERSIONS_MALFORMED", "message": "versions.json has no `images` object. Denying."}
}

repo_violations contains v if {
	some key, img in versions_images
	not object.get(img, "kind", missing) in tracks
	v := {"code": "VERSIONS_KIND_INVALID", "image": key, "message": sprintf("images.%v.kind is %q, not one of %v. Denying.", [key, object.get(img, "kind", missing), tracks])}
}

repo_violations contains v if {
	some key, img in versions_images
	not object.get(img, "upstreamTrust", missing) in trust_classes
	v := {"code": "VERSIONS_TRUST_CLASS_INVALID", "image": key, "message": sprintf("images.%v.upstreamTrust is %q, not one of %v. Denying.", [key, object.get(img, "upstreamTrust", missing), trust_classes])}
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "notation"
	not regex.match(notation_keyring_pattern, object.get(img, "keyring", missing))
	v := {"code": "VERSIONS_NOTATION_KEYRING_INVALID", "image": key, "message": sprintf("images.%v declares trust class notation but keyring is %q, not a vendored .crt under .github/pdp/keyring/. Denying.", [key, object.get(img, "keyring", missing)])}
}

# Prefix alone is not a pin: the Notary trust-policy spec matches x509.subject as
# an attribute SUBSET with only C, ST and O mandatory, so an identity without a
# CN admits every leaf the vendor's CA ever issues. Require the CN too.
notation_identity_pinned(id) if {
	startswith(id, "x509.subject: ")
	regex.match(`(^|[ ,])CN=[^,]+`, id)
	regex.match(`(^|[ ,])O=[^,]+`, id)
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "notation"
	not notation_identity_pinned(object.get(img, ["notation", "trustedIdentity"], missing))
	v := {"code": "VERSIONS_NOTATION_IDENTITY_MISSING", "image": key, "message": sprintf("images.%v declares trust class notation without an x509.subject trusted identity carrying both CN and O. A root CA alone trusts every certificate it ever issued, and a CN-less subject matches every leaf. Denying.", [key])}
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "sigstore"
	not regex.match(sigstore_keyring_pattern, object.get(img, "keyring", missing))
	v := {"code": "VERSIONS_SIGSTORE_KEYRING_INVALID", "image": key, "message": sprintf("images.%v declares trust class sigstore but keyring is %q, not a committed trusted root (*.json) under .github/pdp/keyring/. Denying.", [key, object.get(img, "keyring", missing)])}
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "sigstore"
	not object.get(img, ["sigstore", "certificateOidcIssuer"], missing) in sigstore_issuers
	v := {"code": "VERSIONS_SIGSTORE_ISSUER_INVALID", "image": key, "message": sprintf("images.%v declares trust class sigstore with OIDC issuer %q, not one of %v. A new issuer is a policy change. Denying.", [key, object.get(img, ["sigstore", "certificateOidcIssuer"], missing), sigstore_issuers])}
}

# Keyless trust is only as narrow as the identity. The regex must name one
# GitHub repository and one workflow file (plain names, every dot escaped) at
# a release tag. The tag part may use literals, escaped dots and character
# classes with quantifiers, but no alternation, no group and no unescaped `.`
# before a quantifier: `^https://github\.com/.*$` would trust every workflow
# on GitHub that Fulcio ever certified, and `v2\..+` every tag.
sigstore_identity_shape := `^\^https://github\\\.com/[A-Za-z0-9_-]+(\\\.[A-Za-z0-9_-]+)*/[A-Za-z0-9_-]+(\\\.[A-Za-z0-9_-]+)*/\\\.github/workflows/[A-Za-z0-9_-]+(\\\.[A-Za-z0-9_-]+)*@refs/tags/[A-Za-z0-9_\\.\[\]+?{},-]+\$$`

sigstore_identity_wildcard := `(^|[^\\])\.[*+?{]`

sigstore_identity_pinned(re) if {
	is_string(re)
	regex.is_valid(re)
	regex.match(sigstore_identity_shape, re)
	not regex.match(sigstore_identity_wildcard, re)
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "sigstore"
	not sigstore_identity_pinned(object.get(img, ["sigstore", "certificateIdentityRegexp"], missing))
	v := {"code": "VERSIONS_SIGSTORE_IDENTITY_INVALID", "image": key, "message": sprintf("images.%v declares trust class sigstore without an anchored identity regex that names one GitHub repository, one workflow and a release tag, with no wildcard span or alternation. Denying.", [key])}
}

# Keyless verification exists only on the mirror track (scripts/mirror-leg.sh).
repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "sigstore"
	object.get(img, "kind", missing) != "mirror"
	v := {"code": "VERSIONS_SIGSTORE_KIND_INVALID", "image": key, "message": sprintf("images.%v declares trust class sigstore on kind %q; only mirror entries verify a keyless signature. Denying.", [key, object.get(img, "kind", missing)])}
}

repo_violations contains v if {
	some key, img in versions_images
	object.get(img, "upstreamTrust", missing) == "dhi"
	not startswith(object.get(img, "upstreamRepo", missing), "dhi.io/")
	v := {"code": "VERSIONS_DHI_REPO_INVALID", "image": key, "message": sprintf("images.%v declares trust class dhi but upstreamRepo %q is not on dhi.io. Denying.", [key, object.get(img, "upstreamRepo", missing)])}
}

# --- mirror entries --------------------------------------------------------

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	not is_object(object.get(img, "variants", null))
	v := {"code": "VERSIONS_VARIANTS_MISSING", "image": key, "message": sprintf("mirror entry images.%v has no `variants` object. Denying.", [key])}
}

# The variant naming convention, made mechanical.
#
# `dev_variant` decides which variants are exempt from RUNTIME_RUNS_AS_ROOT by
# matching the shape `dev<major>`. That is only safe while no variant can be
# named in a shape NEITHER side recognises. `devel`, or `runtime-alpine`, would
# read as a runtime variant to the policy and as something else to a human --
# which is precisely the gap `dev17` fell into when the rule tested the literal
# string "dev".
#
# Widening the convention is a policy decision, not a side effect of adding an
# image: change this regex and `dev_variant` together, in their own PR.
repo_violations contains v if {
	some key, img in versions_images
	some vname, _ in object.get(img, "variants", {})
	not regex.match(`^(runtime|dev)[0-9]*$`, vname)
	v := {"code": "VERSIONS_VARIANT_NAME_INVALID", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v is not of the form runtime<major> or dev<major>. The policy decides dev-variant exemptions from that shape, so a name outside it is silently treated as a runtime variant. Denying.", [key, vname])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	some vname, vspec in object.get(img, "variants", {})
	not is_digest(object.get(vspec, "digest", null))
	v := {"code": "VERSIONS_DIGEST_INVALID", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v.digest is not a sha256: digest. Pins are by index digest, never by tag alone. Denying.", [key, vname])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	some vname, vspec in object.get(img, "variants", {})
	not is_string(object.get(vspec, "tag", null))
	v := {"code": "VERSIONS_TAG_MISSING", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v.tag is missing; the tag is required for re-resolution. Denying.", [key, vname])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	some vname, vspec in object.get(img, "variants", {})
	not is_string(object.get(vspec, "track", null))
	v := {"code": "VERSIONS_TRACK_MISSING", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v.track is missing. Every pin declares the version line it follows, as an anchored regex. Denying.", [key, vname])}
}

# An unanchored track silently permits far more than it appears to: `3\.90\.`
# without anchors also matches `13.90.7`. Anchors are mandatory.
anchored(t) if {
	startswith(t, "^")
	endswith(t, "$")
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	some vname, vspec in object.get(img, "variants", {})
	t := object.get(vspec, "track", null)
	is_string(t)
	not anchored(t)
	v := {"code": "VERSIONS_TRACK_UNANCHORED", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v.track %q must be anchored with ^ and $. An unanchored track matches far more than it looks like it does. Denying.", [key, vname, t])}
}

# A track that does not match its own current pin is either a typo or a silently
# widened constraint. Both must fail here, before any mirror runs.
versions_track_matches(vspec) if regex.match(vspec.track, vspec.tag)

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	some vname, vspec in object.get(img, "variants", {})
	is_string(object.get(vspec, "track", null))
	is_string(object.get(vspec, "tag", null))
	not versions_track_matches(vspec)
	v := {"code": "VERSIONS_TRACK_MISMATCH", "image": key, "variant": vname, "message": sprintf("images.%v.variants.%v: tag %q does not match its own track %q. Denying.", [key, vname, vspec.tag, vspec.track])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "mirror"
	not is_array(object.get(img, "platforms", null))
	v := {"code": "VERSIONS_PLATFORMS_MISSING", "image": key, "message": sprintf("mirror entry images.%v must declare a `platforms` array. Denying.", [key])}
}

# --- build entries ---------------------------------------------------------

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	some field in ["source", "toolchain", "base", "caSource", "containerfile"]
	not is_string(object.get(img, field, null))
	v := {"code": "VERSIONS_BUILD_FIELD_MISSING", "image": key, "field": field, "message": sprintf("build entry images.%v.%v is missing. Denying.", [key, field])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	not object.get(img, "upstreamTrust", missing) == "internal"
	v := {"code": "VERSIONS_BUILD_TRUST_CLASS_INVALID", "image": key, "message": sprintf("build entry images.%v must declare upstreamTrust \"internal\" -- the base image is ours and is verifiable against the sibling repo's committed release key. Denying.", [key])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	not object.get(img, "source", missing) in object.keys(object.get(input, ["versions", "sources"], {}))
	v := {"code": "VERSIONS_BUILD_SOURCE_DANGLING", "image": key, "message": sprintf("images.%v.source %q has no matching entry under sources. Denying.", [key, object.get(img, "source", missing)])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	not object.get(img, "base", missing) in object.keys(object.get(input, ["versions", "bases"], {}))
	v := {"code": "VERSIONS_BUILD_BASE_DANGLING", "image": key, "message": sprintf("images.%v.base %q has no matching entry under bases. Denying.", [key, object.get(img, "base", missing)])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	not versions_first_party_valid(img)
	some arch in ["amd64", "arm64"]
	arch in object.get(img, "arches", [])
	not is_digest(object.get(img, ["crosscheck", arch, "digest"], null))
	v := {"code": "VERSIONS_CROSSCHECK_DIGEST_INVALID", "image": key, "arch": arch, "message": sprintf("images.%v.crosscheck.%v.digest is not a sha256: digest, and the entry carries no valid firstParty declaration. The cross-check reference must be pinned per platform, never by index digest. Denying.", [key, arch])}
}

# --- first-party build entries ---------------------------------------------
# `firstParty` replaces `crosscheck` for our own sources. See the leg-scope
# block "First-party build mode" above for why each condition exists.

# The source URL a build entry builds from: sources.<s>.repos.<r>.url when the
# entry names a repo (Ory), else sources.<s>.url. Absent gives `missing`,
# which matches no URL pattern.
versions_source_url(img) := u if {
	r := object.get(img, "repo", null)
	is_string(r)
	u := object.get(versions_sources, [object.get(img, "source", missing), "repos", r, "url"], missing)
} else := object.get(versions_sources, [object.get(img, "source", missing), "url"], missing)

first_party_declaration_wellformed(fp) if {
	is_object(fp)
	object.get(fp, "noVendorBinary", false) == true
	first_party_reason_valid(object.get(fp, "reason", null))
}

# Positive predicate, negated by VERSIONS_CROSSCHECK_DIGEST_INVALID.
versions_first_party_valid(img) if {
	first_party_declaration_wellformed(object.get(img, "firstParty", null))
	regex.match(first_party_source_pattern, versions_source_url(img))
	not "crosscheck" in object.keys(img)
}

# Absence of `crosscheck` is never a first-party claim. Say so explicitly
# rather than only through the missing digest.
repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	not "crosscheck" in object.keys(img)
	not "firstParty" in object.keys(img)
	v := {"code": "VERSIONS_PROVENANCE_MODE_MISSING", "image": key, "message": sprintf("build entry images.%v declares neither `crosscheck` nor `firstParty`. A missing crosscheck is not a first-party claim; declare one or the other. Denying.", [key])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	"crosscheck" in object.keys(img)
	"firstParty" in object.keys(img)
	v := {"code": "VERSIONS_FIRST_PARTY_CONFLICT", "image": key, "message": sprintf("build entry images.%v declares both `crosscheck` and `firstParty`. A vendor binary either exists or it does not. Denying.", [key])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	"firstParty" in object.keys(img)
	not first_party_declaration_wellformed(img.firstParty)
	v := {"code": "VERSIONS_FIRST_PARTY_MALFORMED", "image": key, "message": sprintf("images.%v.firstParty must be {noVendorBinary: true, reason: <at least %v characters>}. Denying.", [key, min_first_party_reason_chars])}
}

repo_violations contains v if {
	some key, img in versions_images
	img.kind == "build"
	"firstParty" in object.keys(img)
	url := versions_source_url(img)
	not regex.match(first_party_source_pattern, url)
	v := {"code": "VERSIONS_FIRST_PARTY_SOURCE_NOT_INFRASHIFT", "image": key, "source_url": url, "message": sprintf("images.%v declares firstParty but builds from %q, which is not a repository under https://github.com/infrashift/. Only our own sources have no vendor binary to compare against. Denying.", [key, url])}
}

# --- private sources (ADR-013) ----------------------------------------------
# A private source is fetched with the read-only credential and published only
# to the -private namespaces. The credential goes only to our own repositories,
# so the URL is held to the first-party pattern; only kind build has the
# private fetch; and a private source is ours, so its image is first-party.

source_private_true(src) if object.get(src, "private", false) == true

private_module_valid(m) if {
	is_string(m)
	regex.match(private_module_pattern, m)
}

repo_violations contains v if {
	some key, src in versions_sources
	"private" in object.keys(src)
	not is_boolean(src.private)
	v := {"code": "VERSIONS_PRIVATE_FLAG_INVALID", "source": key, "value": src.private, "message": sprintf("sources.%v.private must be the boolean true or false. Denying.", [key])}
}

repo_violations contains v if {
	some key, src in versions_sources
	source_private_true(src)
	url := object.get(src, "url", missing)
	not regex.match(first_party_source_pattern, url)
	v := {"code": "VERSIONS_PRIVATE_SOURCE_NOT_INFRASHIFT", "source": key, "source_url": url, "message": sprintf("sources.%v is private, but its url %q is not a repository under https://github.com/infrashift/. The read-only credential goes to no other host or owner. Denying.", [key, url])}
}

repo_violations contains v if {
	some key, src in versions_sources
	source_private_true(src)
	"repos" in object.keys(src)
	v := {"code": "VERSIONS_PRIVATE_SOURCE_REPOS", "source": key, "message": sprintf("sources.%v is private and declares `repos`. A private source pins exactly one repository in `url`. Denying.", [key])}
}

repo_violations contains v if {
	some key, src in versions_sources
	"privateGoModules" in object.keys(src)
	mods := src.privateGoModules
	not is_array(mods)
	v := {"code": "VERSIONS_PRIVATE_MODULE_INVALID", "source": key, "value": mods, "message": sprintf("sources.%v.privateGoModules must be an array of modules under github.com/infrashift/. Denying.", [key])}
}

repo_violations contains v if {
	some key, src in versions_sources
	some m in object.get(src, "privateGoModules", [])
	not private_module_valid(m)
	v := {"code": "VERSIONS_PRIVATE_MODULE_INVALID", "source": key, "value": m, "message": sprintf("sources.%v.privateGoModules entry %v is not a module under github.com/infrashift/. The credential reads no other repository. Denying.", [key, m])}
}

repo_violations contains v if {
	some key, src in versions_sources
	count(object.get(src, "privateGoModules", [])) > 0
	not source_private_true(src)
	v := {"code": "VERSIONS_PRIVATE_MODULES_NEED_PRIVATE_SOURCE", "source": key, "message": sprintf("sources.%v declares privateGoModules but not private: true. An image that embeds a private module is private. Denying.", [key])}
}

repo_violations contains v if {
	some key, img in versions_images
	source_private_true(object.get(versions_sources, [object.get(img, "source", missing)], {}))
	object.get(img, "kind", missing) != "build"
	v := {"code": "VERSIONS_PRIVATE_IMAGE_KIND_INVALID", "image": key, "message": sprintf("images.%v is kind %q and uses a private source; only kind build has the private fetch. Denying.", [key, object.get(img, "kind", missing)])}
}

repo_violations contains v if {
	some key, img in versions_images
	source_private_true(object.get(versions_sources, [object.get(img, "source", missing)], {}))
	object.get(img, ["firstParty", "noVendorBinary"], false) != true
	v := {"code": "VERSIONS_PRIVATE_IMAGE_NOT_FIRST_PARTY", "image": key, "message": sprintf("images.%v uses a private source but does not declare firstParty. A private source is ours, so no vendor binary exists. Denying.", [key])}
}

# --- package entries (ADR-009) ---------------------------------------------
# JSON Schema checks the shape. These rules check the meaning: every NEVRA
# carries the declared version and a version-release inside the track, every
# architecture pins the same package names, and the repository and key the
# entry names exist and are pinned.

versions_package_repos := object.get(input, ["versions", "packageRepos"], {})

rpm_arch := {"amd64": "x86_64", "arm64": "aarch64"}

package_images := {key: img |
	some key, img in versions_images
	object.get(img, "kind", missing) == "package"
}

versions_package_nevras(img, arch) := ns if {
	ns := object.get(img, ["packages", arch], null)
	is_array(ns)
} else := []

nevra_arch_ok(n, arch) if nevra_parts(n)[4] == rpm_arch[arch]

nevra_arch_ok(n, _) if nevra_parts(n)[4] == "noarch"

versions_nevra_valid(n, arch) if {
	nevra_parts(n)
	nevra_arch_ok(n, arch)
}

versions_package_repo_arch_valid(r) if {
	is_object(r)
	regex.match(`^https://[^\s$]+$`, object.get(r, "baseurl", ""))
	regex.match(`^\.github/pdp/keyring/[A-Za-z0-9._-]+\.asc$`, object.get(r, "key", ""))
	regex.match(`^[0-9A-F]{40}$`, object.get(r, "signerFingerprint", ""))
	regex.match(`^[0-9a-f]{64}$`, object.get(r, "signerFileSha256", ""))
}

repo_violations contains v if {
	some key, img in package_images
	some field in [["base"], ["containerfile"], ["packages", "repo"], ["packages", "version"], ["packages", "track"]]
	not is_string(object.get(img, field, null))
	v := {"code": "VERSIONS_PACKAGE_FIELD_MISSING", "image": key, "field": concat(".", field), "message": sprintf("package entry images.%v.%v is missing. Denying.", [key, concat(".", field)])}
}

# A package entry builds on OUR base, so its trust class is `internal`, as for
# a build entry. The RPM signature is checked by the package rules, not by a
# trust class.
repo_violations contains v if {
	some key, img in package_images
	object.get(img, "upstreamTrust", missing) != "internal"
	v := {"code": "VERSIONS_PACKAGE_TRUST_CLASS_INVALID", "image": key, "message": sprintf("package entry images.%v must declare upstreamTrust \"internal\": the base image is ours and verifies against the sibling repo's release key. Denying.", [key])}
}

# The two build kinds exclude each other. A package entry that also names a
# source, a toolchain or a crosscheck is a build entry mislabelled, and the
# leg would skip the checks that entry needs.
repo_violations contains v if {
	some key, img in package_images
	some field in ["source", "toolchain", "crosscheck", "build", "variants"]
	field in object.keys(img)
	v := {"code": "VERSIONS_PACKAGE_KIND_CONFLICT", "image": key, "field": field, "message": sprintf("package entry images.%v declares `%v`, which belongs to another kind. Denying.", [key, field])}
}

repo_violations contains v if {
	some key, img in package_images
	not object.get(img, "base", missing) in object.keys(object.get(input, ["versions", "bases"], {}))
	v := {"code": "VERSIONS_PACKAGE_BASE_DANGLING", "image": key, "message": sprintf("images.%v.base %q has no matching entry under bases. Denying.", [key, object.get(img, "base", missing)])}
}

repo_violations contains v if {
	some key, img in package_images
	not object.get(img, ["packages", "repo"], missing) in object.keys(versions_package_repos)
	v := {"code": "VERSIONS_PACKAGE_REPO_DANGLING", "image": key, "message": sprintf("images.%v.packages.repo %q has no matching entry under packageRepos. Denying.", [key, object.get(img, ["packages", "repo"], missing)])}
}

# Every repository pins a well-formed base URL and key for BOTH architectures,
# whether or not an image uses it yet: a malformed pin must not wait for its
# first user. A dangling repository name is VERSIONS_PACKAGE_REPO_DANGLING.
repo_violations contains v if {
	some rkey, repo in versions_package_repos
	some arch in ["amd64", "arm64"]
	not versions_package_repo_arch_valid(object.get(repo, arch, null))
	v := {"code": "VERSIONS_PACKAGE_REPO_INVALID", "repo": rkey, "arch": arch, "message": sprintf("packageRepos.%v.%v is missing or malformed. Denying.", [rkey, arch])}
}

repo_violations contains v if {
	some key, img in package_images
	t := object.get(img, ["packages", "track"], null)
	is_string(t)
	not anchored(t)
	v := {"code": "VERSIONS_TRACK_UNANCHORED", "image": key, "message": sprintf("images.%v.packages.track %q must be anchored with ^ and $. Denying.", [key, t])}
}

repo_violations contains v if {
	some key, img in package_images
	some arch in object.get(img, "arches", [])
	count(versions_package_nevras(img, arch)) == 0
	v := {"code": "VERSIONS_PACKAGE_NEVRAS_MISSING", "image": key, "arch": arch, "message": sprintf("images.%v builds %v but packages.%v pins no NEVRA. A package name alone is not a pin. Denying.", [key, arch, arch])}
}

repo_violations contains v if {
	some key, img in package_images
	some arch in object.get(img, "arches", [])
	some n in versions_package_nevras(img, arch)
	not versions_nevra_valid(n, arch)
	v := {"code": "VERSIONS_PACKAGE_NEVRA_INVALID", "image": key, "arch": arch, "nevra": n, "message": sprintf("images.%v.packages.%v holds %q, which is not NAME-VERSION-RELEASE.ARCH for %v (%v or noarch). Denying.", [key, arch, n, arch, object.get(rpm_arch, arch, missing)])}
}

repo_violations contains v if {
	some key, img in package_images
	some arch in object.get(img, "arches", [])
	some n in versions_package_nevras(img, arch)
	p := nevra_parts(n)
	p[2] != object.get(img, ["packages", "version"], "<version-absent>")
	v := {"code": "VERSIONS_PACKAGE_VERSION_DISAGREES", "image": key, "arch": arch, "nevra": n, "message": sprintf("images.%v pins %v, whose version %v is not packages.version %q. The version is the release tag, so every NEVRA must carry it. Denying.", [key, n, p[2], object.get(img, ["packages", "version"], missing)])}
}

package_vr_within_track(img, n) if regex.match(img.packages.track, nevra_vr(n))

repo_violations contains v if {
	some key, img in package_images
	some arch in object.get(img, "arches", [])
	some n in versions_package_nevras(img, arch)
	nevra_parts(n)
	not package_vr_within_track(img, n)
	v := {"code": "VERSIONS_PACKAGE_TRACK_MISMATCH", "image": key, "arch": arch, "nevra": n, "message": sprintf("images.%v pins %v, whose version-release %v does not match its own track %q. Denying.", [key, n, nevra_vr(n), object.get(img, ["packages", "track"], missing)])}
}

package_names(img, arch) := {nevra_parts(n)[1] | some n in versions_package_nevras(img, arch)}

repo_violations contains v if {
	some key, img in package_images
	some a in object.get(img, "arches", [])
	some b in object.get(img, "arches", [])
	a < b
	package_names(img, a) != package_names(img, b)
	v := {"code": "VERSIONS_PACKAGE_ARCH_SKEW", "image": key, "message": sprintf("images.%v pins packages %v on %v but %v on %v. Both architectures ship the same package set. Denying.", [key, sort([x | some x in package_names(img, a)]), a, sort([x | some x in package_names(img, b)]), b])}
}

repo_violations contains v if {
	some key, img in package_images
	some arch in object.get(img, "arches", [])
	ns := versions_package_nevras(img, arch)
	count(package_names(img, arch)) != count(ns)
	v := {"code": "VERSIONS_PACKAGE_NAME_DUPLICATE", "image": key, "arch": arch, "message": sprintf("images.%v.packages.%v pins one package name twice, or pins a malformed NEVRA. Denying.", [key, arch])}
}

# --- native entries (ADR-010) ----------------------------------------------
# JSON Schema checks the shape. These rules check the meaning: the source,
# the builder and the base the entry names exist, the source pins a release
# archive that names the pinned ref, and no field of another kind is present.

native_images := {key: img |
	some key, img in versions_images
	object.get(img, "kind", missing) == "native"
}

native_required_fields := {
	"c": [["source"]],
	"python": [
		["native", "lock", "path"], ["native", "lock", "sha256"], ["native", "distribution"],
		["native", "version"], ["native", "projectUrl"], ["native", "venv"],
	],
}

native_image_language(img) := object.get(img, ["native", "language"], missing)

native_c_images := {key: img | some key, img in native_images; native_image_language(img) == "c"}

native_python_images := {key: img | some key, img in native_images; native_image_language(img) == "python"}

repo_violations contains v if {
	some key, img in native_images
	fields := array.concat(
		[["builder"], ["base"], ["containerfile"], ["native", "binary"], ["native", "installPath"]],
		object.get(native_required_fields, native_image_language(img), []),
	)
	some field in fields
	not is_string(object.get(img, field, null))
	v := {"code": "VERSIONS_NATIVE_FIELD_MISSING", "image": key, "field": concat(".", field), "message": sprintf("native entry images.%v.%v is missing. Denying.", [key, concat(".", field)])}
}

repo_violations contains v if {
	some key, img in native_images
	not object.get(img, ["native", "language"], missing) in native_languages
	v := {"code": "VERSIONS_NATIVE_LANGUAGE_INVALID", "image": key, "value": object.get(img, ["native", "language"], missing), "message": sprintf("images.%v.native.language %q is not one of %v. Denying.", [key, object.get(img, ["native", "language"], missing), native_languages])}
}

repo_violations contains v if {
	some key, img in native_images
	object.get(img, "upstreamTrust", missing) != "internal"
	v := {"code": "VERSIONS_NATIVE_TRUST_CLASS_INVALID", "image": key, "message": sprintf("native entry images.%v must declare upstreamTrust \"internal\": the builder and the base are ours and verify against the sibling repo's release key. Denying.", [key])}
}

# A native entry that also names a toolchain, a crosscheck or packages is
# another kind mislabelled, and the leg would skip the checks that kind needs.
# `firstParty` has no meaning here: a native build makes no vendor comparison.
repo_violations contains v if {
	some key, img in native_images
	some field in ["toolchain", "caSource", "build", "crosscheck", "firstParty", "packages", "variants", "repo"]
	field in object.keys(img)
	v := {"code": "VERSIONS_NATIVE_KIND_CONFLICT", "image": key, "field": field, "message": sprintf("native entry images.%v declares `%v`, which belongs to another kind. Denying.", [key, field])}
}

repo_violations contains v if {
	some key, img in native_c_images
	not object.get(img, "source", missing) in object.keys(versions_sources)
	v := {"code": "VERSIONS_NATIVE_SOURCE_DANGLING", "image": key, "message": sprintf("images.%v.source %q has no matching entry under sources. Denying.", [key, object.get(img, "source", missing)])}
}

repo_violations contains v if {
	some key, img in native_images
	some field in ["builder", "base"]
	not object.get(img, field, missing) in object.keys(object.get(input, ["versions", "bases"], {}))
	v := {"code": "VERSIONS_NATIVE_BASE_DANGLING", "image": key, "field": field, "message": sprintf("images.%v.%v %q has no matching entry under bases. Denying.", [key, field, object.get(img, field, missing)])}
}

native_source(img) := object.get(versions_sources, object.get(img, "source", missing), {})

native_archive_wellformed(src) if {
	regex.match(`^https://[^\s]+$`, object.get(src, ["archive", "url"], ""))
	regex.match(`^[0-9a-f]{64}$`, object.get(src, ["archive", "sha256"], ""))
}

# The archive must belong to the release being built. A bump that moved the
# commit and the ref but not the archive URL would compare the new commit
# with the OLD archive, and fail only at build time.
native_archive_names_ref(src) if {
	ref := object.get(src, "ref", missing)
	is_string(ref)
	url := object.get(src, ["archive", "url"], "")
	some sep in [".", "/"]
	contains(url, concat("", ["/", ref, sep]))
}

repo_violations contains v if {
	some key, img in native_c_images
	not native_archive_wellformed(native_source(img))
	v := {"code": "VERSIONS_NATIVE_ARCHIVE_MISSING", "image": key, "source": object.get(img, "source", missing), "message": sprintf("images.%v builds sources.%v, which pins no well-formed `archive` (an https url and a 64-hex sha256). A native build compares the commit with the vendor's release archive; without the pin the commit has no independent check. Denying.", [key, object.get(img, "source", missing)])}
}

repo_violations contains v if {
	some key, img in native_c_images
	src := native_source(img)
	native_archive_wellformed(src)
	not native_archive_names_ref(src)
	v := {"code": "VERSIONS_NATIVE_ARCHIVE_REF_MISMATCH", "image": key, "source": object.get(img, "source", missing), "message": sprintf("sources.%v.archive.url %q does not name the pinned ref %q. Denying.", [object.get(img, "source", missing), object.get(src, ["archive", "url"], missing), object.get(src, "ref", missing)])}
}

# A python entry has no git source: its pinned input is the lock. A `source`
# would suggest a commit that nothing checks.
repo_violations contains v if {
	some key, img in native_python_images
	"source" in object.keys(img)
	v := {"code": "VERSIONS_NATIVE_KIND_CONFLICT", "image": key, "field": "source", "message": sprintf("native python entry images.%v declares `source`; its pinned input is native.lock. Denying.", [key])}
}

# The lock lives under locks/<image key>/, so one image cannot install
# another image's lock, and is pinned by a full sha256.
repo_violations contains v if {
	some key, img in native_python_images
	not native_lock_pin_valid(key, img)
	v := {"code": "VERSIONS_NATIVE_LOCK_INVALID", "image": key, "message": sprintf("images.%v.native.lock must be {path: \"locks/%v/requirements.txt\", sha256: <64 hex>}. Denying.", [key, key])}
}

native_lock_pin_valid(key, img) if {
	object.get(img, ["native", "lock", "path"], missing) == sprintf("locks/%v/requirements.txt", [key])
	regex.match(`^[0-9a-f]{64}$`, object.get(img, ["native", "lock", "sha256"], ""))
}

# The console script runs from the venv, never from a path the RPMs own.
repo_violations contains v if {
	some key, img in native_python_images
	not native_install_path_in_venv(img)
	v := {"code": "VERSIONS_NATIVE_INSTALL_PATH_OUTSIDE_VENV", "image": key, "message": sprintf("images.%v.native.installPath %q is not under %v/bin/. Denying.", [key, object.get(img, ["native", "installPath"], missing), object.get(img, ["native", "venv"], missing)])}
}

native_install_path_in_venv(img) if {
	venv := object.get(img, ["native", "venv"], missing)
	regex.match(`^/opt/[A-Za-z0-9][A-Za-z0-9._-]*$`, venv)
	startswith(object.get(img, ["native", "installPath"], ""), concat("", [venv, "/bin/"]))
}

# --- sources ---------------------------------------------------------------
# A git tag is not a pin. Every source commit is a 40-hex SHA.

versions_sources := object.get(input, ["versions", "sources"], {})

repo_violations contains v if {
	some key, src in versions_sources
	not is_object(object.get(src, "repos", null))
	not regex.match(`^[0-9a-f]{40}$`, object.get(src, "commit", ""))
	v := {"code": "VERSIONS_SOURCE_REF_NOT_PINNED", "source": key, "value": object.get(src, "commit", missing), "message": sprintf("sources.%v.commit is not a 40-character commit SHA. Tags and branches move; commits do not. Denying.", [key])}
}

repo_violations contains v if {
	some key, src in versions_sources
	some rname, r in object.get(src, "repos", {})
	not regex.match(`^[0-9a-f]{40}$`, object.get(r, "commit", ""))
	v := {"code": "VERSIONS_SOURCE_REF_NOT_PINNED", "source": sprintf("%v/%v", [key, rname]), "value": object.get(r, "commit", missing), "message": sprintf("sources.%v.repos.%v.commit is not a 40-character commit SHA. Denying.", [key, rname])}
}

repo_violations contains v if {
	some key, src in versions_sources
	t := object.get(src, "track", missing)
	is_string(t)
	not anchored(t)
	v := {"code": "VERSIONS_TRACK_UNANCHORED", "source": key, "message": sprintf("sources.%v.track %q must be anchored with ^ and $. Denying.", [key, t])}
}

# Lockstep: every image naming a source with a `lockstep` list must appear in
# that list, and vice versa. This is what makes Dapr's three images structurally
# incapable of drifting apart.
repo_violations contains v if {
	some key, src in versions_sources
	is_array(object.get(src, "lockstep", null))
	declared := {n | some n in src.lockstep}
	actual := {ik | some ik, img in versions_images; object.get(img, "source", missing) == key}
	declared != actual
	v := {"code": "VERSIONS_LOCKSTEP_MISMATCH", "source": key, "declared": sort([n | some n in declared]), "actual": sort([n | some n in actual]), "message": sprintf("sources.%v.lockstep declares %v but the images pointing at it are %v. They must match exactly, or a partial version bump becomes possible. Denying.", [key, sort([n | some n in declared]), sort([n | some n in actual])])}
}

# --- Exception register hygiene, repo-scoped -------------------------------

repo_violations contains v if {
	not is_array(data.exceptions)
	v := {"code": "EXCEPTIONS_MALFORMED", "message": "exceptions.yaml must contain a top-level `exceptions` list. Denying."}
}

repo_violations contains v if {
	some exc in exception_list
	not object.get(exc, "image", missing) in object.keys(versions_images)
	v := {"code": "EXCEPTION_ORPHANED", "exception_id": object.get(exc, "id", missing), "message": sprintf("Exception %v targets image %q, which is not in versions.json. Prune it. Denying.", [object.get(exc, "id", missing), object.get(exc, "image", missing)])}
}

repo_violations contains v if {
	some exc in exception_list
	not exception_valid(exc)
	v := {"code": "EXCEPTION_INVALID", "exception_id": object.get(exc, "id", missing), "message": sprintf("Exception %v is malformed and waives nothing. Required: id, image, variant, package, non-empty cves[], owner, ticket, issued, expires, and a justification of at least %v characters; expires must be after issued and within %v days of it.", [object.get(exc, "id", missing), min_justification_chars, max_exception_days])}
}

repo_violations contains v if {
	some i, a in exception_list
	some j, b in exception_list
	i < j
	object.get(a, "id", missing) == object.get(b, "id", missing)
	v := {"code": "EXCEPTION_DUPLICATE_ID", "exception_id": object.get(a, "id", missing), "message": sprintf("Exception id %v appears more than once. Ids must be unique. Denying.", [object.get(a, "id", missing)])}
}

# Lapsed entries are a WARNING, not a violation. Making them fatal would
# red-light every unrelated PR on the day one expires. Expiry already does its
# real work at the leg gate, where the finding starts blocking again.
repo_warnings contains w if {
	some exc in exception_list
	exception_has_required_fields(exc)
	exception_dates_parse(exc)
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry <= evaluated_at_ns
	w := {"code": "EXCEPTION_EXPIRED", "exception_id": exc.id, "expires": exc.expires, "owner": exc.owner, "message": sprintf("Exception %v expired on %v. Re-triage or prune it.", [exc.id, exc.expires])}
}

repo_warnings contains w if {
	some exc in exception_list
	exception_valid(exc)
	expiry := time.parse_rfc3339_ns(exc.expires)
	expiry > evaluated_at_ns
	expiry < evaluated_at_ns + (expiry_warning_days * ns_per_day)
	w := {"code": "EXCEPTION_EXPIRING_SOON", "exception_id": exc.id, "expires": exc.expires, "owner": exc.owner, "message": sprintf("Exception %v expires %v.", [exc.id, exc.expires])}
}
