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

## A5.2 — minimal images and operational preflight

A5.1 CI passed all five jobs (Ubuntu 22.04/24.04 runners, Debian 12/13 and Ubuntu 26.04 containers). Lint found three OS helper warnings, addressed here. Added mandatory command discovery before interactive operations; optional sudo/adduser installation only on administrator setup, sudoers postcondition, Fail2ban journal dependency and port validation, APT/timer and NTP failure reporting, Debian reboot-marker uncertainty, wizard dependency gate after failed administrator creation. User home-path threat-model deferral remains unchanged. No real SSH reconnect or firewall/systemd VM verification yet; sudo and command preflight are mocked in CI. Debian reboot detection is deliberately unknown without a marker rather than a guarantee.

## A5.3 — platform sequence regression and acceptance

A5.2 CI and ShellCheck passed. A5.3 adds mock command-order tests for SSH service/socket, nftables cancellation before enable/ordering, Compose presence and manual Remnanode stop/start flag lifecycle. Watchdog restart counter handles empty/invalid stored values. See [VM-ACCEPTANCE.md](VM-ACCEPTANCE.md) for actual host acceptance; no VM cases have been run. Initial nftables package installation may invoke distro post-install hooks; this is outside the cancellation test. New OS support remains candidate until live integration checks are completed. Development can proceed to the owner module without claiming release acceptance.

## Ubuntu 26.10 — OpenSSH format regression

Ubuntu 26.10 ships OpenSSH 10.5. OpenSSH 10.4/10.5 changed configuration dump directive casing (https://www.openssh.org/releasenotes.html). VPSMenu previously matched lowercase directive names only. Match names case-insensitively, preserve values, validate ports before numeric deduplication, and use the shared parser in the SSH screen. Affected consumers include UFW, Fail2ban, profiles, NetBird, Audit, Doctor and Overview. Authentication-only actions distinguish an idle active socket from a failed service; port changes still use the existing restart/verification path.

Ubuntu 26.10 is a compatibility candidate, not an accepted platform. CI adds its container image, real packaged OpenSSH config parsing (without starting SSH), and retains the base image's default coreutils implementation. Required live VM verification: root/keys/password reconnect, socket/service modes, explicit socket ListenStream overrides vs sshd_config, UFW and NetBird rule safety, port migration and rollback, cloud-init/Match precedence, sudo-rs, Fail2ban journal filters, nftables, Docker/Compose, Remnanode, storage and maintenance; external installers must be verified independently. No real VM acceptance is asserted by this change.

Log Analyzer: OpenSSH 9.8 and 10.0 split daemon roles into sshd-session and sshd-auth; journal queries, duplicate suppression and PID normalization include all three identifiers. Upstream Fail2ban filter compatibility with real journal events still requires host verification. Password drop-in backup/write failure handling preserves the backup on unsuccessful restoration.
