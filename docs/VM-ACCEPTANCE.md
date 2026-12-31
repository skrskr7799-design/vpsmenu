# VPSMenu 3.5.1 — disposable VPS acceptance

Status: NOT RUN. Use disposable VPS/VM snapshots and provider console; never run destructive scenarios on a production node. Test Ubuntu 22.04, 24.04, 26.04, 26.10 and Debian 12, 13. Record OS release, kernel, architecture, package versions, commit SHA, result and logs for every case.

| ID | Scenario | Required evidence |
|---|---|---|
| VM01 | Fresh/minimal image, root without sudo | Menu startup; dependency errors; install sudo only when creating admin; verify separate sudo login |
| VM02 | SSH service mode | Add alternate port, reconnect via both ports, close old port only after confirmation; invalid config rollback |
| VM03 | SSH socket mode where available | Capture socket and service state; reconnect after change, verify actual listeners; rollback on mismatch |
| VM04 | UFW and nftables | Preserve SSH and existing rules; cancel nft startup without changing ordering; verify after reboot |
| VM05 | Docker with published ports | Check actual TCP/UDP exposure from another host; verify rules after nftables/Docker restart |
| VM06 | Fail2ban on journal-only image | Configuration passes; test jail sees SSH events, no lockout of test administrator |
| VM07 | Remnanode and watchdog | Compose config, manual stop remains stopped, successful start clears marker, failed query does not restart |
| VM08 | Maintenance | Swap create/remove on supported FS, failure rollback; APT timers; NTP; reboot marker present/absent |
| VM09 | Profiles/wizard | Exercise minimal and node-full with selected steps; failed admin creation prevents dependent SSH changes |
| VM10 | Diagnostics | Dashboard/Audit/Storage/Logs on real host; unknown states do not claim success; benchmark 5 repetitions |
| VM11 | Backup/restore | Test staged archive validation and backup failure; validate configuration and rollback manually |
| VM12 | External installers | Verify supported distro/architecture against upstream; test Docker, WARP, NetBird separately |
| VM13 | Reboot | Check systemd ordering, SSH, firewall, containers and watchdog after actual reboot |

Use test accounts, disposable containers and separate SSH sessions. Capture console before any firewall/SSH operation. If a case fails, restore snapshot and record the failure before proceeding. These acceptance criteria are not a claim that tests have passed.

Container CI and command stubs are useful regression gates but cannot validate kernel firewall behavior, real systemd activation or remote SSH accessibility. Full new OS support is conditional on this matrix.

## Doctor acceptance (A7)

Not run. For each target OS verify quick/full/targeted modes, timeout and missing tools, Ctrl+C return to menu, SSH service/socket listeners and a separate real login, Docker unavailable/healthy/manual-stop, known disk pressure and memory pressure using disposable fixtures, repeated scans and history/export with permissions. Confirm no network probes in quick, no config changes from any scan, no raw secrets in reports. Compare before/after known changes, including unknown states; benchmark five repetitions on a real VPS. Exercise recovery routing and confirmations separately. Verify Xray using a real client connection outside Doctor; running container alone is insufficient.

## UI acceptance (A8)

Not run on real SSH clients. Inspect main and each submenu at 24/32/48/64/78 columns, color and NO_COLOR; test long usernames/paths/IPv6, tables, audit/doctor warnings, resize, one/two-digit shortcuts, Esc/q, confirmations, pause and Ctrl+C. Verify CLI and export formats remain usable and external tools retain their original output. Automated PTY rendering fixtures complement but do not replace this checklist.

A9 additional: inject copy/validation failure during restore; verify `.restore-pending` marker beside manual stop flag, no VPSMenu start/restart/update or watchdog start, existing running container unaffected by explicit stop commands (file changes can still affect it); recover with verified backup and confirm marker removed. Confirm all configured SSH ports and UFW query failures block unsafe NetBird operations. Test alternate/complex rules and actual external reachability separately.

3.7.1 / Ubuntu 26.10: include sudo-rs and uutils defaults, OpenSSH 10.5 and split packages without switching/purging them, root Match precedence, manually overridden systemd ListenStream, SSH journal events from all daemon identifiers and Fail2ban actions, external firewall reachability, and verified rollback. Container tests are not a substitute for this matrix.

3.7.2: exercise /swapfile, provider /swap.img, zram/partition detection, failed fast allocation, persistent fstab and global sysctl after reboot, no-space and swapoff failure, BBR + fq, btop install and terminal launch. Do not perform swapoff on a production host under memory pressure.
