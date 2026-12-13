# Offline build dependency repositories

## Bundled targets

| Repository | Target | Contents | Acquisition result |
| --- | --- | ---: | --- |
| `ubuntu-22.04-arm64/` | Ubuntu 22.04 ARM64 | 157 `.deb` files; about 124 MB downloaded | APT simulated local-only install: 0 upgraded, 0 newly installed, 0 removed on reference host because the prerequisites were already installed. |
| `openeuler-24.03-x86_64/` | openEuler 24.03 x86_64 | 426 RPMs; about 254 MB | DNF local repository simulation resolved successfully; packages already installed on reference host. RPM signatures were verified by the reference host's trusted openEuler key. |

Both sets were acquired without installing packages. The Ubuntu download used
APT download-only mode; the openEuler set used `dnf download --resolve
--alldeps`. The openEuler dependency closure includes the optional GTK 3
development package; it is not requested unless the user selects GUI support.
GTK 3 development headers are not bundled for Ubuntu; GMPutty command-line
tools remain buildable there.

The installer verifies `SHA256SUMS`, creates a temporary local-only package
source, disables external DNF repositories for the local transaction, keeps
RPM GPG signature checks enabled, displays the plan, rejects package removals,
and asks before installation. APT and DNF policy/transaction evidence is kept
in the parent `dist/` directory. SHA-256 files detect corruption; this bundle
is not signed and does not replace verification of the release source or
origin.

Only the exact OS release and architecture combinations above are accepted by
the offline path. For other distributions, releases, or architectures, use
the online dependency menu or matching vendor installation media.
