# A8 — UI unification, not redesign

Owner-approved: main menu is reference; preserve palette, navigation keys/order, business logic and upstream tool output. Use shared header, menu_item, ui_section, ui_kv, ui_line, ui_meter and hint. UI width 24–78 logical characters; for long labels use stacked fields, wrap values rather than silently lose data, narrow bars move to own lines. Short ANSI-colored values retain formatting; wrapped text may drop embedded SGR to avoid broken escape sequences. Full Unicode cell widths (emoji/combining/CJK) not guaranteed. Raw external output and machine-readable reports are excluded.

A8.1–2 initial implementation: shared primitives, main status panel/overview, IPv6 and network rows. Remaining: legacy administration screens, custom tables in users/services/log/storage, wizard/profile, Doctor/audit/dashboard refinements, terminal acceptance. Tests check width and key registration. No main merge, no new runtime dependencies. Previous Doctor CI and lint both passed.

## A8.3a

Migrated SSH parameter view, UFW logging, nftables, Fail2ban, Docker, Remnanode status, Watchdog, WARP and maintenance to shared presentation. No command dispatch, confirmation or install/update logic changes intended. Existing raw command outputs preserved. A8.1–2 Lint and layout fixtures passed; CI failed in isolated IPv6 tests because new UI helpers were not loaded. Test now sources real UI library with temporary log. Added systemd presentation fixtures. Remaining wizard/profile/updater and custom tables in next pass; live terminal acceptance outstanding.

## A8.3b / A8.4a

Finished wizard/profile/updater presentation without changing actions, keys or confirmation text. User lists switch to wrapped fields when the fixed row cannot fit; selection indices unchanged. Log group rows use width-aware preview and stacked layout for narrow terminals; full event template/examples remain in context view, raw exports unchanged. Content numbering is separate from navigation key registration. Previous functional CI passed; ShellCheck test output variable initialized explicitly. Remaining Dashboard, Audit, Storage, Service Manager, Doctor polish and live terminal acceptance.

## A8.4b

Dashboard container rows and navigation hints, Service Manager list/filter, interactive Audit findings and score, Storage directory overview/explorer and Doctor summary/evidence/actions/history use shared layout. Audit CLI and saved-report call sites remain on legacy report mode; structured exports untouched. Added Doctor synthetic width tests. Some older Storage cleanup tables and remaining raw presentation paths still require A8.5 review. Previous lint passed; CI was in progress at start of pass. No system command or action dispatch changes intended.

## A8.5–A8.6

Completed remaining storage cleanup/list rows, network ping presentation and main menu/pause/navigation hints. Fixed ShellCheck SC1087 for color variables followed by brackets and updated profile result regression for new layout. Added real pseudo-terminal rendering tests at 24/32/48/64/78 columns with colors and NO_COLOR; validates dimensions and registered menu keys, not actual interactive keystrokes. No changes to confirmation logic or system operations. Earlier functional and lint failures addressed in source, pending new CI. Automated coverage is not visual acceptance on physical/mobile SSH clients. External outputs remain unmodified; arbitrary Unicode cell widths not guaranteed. A9 final verification next.

## A9.1 regression

The first PTY CI run failed: stdout was a terminal but stdin was redirected, and tput reported its fallback size. A top-level header also indexed the breadcrumb array with an empty caller. Capture stdout through a dedicated fd and use stty size, retaining tput fallback for non-TTY output; skip empty stack entries and guard the caller. Keep the redirected-stdin PTY fixture; fail on shell errors. New CI pending.


## MZT CONTROL — visual polish (candidate)

- Shared semantic palette matches VPNShop CLI (xterm 183, 246, 114, 179, 203, 109); basic ANSI fallback and no-color output. Terminal background is unchanged.
- Frame-free header with complete hostname/OS, grouped main menu (all 23 keys and their order unchanged), slim resource meters, full Dashboard mount/interface names, Doctor counts with separate semantic markers. Zero problems/warnings are neutral, not alarms. Narrow main menu links to existing overview for status.
- Update and GeoData announce actual stages, without estimated percentages or changed commands, confirmations, health gate, rollback or timings. Raw external output, audit's plain report layout, machine-readable exports and functional routes are unchanged.
- PTY fixtures exercise width and color modes plus real navigation keys with host probes/handlers stubbed. Physical SSH on a real VPS remains a separate acceptance step.

### Next review candidates (not implemented here)

1. Add a separately reviewed signed/checksummed release updater: current self-update fetches a mutable branch, verifies identity, version and shell syntax, but does not authenticate a pinned release artifact.
2. Audit dashboard unknown/unavailable states and explicit resource pressure. Some counters default to zero on missing samples; distinguish unknown from healthy before revising diagnostics.
3. Consider a summary of actual disk/container cleanup candidates and impact, preserving existing confirmation and protection rules. Do not automatically delete anything.
