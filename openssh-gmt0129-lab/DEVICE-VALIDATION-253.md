# openEuler validation record: 192.168.100.253

Date: 2026-12-13 (Asia/Shanghai)

## Host and scope

- Host: `192.168.100.253`, openEuler 24.03 LTS, x86_64.
- The lab ran from `/tmp/openssh-gmt0129-253-validation-20261213/openssh-gmt0129-lab/`.
- The selected OpenSSH and gmputty commits and bundled patches were verified
  before compilation. The OpenSSH tag resolved to commit
  `a8c72b842423f0774f542d3c2197247c3dd28d74`; gmputty was pinned to
  `c3c0d2d2da124c78d7d3d7cc07fd7c67b11da32e`.
- GitHub access for this build used `192.168.100.233:10808` only in the
  build command's proxy environment. No global proxy configuration was changed.
- The work used a separate build prefix and temporary test files. The system
  OpenSSH executable, service, SSH configuration, firewall, and persistent
  network settings were not changed. The test SSH listener was bound only to
  `127.0.0.1:22222` and was verified absent after the test.

## Package manager and dependency record

This host uses DNF, not APT. Its DNF policy snapshot is retained in
[`dnf-policy-253-20261213.txt`](./dnf-policy-253-20261213.txt). Before the
dependency transaction, the requested build tools were already present except
for CMake. The script's simulated DNF plan showed four packages to install and
no upgrades. DNF transaction 32 completed successfully and installed:

```text
cmake-3.27.9-7.oe2403.x86_64
cmake-data-3.27.9-7.oe2403.noarch
cmake-rpm-macros-3.27.9-7.oe2403.noarch
jsoncpp-1.9.5-5.oe2403.x86_64
```

The packages remain installed, as requested for later deployment planning. The
retained host logs include `build/logs/dnf-dependency-plan.log`,
`build/logs/dnf-install.log`, and DNF history transaction 32.

## Build and tests

- Pinned OpenSSH 10.6p1 with the bundled ShangMi patch compiled and installed
  under the temporary lab prefix.
- Pinned gmputty compiled, including `plink`, `puttygen`, and `testcrypt`.
- OpenSSH KEX unit tests passed: **486 tests ok**.
- gmputty Python cryptographic suite passed: **96 tests**.
- The isolated interoperability test passed SM2 public-key login, transferred
  1 MiB with a byte-for-byte comparison, and recorded **64 server rekey events**.
- The interactive test menu initially exposed an EXIT-trap scoping issue when
  key generation was interrupted. The loopback cleanup now safely handles
  unset local variables and removes only its own temporary directory. Shell
  syntax was checked, and the complete loopback test passed after this fix.

The captured transcripts and package-manager evidence were copied beside this
record: [253-build-menu.log](./253-build-menu.log),
[253-unit-tests.log](./253-unit-tests.log),
[253-loopback-test.log](./253-loopback-test.log),
[253-dnf-dependency-plan.log](./253-dnf-dependency-plan.log), and
[253-dnf-install.log](./253-dnf-install.log). The original build products and
full transcripts also remain on 253 in its temporary lab directory.

## Limits

This validates the pinned prototype on this openEuler x86_64 host. It does not
certify GM/T 0129-2023 conformance, replace an independent cryptographic review,
or validate the separate ARM64 Ubuntu 22.04 host. The required APT policy
snapshot for that Ubuntu host is retained in
[`apt-cache-policy-231-20261213.txt`](./apt-cache-policy-231-20261213.txt), and
its package-resolution failure is documented in
[`DEVICE-VALIDATION-231.md`](./DEVICE-VALIDATION-231.md).
