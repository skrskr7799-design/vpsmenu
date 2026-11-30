# VPSMenu — A1/A2 static architecture and security audit

Baseline: 3.5.1, commit 5841e054bd89bd129cd96aef4d6b370c66d3e861. CI and Lint successful on this baseline. This is an initial source inspection, not a completed penetration test or real-host certification. Findings are prioritized by potential impact; exploitability and environmental behavior still require isolated reproduction. Do not run destructive tests on production VPSs.

## Agreed sequence

A1 architecture, A2 security and command audit, A3 fixes and regression tests, A4 performance, A5 OS support, A6 owner-proposed module extension, A7 VPS Doctor, A8 discuss UI consistency (main menu as reference; no redesign assumed), A9 final verification and release. Keep Bash single-file distribution. Do not merge into main before review.

## Owner scope decisions (2026-11-30)

Threat model: personal administration on trusted servers, with trusted administrators and selected upstream installers. The owner accepts the residual risks below. Preserve the findings for future review if deployment becomes multi-user or public-facing. Accepted risk is not a claim that the issue cannot occur.

- SEC-01: deferred — no new SSH/user home-path anti-tampering implementation.
- SEC-04: deferred — keep the existing self-update mechanism; no signing, atomic install or other updater redesign in this cycle.
- SEC-07 (Storage Analyzer path-race portion): deferred — retain existing canonical-path and symlink guards. The separate Security Audit permission-fix portion remains in scope.
- SEC-08: accepted — keep current trusted upstream installer sources and execution model; no signature/pinning redesign.

All other findings remain in scope, including SSH/firewall access preservation (SEC-03), restore backups, swap failure handling, truthful operation status, and performance/OS compatibility. Do not reintroduce the deferred items as mandatory release blockers without owner agreement. Normal regression tests and existing safety protections remain intact.

## Architecture

31 concatenated Bash modules, shared global state, root execution, source-only test mode, shared helpers, CLI and TUI entrypoints. Keep modular sources and generated single-file delivery. Separate collection, validation, changes and reporting by function; consolidate destructive operation contracts, status reporting and OS capability probes. Introduce explicit results (success, cancelled, failed, partial, unavailable), preflight, preview, backup, apply, verify, rollback as appropriate. Avoid introducing heavyweight runtime dependencies without justification.

## Findings and remediation backlog

| ID | Priority | Evidence | Remediation / acceptance |
|---|---|---|---|
| SEC-01 | P0 | src/41-ssh.sh:475–497, ssh_addkey_apply; src/40-user.sh:74–75, root key copy | Root writes/chown/chmod user-controlled home paths, without symlink/race-safe protection. Potential local privilege boundary issue. Perform target-user file operations with safe path handling; reject suspicious links; test symlink and failure cases in isolated sandbox. |
| SEC-02 | P0 | src/50-maintenance.sh:40–44, swap_remove | swapoff failure does not stop fstab edit/removal; return code reflects last operation. Abort if swap remains active, preserve original configuration, test swapoff/fstab failures and symlinks. |
| SEC-03 | P0 | src/41-ssh.sh:382–405, port change; src/35-system.sh detect_ssh_ports; src/66-netbird.sh:87–108 | SSH lockout risk: unsuccessful discovery defaults to 22; firewall rollback may remove a preexisting rule; NetBird step 2 ignores deletion errors and can report success with insufficient evidence. Separate unknown from confirmed, preserve preexisting rules, verify effective access, test rollback and failure with VM console access. |
| SEC-04 | P1 | src/58-update.sh update_fetch/update_apply/mod_update_rollback | Mutable branch artifact is checked for syntax/name/version only; update can proceed after backup failure. Add authenticated release policy with independently trusted verification, pinned artifact, atomic install, mandatory validated backup, rollback validation. Treat custom forks as explicit trust decisions. |
| SEC-05 | P1 | src/46-remnanode.sh:268–290 | Restore relies on broad path prefix, not exact subtree and member types; pre-restore backup failure is nonfatal, extraction overwrites live configuration. Stage, validate archive paths/types, reject unsafe links, require backup and validate compose before replacing. |
| SEC-06 | P1 | src/45-docker.sh:53–68 | 'Safe' prune removes stopped containers and networks; confirmation defaults to yes; success printed after failures. Explicit selection and preview, distinguish stopped containers from disposable images/cache, default no, propagate exit code. |
| SEC-07 | P1 | src/64-audit.sh:452–475, 625–640; src/68-storage.sh:184–204,451–455 | Root chmod/truncate of path-derived targets; storage checks canonical path but check/use race remains. Audit fixes should reject untrusted links and operate safely; constrain file type, ownership and inode as applicable. |
| SEC-08 | P1 | src/35-system.sh: download; src/45-docker.sh installer; src/48-warp.sh; src/66-netbird.sh installer | Downloaded third-party code executes with root. Use supported signed packages when possible, pinned/verifiable artifacts where available, explicit trust/confirmation and bounded downloads. |
| SEC-09 | P1 | src/54-profiles.sh: profile_apply | After failed step and user elects to continue, final message claims all steps succeeded. Some interactive steps can report cancellation as success. Track actual per-step status and gate dependent security changes; test partial failure. |
| SEC-10 | P1 | src/60-dashboard.sh:163–185; src/64-audit.sh:340–356 | Empty output after command failure can be interpreted as healthy (APT, SSH log, Docker inspect). Distinguish empty successful results from failures and truncation. |
| SEC-11 | P2 | src/38-helpers.sh conf_set/kv_set and backup_create | sed interpolation, non-atomic state/config updates, ignored backup chmod status, whitespace-sensitive retention. Validate key/value types, atomic writes, private temporary files, locking, safe filename handling. |
| SEC-12 | P2 | src/99-main.sh main; src/20-bootstrap.sh | --update exits 0 regardless of result and non-TTY guard excludes it; read-only CLI modes bypass system checks. Define consistent CLI semantics and status codes, no unexpected mutation. |
| SEC-13 | P2 | src/70-log.sh collect/group/context; src/30-ui.sh | Bound context queries and total bytes/time; review control characters from external log text and terminal display, temporary file cleanup on interrupt. |
| SEC-14 | P2 | src/64-audit.sh:357–359 | TCP 2375/2376 listener alone does not prove unauthenticated public Docker API. Verify process, bind address, TLS/auth and firewall separately. |
| SEC-15 | P1 review | src/43-nftables.sh, src/44-fail2ban.sh, src/47-watchdog.sh, src/51-ipv6.sh, src/62-services.sh | Review partial changes and rollback, service interactions, intentional shutdown versus watchdog, sysctl preservation and service protection. No claim of verified exploit or complete behavioral coverage yet. |

## Performance (A4)

Measure startup, main menu, Dashboard cold/warm, audit quick/full, storage and logs on a 1 vCPU/1 GB reference VM. Existing dashboard 120s cache and several timeout bounds are useful; inspect repeated sshd/systemctl/docker invocations, unbounded apt simulation and fail2ban calls, repeated disk scans, per-log normalization processes. Use per-render snapshot and TTL for expensive read-only queries, invalidate on changes; bound total time and bytes; do not hide failures as zeros. No speedup is claimed before benchmarks.

## OS compatibility (A5)

Keep Ubuntu 22.04/24.04; target Debian 12 and 13 with systemd, subject to real integration tests. Consider Ubuntu 26.04 separately after verification. Centralize distro/version/capability detection; verify apt packages, SSH service/socket, sudo availability, journal versus auth.log, Fail2ban backend, UFW/nftables, Docker installation, unattended-upgrades and reboot signals, sysctl, NetBird/WARP, virtualization restrictions. Use unsupported/unknown state per module rather than silently applying Ubuntu assumptions. Debian container tests cover syntax and mocked functions only; systemd/firewall/SSH/swap require disposable VMs. No Debian support declaration until validated.

## Audit completeness gate

This pass inspected module layout and command paths across the project, with focused source checks for findings above; it did not validate every command branch, perform runtime exploitation, run real OS benchmarks, or fully test failure injection. Before closing A1/A2, produce per-module inventory of privileged commands, inputs, side effects, preconditions, failure handling, verification/rollback and tests, including both CLI/TUI and profiles. Add isolated integration tests for high-risk operations and repeat CI. Keep release branch unchanged until review.

## A3 pass 1 — implementation

Initial fixes: SEC-02 swap removal, SEC-05 required restore backup and exact archive prefix, SEC-06 Docker cleanup, SEC-09 profile result reporting, SEC-10 Dashboard status. Archive staging/type validation, full SSH/firewall rollback, remaining diagnostic correctness and runtime VM verification remain open. No changes to owner-deferred items.

## A3 pass 2 — network reliability

Fix pass-1 CI regressions; fail closed on unknown SSH ports, validate UFW input, preserve SSH activation mode and existing rules, require backups before port changes, verify NetBird rule deletion and report failures. Real VM access verification, complex firewall rule semantics and remaining Fail2ban/IPv6/watchdog/service cases remain open.

## A3 pass 3 — service and diagnostics reliability

Validate nftables configuration, propagate reload failures; restore Fail2ban configuration after failed restart; preserve IPv6 config and original sysctl; bound watchdog operations and skip restart on failed compose status; return failure on non-active service; distinguish failed audit sources from healthy results and clarify Docker API finding. Remaining: full archive staging, atomic config persistence, watchdog/manual-operation locking, comprehensive firewall and VM testing, performance and Debian.

## A3 pass 4 — persistence and operation coordination

Atomic locked config/state writes, literal values, private backup creation and whitespace-safe retention; shared Remnanode/watchdog lock for start/stop/restart/update/restore; staged restore with regular-file/directory restriction and Compose checks before and after copying; CLI status propagation and wizard failure reporting. Existing files outside archive are preserved. Restore is not a fully atomic directory transaction: failed copies can leave partial changes and require backup recovery. Live bind mounts, full VM tests and complete module command inventory remain open. Owner-deferred updater trust changes are not made.

## A4 pass 1 — performance

See docs/PERFORMANCE.md. Changes reduce repeated read-only queries and eliminate the deliberate CPU sampling delay on warm Dashboard refresh. CI smoke benchmark added; representative VPS measurements and remaining profiling are open.
