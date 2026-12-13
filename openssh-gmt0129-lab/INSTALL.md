# Isolated build kit installation

This archive prepares an isolated OpenSSH ShangMi prototype build. It does not
replace the operating system's SSH client/server, install a service, alter
firewall/network settings, or claim GM/T 0129-2023 conformance.

## Install and run

1. Extract the archive to a writable directory.
2. Run `bash build.sh` with no arguments.
3. Choose **Check build environment** to review the OS, architecture,
   package manager, compiler, and development libraries.
4. Choose **Install build dependencies** to review and approve the package
   manager's simulated transaction. On APT systems, the script refuses any
   plan that removes packages and scopes held-package candidate updates to
   this dependency transaction. It records the pre-transaction hold list and
   restores any original hold markers changed by APT during the upgrade.
5. Choose **Fetch pinned sources and build**. Source revisions and bundled
   patches are verified before compilation. The output stays under `build/`.
6. Choose **Run OpenSSH and gmputty unit tests**, then **Run isolated loopback
   interoperability/rekey test**.

For restricted networks, set `HTTP_PROXY` and `HTTPS_PROXY` in the environment
before launching the menu. The script does not change global proxy settings.

Supported package managers are APT, DNF/YUM, Zypper, and Pacman. Dependency
names are selected at runtime. Native compilation requires a supported host
architecture and the project's source-download URLs to be reachable.

## Validation

This revision was built and tested on Ubuntu 22.04.4 ARM64 (`192.168.100.231`)
and openEuler 24.03 LTS x86_64 (`192.168.100.253`). See the two
`DEVICE-VALIDATION-*.md` reports and their retained package/log evidence.

The tested KAP compatibility delta is prototype-specific and still needs
review against the normative GM/T 0129-2023 text. These tests establish
interoperability with the pinned gmputty revision, not standards compliance or
independent cryptographic assurance.
