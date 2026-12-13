# ARM64 device validation record: 192.168.100.231

Date: 2026-12-13 (Asia/Shanghai)

## Host and safeguards

- Host: `CN-231`, Ubuntu 22.04.4 LTS, `aarch64`, accessed directly over SSH.
- The lab ran from `/tmp/openssh-gmt0129-device-test-20261213/openssh-gmt0129-lab/`.
- Source downloads used `192.168.100.233:10808` only in the build process
  environment. No system proxy settings were changed.
- Compilation and tests used the lab's isolated `build/` tree and OpenSSH
  prefix. The system SSH binaries, service, configuration, firewall, and
  network settings were not changed.
- The loopback sshd listened only on `127.0.0.1:22222`. After testing, the
  listener and test processes were absent.

## APT dependency transaction

Before installation, APT metadata was refreshed and the lab script recorded
package policy, simulated the scoped transaction, and displayed it for review.
The reviewed plan had **14 upgrades, 26 new packages, and 0 removals**. The
transaction updated held compiler, OpenSSL, and Python runtime packages only
to their current Jammy repository candidates in this install command; no holds
were globally cleared. APT changed the hold selection on 13 upgraded packages;
those exact pre-existing holds were restored from the saved package-state
baseline. The 1,187 originally held installed-package selections then matched
the baseline exactly. APT history confirms the actual transaction matched the
preview, and package status checks report all requested build dependencies
installed. Packages and upgrades remain installed as requested.

Notable resulting versions include `libssl3`/`libssl-dev` `3.0.2-0ubuntu1.31`,
`python3` `3.10.6-1~22.04.1`, `gcc-11-base` `11.4.0-1ubuntu1~22.04.4`,
`gcc-12-base` `12.3.0-1ubuntu1~22.04.4`, and `cmake`
`3.22.1-1ubuntu1.22.04.2`.

## Build and tests

- OpenSSH portable tag `V_10_6_P1` resolved to
  `a8c72b842423f0774f542d3c2197247c3dd28d74`.
- gmputty was checked out at
  `c3c0d2d2da124c78d7d3d7cc07fd7c67b11da32e`.
- Both bundled patches passed their apply checks; native ARM64 compilation
  completed for OpenSSH, gmputty `plink`, `puttygen`, and `testcrypt`.
- OpenSSH KEX unit tests passed: **486 tests**.
- gmputty Python cryptographic tests passed: **96 tests**.
- Isolated loopback test passed SM2 public-key login, a byte-for-byte verified
  1 MiB transfer, and **64 server rekey events**.
- The first scripted loopback attempt stopped before starting sshd because its
  prefilled input omitted the second temporary-key passphrase confirmation.
  The corrected run passed; the port was confirmed closed afterward.

The retained pre/post APT snapshots (including the pre-transaction package
selection list and restored hold list), package status, and full lab logs are in
[`231-logs-20261213/`](./231-logs-20261213/). The original test directory and
build outputs remain on 231 for this validation session.

## Limits

These results validate this pinned prototype on this Ubuntu ARM64 host and
reproduce gmputty interoperability. They do **not** establish GM/T 0129-2023
conformance or replace an independent cryptographic review. The KAP
compatibility delta remains a prototype-specific change that must be checked
against the normative protocol before deployment.
