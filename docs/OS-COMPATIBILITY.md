# A5 — OS compatibility

| Target | Status at A5.1 |
|---|---|
| Ubuntu 22.04 / 24.04 | Existing CI coverage; preserve |
| Debian 12 / 13 | Candidate; container CI added |
| Ubuntu 26.04 | Candidate; container CI added |

Container tests verify parsing, stubs, build, GNU tools and package availability for test dependencies. They do not verify real systemd boot, SSH reconnect, firewall transitions or installers. Do not declare full support until disposable VM tests pass.

## Module matrix
- Core: os-release ID/version/codename, APT/dpkg, root without sudo, UTF-8. Verify minimal cloud images.
- Users/SSH: sudo package/group availability, SSH service and socket, Include order, add/close port and reconnect.
- UFW/nftables/NetBird: rule ordering, IPv4/v6, public and overlay SSH; validate real firewall and reboot.
- Fail2ban: journald backend and SSH jail on images with no auth.log; package post-install and initial configuration need VM coverage.
- Docker/Remnanode: official installer unchanged; verify Compose plugin, JSON logging, restore and watchdog on each OS.
- WARP/NetBird: external installer unchanged; upstream OS support is separate from VPSMenu.
- Maintenance: APT security origin detection, timers, NTP/chrony, BBR, swap, reboot-required semantics (absence does not prove no reboot needed on Debian).
- Network: distro APT endpoint is only a connectivity probe, not the actual configured sources.
- Storage/Logs/Dashboard/Audit: real journal and disk fixtures; needrestart/reboot status and APT origin classification need validation.
- Profiles/wizard: exercise fresh host and partial failures.

Next: minimal image preflight, sudo package handling, apt/reboot semantics, systemd/SSH integration test plan, real VM acceptance. No change to updater or third-party trust model.
