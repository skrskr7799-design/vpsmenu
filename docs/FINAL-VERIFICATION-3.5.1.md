# VPSMenu 3.5.1 — A9 final verification

Status: AUTOMATED GATES PASSED on code candidate 55c278a; owner approved integration into main for practical testing on 2026-11-30. Real VM acceptance remains NOT RUN. No tag or GitHub Release authorized.

## Baseline

- Main: f1230ed68375fe68189e8a304f3513756430d726 (3.5.0).
- Reviewed baseline: fa2b2cef1fcd0537bb01a387043d36da2f3ed7c8; 70 commits ahead, 0 behind, 66 changed files (compare API).
- Lint at baseline: success, run 46423016627.
- Functional CI at baseline: failure, run 46423016669, all five environments. Unit/NetBird/Storage/Log suites passed in inspected Ubuntu 22.04 job, but PTY regression failed.
- A9.1 fix: derive width from stdout TTY when stdin redirected; guard empty breadcrumb keys; retain strict PTY width checks. Reconcile release name and remove misleading UI-only changelog claim.
- New CI pending; do not mark passed until exact candidate SHA is verified.

## Release gates

1. Build artifact matches sorted src files; syntax and ShellCheck.
2. Functional CI green on Ubuntu 22.04/24.04 runners and Debian 12/13, Ubuntu 26.04 containers.
3. Recheck diagnostic fact producers, correlation, fixed action routes and history privacy; baseline source review shows keys consistent and route names match.
4. Review outstanding audit findings and owner-accepted exceptions in AUDIT-3.5.1.md. Do not reintroduce deferred scope without agreement.
5. Review README/CHANGELOG, CLI contracts, backup/restore, watchdog, failure handling, and benchmark evidence.
6. Real VM/SSH acceptance in VM-ACCEPTANCE.md remains NOT RUN. New OS support remains candidate, no claim of remote SSH/firewall or end-to-end Xray verification.
7. Obtain owner approval before main merge; no tags or GitHub Release required.

This document records evidence, not a guarantee of absence of defects. New feature work is frozen for A9.

## A9.2 source findings

- SEC-02: swap removal failure regression exists; creation still had unchecked swapon query, backup/write and swappiness. Added explicit partial failure reporting and isolated persistence fixtures. An active swap remains active on persistence failure; no automatic destructive rollback. Real swap tests still required.
- Doctor memory parser previously accepted nonnumeric MemAvailable as zero. Reject malformed/duplicate fields and unexpected units; regression added.
- SEC-03 remains under review: NetBird public-rule status is binary and can confuse query failure with absence; direct rule matching is not comprehensive firewall analysis. Must distinguish unknown and review all callers before merge.
- SEC-05 staged restore requires backup and validates configuration, but live copy can partially fail and is not atomic; real VM acceptance and explicit residual-risk review remain open.
- Owner-deferred SEC-01/04/07(Storage path race)/08 unchanged. New CI pending.

## A9.3

At 3e0f441: lint passed, Ubuntu 22.04/24.04 and Debian 12/13 CI passed; Ubuntu 26.04 failed before tests (APT archive/security HTTP connections timed out). Ubuntu 22.04 benchmark single sample: source 30 ms, main status 179 ms, dashboard cold 6117 ms/warm 134 ms, audit quick 2668 ms/full 4934 ms, grouping 2000 logs 53 ms, Doctor quick 1100 ms/resources 1085 ms. No comparative speedup claimed. PTY 10 cases passed.

NetBird status now tri-state, unknown blocks uninstall and restriction operation; audit checks every configured SSH port, avoids claiming real access from UFW rules. Complex rules and host/provider firewall still require external testing. Remnanode restore writes independent persistent marker before live copy; partial failure blocks VPSMenu start/restart/update and watchdog, existing containers not deliberately stopped. Successful restore clears marker only after Compose validation; pre-restore backups now selectable. Restore is still an overlay, not an atomic transaction or exact rollback, and Docker itself is not prevented from starting containers. Real VM test remains mandatory. New CI pending.

## A9.4

At d445cac: Lint 46427143244 passed. CI 46427143142 passed Ubuntu 22.04/24.04 and Debian 12/13; Ubuntu 26.04 again failed before tests on APT connectivity. CI now retries downloads with per-connection timeout and treats incomplete package index update as failure; no skipped tests or allowed-failure change. New candidate CI remains pending.

Doctor now reports incomplete restore even when compose is absent, with fixed route to Remnanode and no automatic repair. Watchdog status displays the protective marker. Doctor history checks ownership, directory write permissions, regular private files, single hardlink count, allowed metric names and bounded numbers. Immediate state/history symlinks rejected; this is not a general race-safe filesystem sandbox. Existing private snapshots retain schema 1, older regular owner-owned lock upgraded to mode 600. Added isolated regression fixtures. No automatic remediation of invalid history; scans still work.

Remaining gate: exact new SHA CI (all five environments), final owner approval, and real VM acceptance separately. Residual risks from owner scope and overlay restore remain documented. No release tag or GitHub Release created.

## A9.5 — automated verification and owner approval (2026-11-30)

- Exact code candidate: `55c278af52ff7bdab422f06d2f1c8dbc8487442d` (74 commits ahead of main, 0 behind, 67 changed files).
- [Functional CI 46428556888](https://github.com/skrskr7799-design/vpsmenu/actions/runs/46428556888): all five jobs completed successfully (Ubuntu 22.04/24.04 runners, Debian 12/13 and Ubuntu 26.04 containers).
- [Lint 46428556755](https://github.com/skrskr7799-design/vpsmenu/actions/runs/46428556755): completed successfully (generated artifact, syntax, ShellCheck and changelog/version checks).
- Owner explicitly approved merging 3.5.1 into main and updating CHANGELOG; no release tag or GitHub Release. Backup branch `backup/3.5.0-before-cosmetic` matches pre-integration main `f1230ed68375fe68189e8a304f3513756430d726`.
- This documentation-only follow-up consolidates the changelog and records verification; it does not change executable code. Its own CI must be checked before integration.
- Real VM/SSH acceptance, full OS certification, residual restore risks and owner-accepted audit exceptions remain as documented. Do not treat this as production certification. No destructive tests on production nodes.
