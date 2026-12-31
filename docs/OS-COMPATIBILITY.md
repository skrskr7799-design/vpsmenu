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

## 3.7.1 — wider compatibility pass

Canonical 26.10 release notes: https://documentation.ubuntu.com/release-notes/26.10/ ; system utility providers: https://ubuntu.com/os/docs/latest/reference/system-utilities/sudo-rs/ . Systemd socket Listen properties are checked separately from the effective daemon configuration. Firewall setup protects their union; port mutations stop if an active socket disagrees. This does not prove reachability through an external firewall or cover arbitrary custom daemon units. The root operation changes the global directive only, leaves external drop-ins and Match blocks intact, and asks the operator to verify a fresh login. Historical root drop-ins are no longer silently deleted by manual restore. The sudo policy probe checks one harmless command without executing it, not all possible sudo commands.

OpenSSH's GSSAPI package split creates a documented purge hazard (LP #2169738); routine autoremove is simulated, rejects OpenSSH packages, and Storage uses non-purge on Ubuntu 26.10. No OpenSSH packages are switched or installed on live hosts. No reliance on SysV init scripts or OpenSSL ENGINE was found in the script. Docker's official documentation lists Ubuntu 26.10 (https://docs.docker.com/engine/install/ubuntu/); the existing installer is unchanged. Third-party WARP and NetBird installation remains subject to upstream support.

Distro container CI tests real packaged OpenSSH configuration, sudo authorization, uutils file operations (copy symlink/mode, chmod reference, rename, config writes), availability of ufw/nftables, and generated Fail2ban jail syntax and actual filter regex matching. Existing mock suites cover storage, maintenance, Docker/Remnanode, NetBird, profiles, Doctor, Dashboard, log analysis and GeoData. Existing Fail2ban users must reconfigure the managed jail to receive the extended filter/journal matching. The container is not a booted VPS; actual firewall transitions, systemd activation, reconnect and reboot remain VM acceptance gates (VM-ACCEPTANCE.md).

## 3.7.2 — swap, BBR and maintenance

Existing /swap.img, partition or zram can be tuned explicitly without disabling or recreating it. /swapfile fstab repair rejects conflicts. Allocation retries via dd; activation is checked before success. Btrfs/ZFS and unsupported virtualized filesystems remain separate manual configurations. Native df/dd/mkswap/blkid and btop are exercised in container CI without enabling swap or changing host kernel sysctl. BBR requires both bbr and fq. Live VPS validation remains outstanding.

An existing inactive /swapfile can be activated by explicit confirmation if it is a regular root-owned mode-0600 file with one link and a verified swap signature. It is never reformatted automatically.
