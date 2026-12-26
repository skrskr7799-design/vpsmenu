# VPS Doctor — A7 design

Initial implementation: stable finding IDs, per-run facts, explicit severity/status, evidence and recommendations. Read-only. Quick and extended resource scans share collectors; expanded scans add PSI and bounded kernel journal sampling. CPU counters exclude guest fields already included in user/nice, report steal and I/O wait separately. Thresholds are initial heuristic values, not proof of root cause. Missing data must not be healthy. Local df excludes pseudo/temporary mounts and requires root mount observation; no claim of complete filesystem coverage.

Query budget: 10 seconds quick / 35 seconds full for external commands using doctor_query, per-command cap 5 seconds plus kill grace; not a hard total wall clock guarantee. CPU samples one second. No network or mutation. CLI reports severity precedence bad > warn > unknown > ok.

Next passes: network, service/Docker/Remnanode checks, correlation rules with evidence and competing causes, confirmed actions using existing modules, private sanitized history/export, UI and real VPS acceptance. No background daemon or additional runtime dependencies.

Tests use synthetic counters and mocked scans. Real host accuracy and timings remain to be measured.

## A7.3–A7.4

Quick collects system resources, local route/TCP counters and service/container snapshots, no external probes. Full and targeted network scans use example.com resolver and direct HTTPS requests, IPv4/IPv6 separately. Single endpoint failure is not general Internet failure. IPv6 absence is informational. TCP deltas are not packet loss rates. Full/services adds SSH effective configuration (no runtime directory creation), Docker inspect (only OOM/restart count, max 40 containers), Compose config -q, Watchdog timer freshness when Remnanode is configured, firewall status and NTP. Running container is not Xray functional health; no config contents, secrets or container names emitted. Remnanode uses standard container name; nonstandard names are unknown. Shared query budget now 15s quick, 60s full, 30s targeted, not strict wall-clock guarantee. A7.1–2 functional CI passed; unused fact lint addressed by fact consumers. Next correlation and action routing. External probes and real service accuracy remain VM acceptance work.

## A7.5 — correlation

Findings remain unchanged; separate cause arrays with stable IDs, priority (urgent/high/normal), support level (observed/supported/possible), evidence, next step and limitation. Support level is qualitative, not a statistical confidence percentage. Rules cover low RAM + OOM/PSI, historical OOM, capacity, kernel I/O errors, I/O pressure, CPU steal/saturation, route, DNS, TLS/time, TCP and Docker/Remnanode dependency/manual stop. Missing values are not zero. Independent causes may coexist; alternate rules within a family avoid duplicate claims. Priorities represent investigation order, not proven causal relationships. No automated fixes. Tests cover positive and negative cases, reset/idempotency and counts. Previous A7.3–4 CI and lint passed; real host validation remains open.

## A7.6–A7.7

Interactive scans run in a child session with fixed action dispatch to existing modules (no automatic repair, no eval). Operator confirmation opens a module; its own safeguards remain responsible for operations. Repeat scan compares same-mode snapshots, distinguishing unknown/missing from OK. History schema 1 stores allowlisted numeric facts and validated finding/cause IDs/states, never raw evidence. Private history directory 0700, snapshots 0600, lock and atomic rename, latest 30 snapshots globally. Explicit exports are retained separately until operator removes them; CLI remains unsaved. JSON uses validated token-only fields, no runtime jq or Python dependency (Python validates fixtures in CI). Export is intentionally structured rather than a copy of full terminal output. Local history not a time-series monitor. A7.5 functional CI passed, ShellCheck test array declaration addressed. Actual recovery and terminal interactions need live acceptance.

## A7.8 — final integration pass

Prior A7.6–7 CI and lint passed. Interactive result summary, detailed paged view and comparison are separate; repeat prefers previous valid saved snapshot of this session; fallback chooses older same-mode valid snapshot. Snapshot writes fail on I/O error and validate before publish, file-size limit 64 KiB. SSH configured ports compared with local TCP listeners, no process identity or external accessibility claim. Curl default config disabled for reproducible probes. Mount names with spaces handled; control characters replaced. Query-budget exhaustion explicitly flagged. CI benchmark includes quick and resources, no external HTTPS. This is a development milestone, not live-host acceptance. Known limitations: no active VPN client/Xray end-to-end probe, no actual hoster CPU diagnosis, short counter samples, no comprehensive firewall policy evaluation, no automatic repairs. A8 discussion next, A9 real VPS acceptance.


### Точность неполных измерений (кандидат MZT CONTROL)

- Пункт «Не подтверждено» означает, что источник недоступен, неполон или не распознан; это не успешная проверка и не доказательство неисправности.
- RAM/Swap валидируются независимо; данные одного источника не заменяют отсутствующие поля другого. При нулевом объёме swap процент его использования не сохраняется.
- При частичном `df` известная опасная заполненность остаётся видимой, но неполная выборка не считается успешной. Метрика полного максимума сохраняется только при полной проверенной выборке.
- Формат сохранённых снимков и коды выхода остаются прежними. Новые пункты могут появляться в сравнении снимков, если измерения были недоступны.
