# A8 — UI unification, not redesign

Owner-approved: main menu is reference; preserve palette, navigation keys/order, business logic and upstream tool output. Use shared header, menu_item, ui_section, ui_kv, ui_line, ui_meter and hint. UI width 24–78 logical characters; for long labels use stacked fields, wrap values rather than silently lose data, narrow bars move to own lines. Short ANSI-colored values retain formatting; wrapped text may drop embedded SGR to avoid broken escape sequences. Full Unicode cell widths (emoji/combining/CJK) not guaranteed. Raw external output and machine-readable reports are excluded.

A8.1–2 initial implementation: shared primitives, main status panel/overview, IPv6 and network rows. Remaining: legacy administration screens, custom tables in users/services/log/storage, wizard/profile, Doctor/audit/dashboard refinements, terminal acceptance. Tests check width and key registration. No main merge, no new runtime dependencies. Previous Doctor CI and lint both passed.

## A8.3a

Migrated SSH parameter view, UFW logging, nftables, Fail2ban, Docker, Remnanode status, Watchdog, WARP and maintenance to shared presentation. No command dispatch, confirmation or install/update logic changes intended. Existing raw command outputs preserved. A8.1–2 Lint and layout fixtures passed; CI failed in isolated IPv6 tests because new UI helpers were not loaded. Test now sources real UI library with temporary log. Added systemd presentation fixtures. Remaining wizard/profile/updater and custom tables in next pass; live terminal acceptance outstanding.
