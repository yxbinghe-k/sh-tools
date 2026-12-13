# OpenSSH ShangMi SSH interoperability lab

This is a reproducible, isolated build and loopback test kit for the OpenSSH
ShangMi patch and the `gmputty` client. It is a development prototype; a
successful SSH handshake does not certify conformance to GM/T 0129-2023.

The official catalog identifies GM/T 0129-2023 as the current SSH密码协议规范,
effective 2024-06-01 ([SAMR catalog](https://std.samr.gov.cn/hb/search/stdHBDetailedCNF?id=1BF26B7A9FF1FD76E06397BE0A0A81D8),
[State Cryptography Administration notice](https://www.nca.gov.cn/sca/xxgk/2023-12/23/content_1061160.shtml)).
Obtain and review the normative text before making any compliance claim.

## What this kit builds

- OpenSSH portable `V_10_6_P2`, commit
  `d449e662b6b8b8cb20e852d8084c269af1c5e8f1`, with the bundled opt-in SMx
  patch from `yxbinghe-k/openssh-shangmi`.
- `gmputty`, commit `c3c0d2d2da124c78d7d3d7cc07fd7c67b11da32e`.
- A narrowly scoped compatibility delta for the OpenSSH KAP UID. The upstream
  patch derives this UID from the SSH KEX transcript/session ID; gmputty uses
  the 16-byte value `01 02 03 04 05 06 07 08` repeated twice. The exact upstream
  patch did not interoperate with this gmputty revision. The delta aligns the
  isolated test server with gmputty's current implementation. This choice must
  be checked against the normative protocol requirements before deployment.

The compatibility delta is kept separate from the upstream patch so its
behavior and provenance stay visible. Do not replace either file with an
unreviewed newer version.

`gmputty` is a normal client application, not a daemon. Install its GUI app
on desktop systems; the command-line tools can be offered separately for
headless systems.

The upstream `Add opt-in SM2/SM3/SM4 support` patch is an additive feature
patch, not a GM-only mode switch: its new algorithms are registered but are
not added to OpenSSH's default proposals. Ordinary OpenSSH peers can continue
to negotiate standard algorithms. The separate KAP UID delta is the
gmputty-specific interoperability adjustment; it is not what preserves
ordinary SSH compatibility.

The SMx patch is applied to the pinned OpenSSH 10.6p2 source tree before
configuration and compilation. The menu verifies the source archive revision
and patch hashes, then applies the upstream patch and the separately identified
KAP compatibility delta.

## Build and test

Run the script without arguments:

```sh
bash build.sh
```

The interactive menu follows the requested six-part deployment outline and is
bilingual (English/中文). The release bundle includes checksummed source
archives for the pinned OpenSSH and GMPutty commits, so build and application
installation can run without network access when the target already has its
development dependencies. The dependency installer supports online APT,
DNF/YUM, Zypper, and Pacman, and includes offline repositories for the exact
Ubuntu 22.04 ARM64 and openEuler 24.03 x86_64 builds. Option 2.3 applies the
bundled patch set to the pinned 10.6p2 source.
Option 4 stages a separate systemd unit and switches from the detected native
SSH service only after a configuration check, a saved state record, and
interactive confirmation of an independent login. Option 5 restores the
saved native service state. Neither option changes the SSH config, host keys,
firewall, or port. Service switching refuses to run inside an SSH session
because stopping sshd may terminate the installer; use a local or out-of-band
console. It also refuses masked native units and runs the same rollback routine
if the replacement listener check fails, including disabling and removing the
temporary unit when recovery succeeds. It still requires end-to-end recovery
verification on each target OS.

This same-port switch is not seamless: the old daemon must release the
listening port before the new daemon can bind it, so new connections may see a
brief interruption, and stopping the old service may terminate existing
sessions. This release verifies and rolls back the transition; it does not
promise zero downtime. A true no-drop handover requires a separately engineered
stable socket-activation or proxy front end and per-connection daemon lifecycle,
which are outside this release.
The SMx test binds only to
`127.0.0.1`, uses temporary SM2 keys, tests public-key login, then forces rekey
during a 1 MiB transfer and compares the received bytes. The standard SSH test
checks stock-client to patched-server and patched-client to stock-server using
classical SSH algorithms, with 64 KiB byte comparisons in both directions.
Neither test modifies firewall rules, routes, system SSH configuration, or
system service units. Temporary servers and files are cleaned up on success,
failure, or interruption.

This is a locally buildable deployment kit, not a claim of GM/T 0129-2023
conformance or a signed production release. See
[UPGRADE-DEPLOYMENT.md](./UPGRADE-DEPLOYMENT.md) for release status and the
requirements that remain before production deployment.

The source review found that the current patch set implements opt-in SMx
algorithms inside ordinary OpenSSH transport and a gmputty-specific KAP
profile; it does not implement the GM/T 0129-2023 wire protocol. See
[PATCH-REVIEW.md](./PATCH-REVIEW.md) for findings and the required redesign.

Online dependency installers are APT, DNF/YUM, Zypper, and Pacman. Offline
dependency repositories are bundled for Ubuntu 22.04 ARM64 (157 package files,
about 124 MB download size) and openEuler 24.03 x86_64 (426 RPMs, about 254 MB).
The uncompressed, checksummed inputs are also available in this repository:
[`sources/`](./sources/), [`patches/`](./patches/), and the validated target
repositories under [`offline/`](./offline/). The offline tree contains only the
complete Ubuntu 22.04 ARM64 and openEuler 24.03 x86_64 dependency sets.
The installer accepts those exact OS/version/architecture combinations only,
checks every bundled file, disables external repositories for local install,
shows the package plan, refuses removals, and asks before applying it. The
Ubuntu closure was acquired in download-only mode; package acquisition made no
installation changes. Native compilation uses the host architecture; the kit
does not cross-compile.
OpenSSH is staged in this directory's `build/` subdirectory. The build step
checks that the staged `ssh` and `sshd` both report 10.6p2; use
`build/openssh-prefix/bin/ssh -V` to inspect the staged client. It does not
replace `/usr/bin/ssh`, so plain `ssh -V` continues to report the OS package.
Option 4 separately activates the staged daemon as a side-by-side systemd
service. Keep the release directory in a root-owned, non-writable location if
using the service switch.

## Validation recorded for this revision

OpenSSH portable 10.6p2 was subsequently validated on both requested devices:
Ubuntu 22.04 ARM64 at `192.168.100.231` and openEuler 24.03 x86_64 at
`192.168.100.253`. The pinned source and original interoperability patches passed checks; builds,
486 OpenSSH KEX tests, 96 gmputty tests, and isolated SM2 loopback tests passed
on each host. Standard SSH client/server interoperability also passed in both
directions on each host. See
[DEVICE-VALIDATION-10.6P2.md](./dist/DEVICE-VALIDATION-10.6P2.md).
The historical 10.6p1 device records below are retained separately.

The reviewed peer-point hardening patch was added after those device tests.
It was compiled in the isolated local validation tree and the OpenSSH KEX
unit suite passed again (486 tests). The devices have not yet been retested
with this hardening patch.

Tested in the isolated Kali Linux 2026.3 x86_64 environment with GCC 16.2.0,
OpenSSL 3.6.4, and CMake 4.3.4:

- gmputty `plink`, `puttygen`, and `testcrypt` targets compiled.
- Patched OpenSSH 10.6p2 configured, compiled, and installed under the kit's
  isolated build prefix.
- OpenSSH's KEX unit test passed: **486 tests ok**.
- The unmodified upstream patch and gmputty did not connect: the client rejected
  the server's host-key signature during KEX. With the compatibility delta,
  gmputty completed `sm2-sm3`, `sm2`, `sm4-ctr`, and `hmac-sm3` negotiation and
  SM2 public-key login.
- A 1 MiB loopback transfer with a 64 KiB server rekey limit completed with
  byte-for-byte identical output and repeated `sm2-sm3` rekeys.
- The patched OpenSSH client/server also completed an SM2 public-key login on
  the loopback test server.

The PuTTY Python cryptographic suite was not run in the local x86_64
environment. The repository's README reports upstream interoperability tests,
but those reports are not a substitute for reproducing them here. ARM64
validation on Ubuntu 22.04.4 is recorded in
[DEVICE-VALIDATION-231.md](./DEVICE-VALIDATION-231.md): dependencies installed
from a reviewed plan with no removals, both projects compiled natively, both
unit-test suites passed, and the isolated loopback test passed. No system
OpenSSH service or configuration was changed, and no third-party
cryptographic review has been performed.

The APT dependency menu refreshes package metadata, records installed/candidate
versions, simulates and displays the complete install/upgrade plan, and asks
for confirmation before changing packages. When needed to resolve the
requested build dependencies, it permits candidate updates to held packages
only within that transaction; it never clears holds globally and refuses any
plan that removes packages. It captures the original hold list and restores any
hold markers that APT changes during the approved package transaction. If APT
cannot resolve the plan, it stops before installing anything and saves the
output under `build/logs/`. When the resolver reports no package actions, the
menu skips the write transaction and hold restoration entirely, then checks
whether the build prerequisites are already available.

The openEuler 24.03 LTS x86_64 validation on `192.168.100.253` is recorded in
[DEVICE-VALIDATION-253.md](./DEVICE-VALIDATION-253.md), including its DNF policy
snapshot and the four newly installed build dependencies. The 253 validation
passed compilation, both unit-test suites, and the isolated loopback test. No
APT commands were used on that DNF-based host. APT and DNF package policy
snapshots are retained beside this README for deployment planning. Ubuntu 231's
before/after APT policies, package status, and captured test logs are in
[`231-logs-20261213/`](./231-logs-20261213/).

The reproducible menu, patches, install instructions, patch review, production
deployment status, validation reports, and retained policy/test evidence are bundled in
the 10.6p2 build kit. GitHub stores the kit as five parts under `dist/`; follow
[`dist/TRANSFER.md`](./dist/TRANSFER.md) to reassemble and verify the archive.
The earlier unversioned archive remains the historical 10.6p1 kit.

## Source and licensing

The two upstream projects retain their own licenses. Their source repositories
and exact revisions are pinned in `build.sh`; the upstream OpenSSH patch license
and PuTTY license text are included under `patches/`.
