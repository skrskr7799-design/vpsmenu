# A4 — Performance baseline and first pass

## Reproduce
Run `bash tests/benchmark.sh ./vpsmenu.sh 5` on the same host before and after a change. Output is CSV (scenario, iteration, elapsed_ms). Use a disposable host with the same services and dataset for comparisons. Report median and maximum; CI runners are not representative of a 1 vCPU/1 GB VPS. No timing thresholds or measured speedups are asserted yet. Source-only timing excludes interactive startup, first-run prompts and network update checks.

## A4.1
- Main status: one SSH config snapshot rather than three invocations; reuse IPv6 detection.
- Dashboard: one meminfo read and one who query; retain CPU counters across refreshes (first sample still takes 250 ms); reset network-rate calculation on interface/counter changes.
- Audit: reuse UFW status within port checks; no persistent firewall cache.
- Bound Dashboard Docker/systemd/Fail2ban queries and log context commands.
- Builtin Bash timestamp and avoid a subshell in UI padding.
- Benchmark included as CI smoke measurement, not as a flaky time gate.

## Next
Compare against b91af464f58e2a829b57451073aa2468762e9089 using the same benchmark driver on a disposable VPS. Profile Log Analyzer grouping and storage scans, bound total work, then evaluate cold startup and remote update check separately. Preserve manual refresh and correctness. No changes to self-update trust policy.
