# Isolated build kit installation

This archive contains the pinned OpenSSH/GMPutty source archives and interactive
build/deployment menu. It does not claim GM/T 0129-2023 conformance.

This is not a production device-upgrade package. See
[UPGRADE-DEPLOYMENT.md](./UPGRADE-DEPLOYMENT.md) for the current release status,
production gates, and a non-executable rollout outline.

## Install and run

1. Extract the archive. For service activation, place it in a root-owned
   directory that is not writable by group or other users.
2. Run `bash build.sh` with no arguments.
3. The bilingual menu follows the six requested sections: build dependencies,
   OpenSSH 10.6p2, GMPutty, SSH service switch, rollback, and exit.
4. Option 1.1 installs build dependencies from the bundled local repository
   on Ubuntu 22.04 ARM64 or openEuler 24.03 x86_64. It verifies package hashes,
   disables network repositories, previews the exact transaction, rejects
   removals, and asks before installation. The Ubuntu set is about 124 MB
   downloaded (157 package files); the openEuler repository is about 254 MB
   (426 RPMs). GTK 3 headers are an optional GUI-build dependency: they are
   excluded by default on the online path and absent from the Ubuntu bundle;
   the GMPutty CLI can still be built. The openEuler bundle includes GTK RPMs,
   offered as an optional local install.
5. Option 1.2 is the online dependency path and previews the package transaction. On APT
   systems, it refuses plans that remove packages and scopes held-package
   candidate updates to this transaction. It records and restores original
   hold markers changed by APT.
6. The release includes checksummed, fixed-commit source archives, so options
   2.1 and 3.1 build locally without fetching source. Option 2.3 applies the
   bundled SMx and compatibility patches.
7. Offline dependency sets are supported only for the exact OS/version/CPU
   combinations listed above. Other distributions or architectures must use
   option 1.2 or their matching local media. Option 4 stages the built daemon in a separate
   systemd unit; option 5 restores the saved native service state. Service
   activation requires root, systemd, exactly one effective SSH port, a valid
   current SSH configuration, and successful independent-login confirmation.
   It refuses to switch from an SSH session; use a local or out-of-band
   console so stopping sshd cannot terminate the installer.
   The script does not change the firewall, host keys, or SSH configuration.

If a source archive is missing, the online source fallback asks for an HTTP
proxy (default `http://10.100.10.254:10808`). The script does not change global
proxy settings.

Online package managers are APT, DNF/YUM, Zypper, and Pacman. Offline dependency
repositories are currently bundled only for Ubuntu 22.04 ARM64 and openEuler
24.03 x86_64. Native compilation requires a supported host
architecture. The bundled source path works offline when build dependencies
are already installed.

## Validation

This revision was built and tested on Ubuntu 22.04.4 ARM64 (`192.168.100.231`)
and openEuler 24.03 LTS x86_64 (`192.168.100.253`). See the two
`DEVICE-VALIDATION-*.md` reports and their retained package/log evidence.

The tested KAP compatibility delta is prototype-specific and still needs
review against the normative GM/T 0129-2023 text. These tests establish
interoperability with the pinned gmputty revision, not standards compliance or
independent cryptographic assurance.
