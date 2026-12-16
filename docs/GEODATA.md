# GeoData Manager (Remnanode)

Menu 7 → 15. Setup also offers Full + Expanded before starting a new node.

- Downloads both assets from the same official XTLS/Xray-rules-dat release and checks SHA-256 sidecars.
- Uses a dedicated docker-compose.override.yml, preserving the primary Compose and its secrets. Only a single service named remnanode is supported. Existing unrelated overrides and alternate Compose files are rejected. Effective bind mounts are checked before activation.
- Generations live under /opt/remnanode/geodata-vpsmenu and are included in normal Remnanode directory backups. The previous override and generation are retained. Removing the managed override restores the primary Compose, which might still contain manually configured geodata mounts.
- Running nodes are recreated with the existing local image (no pull), then Xray process presence is checked. This is not a traffic or routing test. Confirm actual client traffic after changes. Stopped/new nodes are configured without starting; their Xray configuration must be verified after start.
- A shared Remnanode/Watchdog lock protects operations. A recovery marker blocks normal restart if rollback fails or the process is interrupted during activation. Inspect the recovery override path in the marker before manual repair. Do not remove the marker until recovery is verified.
- Optional systemd timer runs Mondays at 04:00 local VPS time with up to 45 minutes jitter; it skips stopped nodes or unmanaged bases. If files change, connections will briefly drop during recreation. No timer is enabled by default. A successful install on a running node is required before enabling it.
- No panel or Xray routing profile changes. Not all category semantics are guaranteed across upstream releases; check real routing and resource consumption on a test VPS before rollout.

### Interrupted activation

If an activation was interrupted, do not remove the recovery marker blindly. Check the marker, saved override, current Compose mapping, actual container mounts, file hashes and Xray process/client traffic. Preserve the saved override as the rollback configuration before clearing the marker under the shared lock. An empty saved override means the primary Compose was in use before activation. The 3.6.1 health check recognizes both `rw-core` and `xray` and requires three observations of the same PID; it shows progress while waiting. A successful process check is not proof of working traffic.
