# Shell script maintenance rules

When modifying an existing shell script or adding a new one, follow these rules:

- Scripts that configure or depend on host networking (addresses, routes, DNS, bridges, VLANs, forwarding/NAT/firewall rules, proxy bridges, or persistent network settings) must include an interactive status check and a self-heal path.
- The check must compare current state with the script's saved/declared intended state. Self-healing must be idempotent, ask before changing network state, verify the result, and preserve or restore prior configuration when repair fails where practical.
- Do not implement healing as blind restarts alone when the script can compare configuration and actual state. Report items that cannot be safely repaired and leave them unchanged.
- All script workflows must be interactive and accept no operational command-line flags. Put preview, check, repair, and configuration choices in menus.
- Consider Linux distribution differences. Detect available managers and tools at runtime, state supported backends clearly, and never assume a single distro-specific service manager when portable detection is practical.
- Verify shell syntax and use safe simulation/mocked commands for network changes. Do not apply real network changes as a test.
- Update the corresponding README entry whenever behavior, supported platforms, or usage changes.
