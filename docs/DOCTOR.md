# VPS Doctor — A7 design

Initial implementation: stable finding IDs, per-run facts, explicit severity/status, evidence and recommendations. Read-only. Quick and extended resource scans share collectors; expanded scans add PSI and bounded kernel journal sampling. CPU counters exclude guest fields already included in user/nice, report steal and I/O wait separately. Thresholds are initial heuristic values, not proof of root cause. Missing data must not be healthy. Local df excludes pseudo/temporary mounts and requires root mount observation; no claim of complete filesystem coverage.

Query budget: 10 seconds quick / 35 seconds full for external commands using doctor_query, per-command cap 5 seconds plus kill grace; not a hard total wall clock guarantee. CPU samples one second. No network or mutation. CLI reports severity precedence bad > warn > unknown > ok.

Next passes: network, service/Docker/Remnanode checks, correlation rules with evidence and competing causes, confirmed actions using existing modules, private sanitized history/export, UI and real VPS acceptance. No background daemon or additional runtime dependencies.

Tests use synthetic counters and mocked scans. Real host accuracy and timings remain to be measured.
