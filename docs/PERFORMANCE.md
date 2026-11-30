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

## A4.2 — batch parsing and storage snapshots

On A4.1 CI (one iteration per host): Ubuntu 22.04 source 14 ms, main 62 ms, dashboard cold 2209 ms/warm 44 ms, audit quick 1828 ms/full 2796 ms; Ubuntu 24.04 26/146/3225/104/2173/4080 ms respectively. Not a controlled before/after comparison.

Log Analyzer now batches journal and Docker parsing, normalizes all messages in one sed stream, converts timestamps with GNU date -f, falls back on malformed timestamps, and keeps pagination counts instead of rescanning. Storage overview reuses rotated-log, Docker-log, kernel and snap results within each render; no change to cleanup path guards. The benchmark now includes 2,000 synthetic records. SSH journal parsing, total scan deadlines, cold startup update-check latency and representative VM profiling remain open.

## A4.3 — bounded collection and SSH batching

A4.2 CI grouped 2,000 records in 53 ms (Ubuntu 22.04) and 39 ms (Ubuntu 24.04). Single samples, no old-version comparison. Functional suites passed; ShellCheck unused-variable findings fixed in this pass. SSH parsing now runs in one awk process, collection uses a shared 60-second budget with individual 12-second limits and 1-second kill grace; grouping/rendering are outside that budget. Partial scans remain explicitly marked. Cold dashboard measurement now resets the CPU sampler each iteration. OS metadata is read once in check_os. Network update checking remains synchronous and unchanged per owner scope; its potential six-second delay remains. No representative VPS before/after timing yet.
