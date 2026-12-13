# OpenSSH 10.6p2 validation on 231 and 253

Date: 2026-12-13 (Asia/Shanghai)

## Pinned sources

- OpenSSH portable tag `V_10_6_P2`, commit
  `d449e662b6b8b8cb20e852d8084c269af1c5e8f1` ([official release notes](https://www.openssh.org/releasenotes.html)).
- gmputty commit `c3c0d2d2da124c78d7d3d7cc07fd7c67b11da32e`.
- The bundled ShangMi patch and the separate gmputty KAP compatibility patch
  both passed their apply checks against the pinned 10.6p2 source on both hosts.

## Results by host

| Host | System / architecture | OpenSSL / zlib | Build | OpenSSH KEX tests | gmputty tests | Interoperability |
| --- | --- | --- | --- | ---: | ---: | --- |
| `192.168.100.231` (`CN-231`) | Ubuntu 22.04, aarch64 | 3.0.2 / 1.2.11 | Passed | 486 passed | 96 passed | Passed |
| `192.168.100.253` (`Dev253`) | openEuler 24.03, x86_64 | 3.0.12 / 1.2.13 | Passed | 486 passed | 96 passed | Passed |

The isolated binaries identify themselves as `OpenSSH_10.6p2`. On each host,
gmputty completed an SM2 public-key login to the patched server, transferred
1 MiB with a byte-for-byte comparison, and recorded 64 server rekey events.

The standard SSH compatibility test also passed in both directions on each
host: the system OpenSSH client connected to the patched server, and the
patched OpenSSH client connected to a temporary system OpenSSH server. The
test used standard `curve25519-sha256`, `ssh-ed25519`, `aes128-ctr`, and
`hmac-sha2-256` algorithms, then verified a 64 KiB transfer byte-for-byte in
each direction. The stock client/server versions were OpenSSH 8.9p1 on 231 and
OpenSSH 9.3p2 on 253.

## Isolation and cleanup

- Each host used a new lab directory:
  `/tmp/openssh-gmt0129-10.6p2-validation/`.
- All compilation and installation stayed under that directory's `build/`
  tree. Existing 10.6p1 lab directories were left intact.
- Build dependencies were already present. No APT or DNF command was run and
  no package transaction took place.
- Temporary test servers listened only on `127.0.0.1:22222`, `:22223`, and
  `:22224`. Final checks found no listeners and no `loopback.*` or
  `standard-compat.*` temporary test directories on either host.
- The system OpenSSH service and configuration, firewall, and persistent
  network configuration were not changed.
- The configured loopback test initially exposed that `plink` inherited the
  menu's standard input. The test commands now read from `/dev/null`; the
  loopback test then passed on both hosts and the menu returned normally.
- The standard compatibility test initially used a `UsePAM` option that was
  not accepted consistently by the two isolated builds. That optional line
  was removed, explicit `sshd -t` checks were added, and the final
  compatibility runs passed on both hosts.
- Configure/build logs and source trees remain on each host under the lab
  directory. The unit and loopback test results are recorded above.

## Scope

This confirms that the pinned patched prototype builds and interoperates with
the pinned gmputty revision on these two native architectures. It does not
certify GM/T 0129-2023 conformance or replace review against the normative
standard and an independent cryptographic audit. The KAP compatibility patch
remains a prototype-specific delta.
