# OpenSSH ShangMi patch review

Review date: 2026-12-13

## Decision

**The current patch set is not a GM/T 0129-2023 implementation and is not
eligible for production deployment as the requested GM/T SSH service.** It is
an opt-in SM2/SM3/SM4 extension carried inside the ordinary OpenSSH transport
protocol, plus a gmputty-specific KAP compatibility modification. The test
results demonstrate that this prototype interoperates with the pinned
gmputty commit; they do not demonstrate conformance to GM/T 0129-2023.

The standard's official catalogue entry identifies GM/T 0129-2023 as the
current SSH cryptography protocol specification, effective 2024-06-01. The
official entry is metadata, not the normative text. A publicly accessible
preview of the standard describes its own protocol version and transport
messages (including `SSH_MSG_KEX_REQUEST`, `SSH_MSG_KEX_REPLY`, and
`SSH_MSG_KEX`) rather than the ordinary OpenSSH ECDH_INIT/ECDH_REPLY flow used
by this patch. This is a material wire-protocol difference, not a missing
configuration option.

## Findings

### Blocker: transport protocol does not match the standard profile

The patch registers `sm2-sm3` as an OpenSSH KEX algorithm and routes it
through OpenSSH's existing ECDH transport. Its exchange therefore continues
to use the SSH identification, `SSH_MSG_KEXINIT`, and ordinary ECDH init/reply
packet framework. The standard preview describes a separate GM/T transport
version and key-agreement message flow. A peer implementing that profile
cannot be assumed to interoperate with this patched OpenSSH server.

**Disposition:** replace this transport adaptation with an implementation of
the standard's version negotiation, packet formats, algorithm identifiers,
key agreement, and authentication flows. Do not attempt to address this by
renaming algorithms or changing `sshd_config` values.

### Blocker: the KAP compatibility delta is prototype-specific

The compatibility delta replaces the upstream transcript-derived identity
with a fixed 16-byte value. The pinned gmputty source also documents a
simplified KAP profile in which each ephemeral key pair is reused as the
profile's long-term key pair. The fixed identity and this simplified profile
are observable protocol choices. Interoperability tests alone cannot prove
that either matches GM/T 0129-2023 or the referenced SM2 key-exchange
requirements.

**Disposition:** retain this delta only in a clearly labelled research
branch. Remove it from any formal release until every identity, key role,
confirmation, KDF input, and key lifecycle rule has been checked against the
normative text and vectors.

### Deferred: the current build omits the graphical GMPutty application

The validation builder configures `PUTTY_GTK_VERSION=NONE` and only builds
`plink`, `puttygen`, and `testcrypt`. That validates command-line tooling, but
does not deliver the ordinary graphical GMPutty application for desktop
systems.

**Disposition:** GMPutty is a normal client application. Install the GUI app
on desktop systems and offer command-line tools separately for headless
systems. The current validation build is CLI-only; GUI packaging can be added
separately and does not block the OpenSSH 10.6p2 server package. There is no
GMPutty service to enable.

### Medium: peer point validation has a tri-state check bug

In the OpenSSH patch's KAP helper, `EC_POINT_is_on_curve()` is tested with a
logical negation. OpenSSL returns 1 for on-curve, 0 for off-curve, and -1 on
error; the current expression treats -1 as success. The surrounding OpenSSH
public-key validation provides another check today, but the local check should
still be corrected to require the return value to equal 1.

**Disposition:** fixed in `patches/openssh-kap-point-check.patch`, applied
idempotently by the build workflow. It now requires the return value to equal
1. A controlled negative/error-path test remains required. This code-level
fix does not resolve the wire-protocol nonconformance blockers above.

### High: the current loopback test is not a standards conformance test

The existing tests verify successful login, transfer equality, and repeated
rekeys between two builds of the same prototype. They do not test the
standard's packet-level transcript, peer interoperability with an
independent GM/T implementation, protocol negative cases, certificate
authentication, password authentication, or conformance vectors.

**Disposition:** create independent, standard-derived vectors and a peer test
matrix. Require both directions, all required authentication methods, malformed
packet handling, failed key confirmation, downgrade behavior, and rekey edge
cases before release consideration.

### High: production service integration does not exist

The current builder installs into its private `build/openssh-prefix`; the
result is not a production package. It has no device installer, distro-native
package, service integration, migration of the original SSH configuration,
verified host-key handling, or tested service rollback.

**Disposition:** implement a separate interactive installer only after the
protocol implementation and release scope are approved. Build offline bundles
per OS release and architecture with complete dependency closure and hashes.
Stage the new server on a second port, require an independent second login,
and preserve a tested rollback path before any switch.

## Corrected release scope

The present artifact remains a **prototype build/validation kit**. The
requested formal release needs a new protocol implementation and review, not
just a packaging change. The current SMx patch can remain useful as
experimental algorithm support for ordinary OpenSSH peers, but that is a
different product from a GM/T 0129-2023 SSH client/server.

GMPutty is installed as an application on the corresponding target system.
It is not a system daemon. Its desktop and command-line builds, package
dependencies, and target OS/architecture must be represented in the release
bundle and independently tested.

## Sources and limits

- Official standard catalogue: [GM/T 0129-2023, SAMR National Standards
  Information Public Service Platform](https://std.samr.gov.cn/hb/search/stdHBDetailedCNF?id=1BF26B7A9FF1FD76E06397BE0A0A81D8).
- Standard preview used for protocol-flow comparison: [GM/T 0129-2023 full-text
  preview](https://www.bzchaxun.com/view/6000002013000000.html). This is a
  third-party preview; verify implementation details against an authorized
  normative copy before claiming compliance.
- Pinned gmputty source comment: `crypto/ecc-sm2.c`, function
  `sm2_kap_shared_key` at the validated commit. It explicitly describes the
  simplified ephemeral-as-long-term-key profile used by the prototype.
- Local patch sources: [openssh-shangmi.patch](./patches/openssh-shangmi.patch)
  and [gmputty-kap-compat.patch](./patches/gmputty-kap-compat.patch).
