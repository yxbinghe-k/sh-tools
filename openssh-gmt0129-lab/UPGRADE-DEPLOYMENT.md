# Production deployment status and device upgrade procedure

## Release status

**This archive is a validation/build kit, not a production release. Do not use
it to replace or upgrade the system OpenSSH service on existing devices.** The
10.6p2 builds were installed only under an isolated temporary prefix. No
system SSH daemon, service unit, host key, firewall rule, or system SSH
configuration was changed during validation.

The current test evidence establishes that the pinned code builds on Ubuntu
22.04 ARM64 and openEuler 24.03 x86_64, passes the recorded unit tests, and
interoperates with the pinned gmputty and ordinary OpenSSH peers. It does not
establish conformance to GM/T 0129-2023, production security, or safe upgrade
and rollback on deployed devices.

The KAP UID compatibility delta was added for the tested gmputty revision.
It has not been validated against the normative GM/T 0129-2023 requirements.
Until that delta and the full protocol behavior are reviewed and verified,
this build must remain a lab prototype. Interoperability with gmputty alone is
not sufficient for a formal release.

## What can be installed today

The release tarball contains checksummed source archives for the pinned
OpenSSH 10.6p2 and GMPutty commits. Options 2.1/2.2 build OpenSSH into the
release directory's `build/` prefix; option 3 builds and installs GMPutty
client tools to the selected local bin directory. Option 4 can switch the
active systemd SSH daemon to a separate unit using the existing
`/etc/ssh/sshd_config` and host keys. Option 5 restores the saved native
service's active/enabled state and listener. The service switch does not edit
firewall rules, SSH configuration, or host keys. It has not been performed on
either host; testing so far has used read-only checks and package-manager
simulations. See [INSTALL.md](./INSTALL.md) for the interactive workflow.
After option 2, inspect the staged client with `build/openssh-prefix/bin/ssh
-V`; the script now checks both staged `ssh` and `sshd` for 10.6p2. Plain
`ssh -V` reports the operating system's client because the build does not
replace `/usr/bin/ssh`. Option 4 controls the server daemon separately.

The archive contains checksummed offline dependency repositories for Ubuntu
22.04 ARM64 (157 `.deb` files, about 124 MB downloaded) and openEuler 24.03
x86_64 (426 RPMs, about 254 MB). Option 1.1 supports only these exact
OS/version/architecture combinations, uses a local-only package source,
previews the transaction, refuses removals, and asks before installation. The
Ubuntu closure was acquired in download-only mode. APT and DNF dry-runs against
the local bundles passed without package changes. Other combinations use
option 1.2 or matching local media.

## Requested interactive menu and current implementation status

The script menu follows the requested six-part boundary and is bilingual:

```text
1. Check/install build dependencies / 检查并安装构建依赖项
   1.1 Check and install locally / 检查并本地安装
   1.2 Check and install online / 检查并在线安装
2. Deploy OpenSSH 10.6p2 / 部署 OpenSSH 10.6p2
   2.1 Check and install locally / 检查并本地安装
   2.2 Check and install online / 检查并在线安装
   2.3 Apply SMx support.patch / 应用 SMx support.patch
3. Deploy GMPutty application / 部署 GMPutty 应用
   3.1 Check/install locally, launch and self-test / 检查并本地安装、启动和自测
   3.2 Check/install online, launch and self-test / 检查并在线安装、启动和自测
4. Stop local sshd and enable OpenSSH SMx support / 停用本机 sshd 并启用 OpenSSH SMx support 版本
5. Roll back local sshd to the previous version / 回滚本机 sshd 服务至之前版本
6. Exit / 退出
```

The menu now builds from bundled sources for local use, installs GMPutty
client tools, and has explicit systemd switch and rollback actions. The
service switch supports one effective SSH port on systemd hosts and refuses
socket activation, ambiguous native services, unsafe release-directory
permissions, invalid OpenSSH configuration, incomplete state, and execution
from an SSH session (stopping sshd could kill the installer). It also refuses
masked native units because they cannot be safely restarted by the rollback
path. Listener verification failures now use the common rollback routine,
which disables the temporary unit and removes it after native-service recovery
succeeds. It requires a local/out-of-band console, asks for an independent SSH
login, and invokes rollback when that check fails. Option 1.1 uses the bundled
offline repositories for the supported combinations; option 1.2 uses the
detected online package manager. GTK 3 headers are optional.

Specific corrections:

- **“Install and enable GMPutty” is not a service operation.** GMPutty
  provides client tools such as `plink` and `puttygen`; it is not an SSH
  daemon. The menu should install the client commands and run a local version
  or connection self-test. It must not create or enable a system service for
  GMPutty.
- **Apply SMx support before building.** The patch changes OpenSSH source, so
  option 2.3 must verify the pinned source revision and patch hash, check
  applicability, apply the patch, and record the result before compilation.
  The separate gmputty KAP compatibility delta must be identified and reviewed
  separately; it must not be silently bundled under the upstream SMx patch.
- **Source and dependency bundles are separate.** The source archives are
  checksummed; offline dependency repositories cover Ubuntu 22.04 ARM64 and
  openEuler 24.03 x86_64 only.
- **Online installation must preview first.** Resolve packages from the host's
  detected supported package manager, display upgrades/removals and the exact
  transaction, reject unexpected removals, then ask before applying it. Save
  package policy and transaction logs. Do not assume every Linux distribution
  uses the same package names or service manager.
- **Service switching has a bounded, same-port design.** Option 4 validates
  the new daemon against the current configuration, records the native
  service's enablement state and effective port, then disables the native
  service and enables a separate systemd unit on that same port. It does not
  alter firewall or SSH config. It requires an independent new SSH login and
  automatically restores the native service if start/listener/login checks
  fail. It refuses socket activation and multiple effective ports. This is
  not a seamless handover: the old daemon must release the port before the new
  daemon can bind it. New connections may see a brief interruption, and
  stopping the old service may terminate existing sessions. Zero-downtime
  handover would require a separately engineered and tested socket-activation
  or proxy front end, which is not included.
- **Rollback is a first-class operation.** Option 5 validates the protected
  state file and generated unit, displays the restoration plan, stops the
  SMx unit, restores the native service's saved enablement state, and verifies
  the original listener. The script leaves native binaries, host keys, and
  `/etc/ssh` untouched, so rollback does not need to reconstruct those files.
- **Do not claim GM/T conformance.** The implementation remains a prototype
  with an open protocol review and no independent cryptographic review. The
  menu's practical OpenSSH SMx support does not imply GM/T 0129-2023
  compliance.

The menu must remain interactive and accept no operational command-line
flags. It should clearly identify its supported OS/package-manager/service
manager backends and refuse untested combinations rather than guessing.

## Required gates before production deployment

Do not upgrade original devices until a separately versioned release has all
of the following:

1. A protocol review against the complete GM/T 0129-2023 normative text,
   including the KAP UID behavior, algorithm negotiation, key exchange,
   authentication, rekeying, error handling, and downgrade behavior.
2. An independent cryptographic and security review of the patch and its
   dependencies, plus interoperability vectors beyond the current gmputty
   prototype.
3. A production build matrix for every target OS release and CPU architecture,
   including service-manager, PAM, privilege-separation, SELinux/AppArmor,
   and system configuration compatibility.
4. A signed release manifest with source revisions, patch hashes, compiler
   and dependency versions, binary hashes, and a tested software bill of
   materials. If offline installation is required, include and verify the
   exact architecture/OS-specific dependency packages.
5. An interactive device installer with preflight checks, a verified backup
   of the current daemon/configuration/service state, a parallel test daemon
   on a separately approved port, health checks from a second session, and a
   tested rollback that restores the previous service and connectivity.
6. A canary rollout on explicitly approved devices, followed by documented
   acceptance results before wider deployment.

## Safe rollout outline for a future approved release

The following is a release-planning outline, **not an executable procedure for
this prototype**:

1. Inventory the device OS, architecture, current OpenSSH package/version,
   service name, active SSH port, firewall backend, and local configuration
   overrides. Confirm console or out-of-band recovery access.
2. Verify the signed release manifest and package hashes. Review the exact
   package transaction and do not proceed if it removes or unexpectedly
   replaces packages.
3. Save a restorable copy of the current SSH binaries/package version,
   `/etc/ssh`, service units/drop-ins, host keys, and firewall state. Keep
   private host keys protected and do not place them in the deployment
   artifact.
4. Install the new daemon side-by-side and start it on an approved temporary
   port while leaving the current SSH service and port untouched. Validate
   configuration syntax, authentication, required GM algorithms, standard
   SSH compatibility, and an independent second login.
5. Switch the service only after the second login and health checks succeed.
   Keep the existing session open and retain the previous daemon and
   configuration until post-upgrade checks pass.
6. If any check fails, restore the previous service/configuration and port
   rules, restart the previous daemon, and verify a fresh login before ending
   the recovery session.

For a future production rollout, each step must be implemented and tested in
the release installer for the target distributions. Do not copy/paste these
planning steps as shell commands on production devices.
