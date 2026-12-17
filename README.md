# Verus ARM Installer

ARM64 Debian/Ubuntu/Armbian with systemd. Installs Primo, configures Verus.farm and enables automatic restart. Requires sudo or root.

## Personalized installer (terrakot)

```bash
curl -fsSL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/install-terrakot.sh -o install-terrakot.sh
bash install-terrakot.sh
```

This variant uses the repository owner's public payout address. Other users should use the generic installer:

```bash
curl -fsSL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/install.sh -o install.sh
bash install.sh YOUR_VRSC_ADDRESS
```

Optional environment variables: VERUS_THREADS, VERUS_POOL, VERUS_WORKER. Default worker is hostname; threads default to nproc.

## Upgrade and safety

Run the same installer again to fetch the current Primo release from the official upstream installer. The wrapper requires Primo 1.1.1 or later (VerusHash 2.3) and ARM AES/PMULL support. The upstream installer verifies its release archive checksum.

The installer never stops or disables `verus.service` (which may be a full `verusd` node), never kills CCminer processes, and refuses to overwrite an unmanaged `verus-miner.service`. If CCminer is still running, stop its dedicated mining service or watchdog manually after checking what it runs. Leave the full node and its tunnel running.

When upgrading an existing managed installation, both the previous binary and systemd unit are backed up in `/opt/verus-arm/backup.*`. If the new service fails the startup/enable checks, the installer attempts to restore the previous managed installation. Startup checks do not prove accepted mining shares. Backups are retained for manual recovery.

Reapply any custom `VERUS_THREADS`, `VERUS_POOL`, and `VERUS_WORKER` values when upgrading; otherwise the documented defaults are used.

## Verification

```bash
/opt/verus-arm/primo-arm-miner -V
sudo systemctl status verus-miner --no-pager
sudo journalctl -u verus-miner -f
```

Stop mining: `sudo systemctl disable --now verus-miner`. Check the pool for accepted shares. For an optional offline benchmark, stop only `verus-miner` first, then run `timeout 120s /opt/verus-arm/primo-arm-miner -a verus --benchmark -t 8` (adjust threads for the device), and restart `verus-miner` afterwards. Do not benchmark concurrently with the live miner. Review downloaded scripts before execution. The wrapper has been syntax checked; physical ARM hardware, rollback behavior under systemd and accepted shares still require testing.

## Full node upgrade (separate from Primo)

For an existing ARM64 root installation in `/root/verus-cli` with `verus.service` and `openport-verus.service`:

```bash
curl -fsSL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/upgrade-node-arm64.sh -o upgrade-node-arm64.sh
bash -n upgrade-node-arm64.sh
sudo bash upgrade-node-arm64.sh
```

Pinned to official Verus v1.3.0-1. Review the script and back up your wallet separately before running. Requires an official unambiguous ARM64 tar archive with a GitHub SHA256 digest; otherwise aborts before stopping the node. Preserves existing chain data, configuration and OpenPort endpoint/credentials. Enables both units at boot and adds restart policies via drop-ins. Does not recreate a missing tunnel or expose RPC. Existing recovery drop-ins require manual review before rerunning. Backups are retained under /root/verus-cli/backup-node.*. No automatic downgrade after new daemon startup because chain compatibility may change. Not tested on physical hardware.

```bash
systemctl is-active verus.service openport-verus.service
systemctl is-enabled verus.service openport-verus.service
/root/verus-cli/verus getinfo
/root/verus-cli/verus getpeerinfo | jq '[.[] | select(.inbound)] | length'
```


## Experimental Terra Verus ARM test.6 (Linux ARM64, systemd)

Local modified build of Primo ARM Miner 1.1.1, upstream GPL-3.0-or-later with attribution retained. Upstream: https://github.com/PrimoLab/primo-arm-miner/tree/a099bea0461395fc5439b68a0e4bf234686e2a83

For an existing Primo 1.1.1 installation managed by `verus-miner.service` at `/opt/verus-arm/primo-arm-miner` or `/usr/local/bin/primo-arm-miner` (detected from systemd ExecStart). Experimental; not yet tested on physical ARM64 hardware. Does not change the full node, tunnel, wallet, pool or systemd unit configuration. Does not automatically install a slower candidate by default. The original developer fee is preserved unless explicitly disabled with `NO_FEE=1`. Build dependencies and a dedicated non-root build account may be installed.

Download, inspect and check the script before running as root:

```bash
curl -fL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/podmien-verus-miner.sh -o podmien-verus-miner.sh
bash -n podmien-verus-miner.sh
sudo bash podmien-verus-miner.sh status
sudo bash podmien-verus-miner.sh bench
# Only after inspecting the benchmark:
sudo bash podmien-verus-miner.sh install
# Restore original binary if needed:
sudo bash podmien-verus-miner.sh rollback
```

The benchmark temporarily stops only the miner, builds Clang 16 / LLD 16 variants with upstream cortex-a53 tuning, comparing generic and rk3588 profiles (both with RandomX disabled), checks the upstream tests, compares VerusHash 2.3 rates using the median of two completed Benchmark Summary Average Hashrate results, with runtime, exit status, algorithm and periodic sample checks and resumes the original miner. Installation repeats the tests, then atomically replaces the executable and checks the new invocation. If it fails, it attempts to restore the previous binary. Reports and backups: `/var/lib/terra-verus-test/` for the /opt installation, or `/var/lib/terra-verus-test-local/` for /usr/local/bin. Installation requires a non-root service account; status and bench can inspect the existing root-run miner without changing its service configuration. Logs and service snapshots may contain wallet addresses or credentials; do not publish them. Temperature checks apply during the comparison benchmark and initial health check, not continuously. Actual pool accepted shares and long-term stability still require measurement. Keep the original backup; after abrupt power loss, use the rollback command if necessary.

### Experimental test.7 — homogeneous Cortex-A76 only

`terra-verus-test7.sh` is a separate benchmark-only experiment; `podmien-verus-miner.sh` remains test.6. It compares LLVM16 generic against 32-byte function alignment and ARM LSE atomics independently, with 90-second runs by default. It requires Cortex-A76 and the `atomics` CPU feature. No miner executable is installed or replaced. Build and hash correctness tests still run. The performance effect is unknown until measured on target hardware.

```bash
curl -fL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test7.sh -o terra-verus-test7.sh
bash -n terra-verus-test7.sh
sudo env NO_FEE=1 THREADS=3 bash terra-verus-test7.sh bench
```

### Test.8 — no-build CPU affinity sweep

The Raspberry Pi 5 test.7 result showed no improvement over the 4.28 MH/s original. `terra-verus-test8.sh` compares the installed miner with automatic affinity and all four three-core subsets, two 60-second runs each. No compiler, downloads of source, miner replacement or persistent affinity changes; only the miner is temporarily stopped. The node stays running. Excluding a core from mining does not reserve it exclusively for the node. Reports are saved in the usual state directory.

```bash
wget -O terra-verus-test8.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test8.sh
bash -n terra-verus-test8.sh && sudo bash terra-verus-test8.sh bench
```

### Test.9 — live hotspot profiling

Test.8 on Raspberry Pi 5 measured 4.28 MH/s at automatic affinity and with CPU 2 excluded; the mean peak temperature was 69.65 C vs 66.40 C respectively (two runs, not a long-term thermal validation). Test.9 attaches Linux perf to the currently running miner without stopping the service, rebuilding, replacing binaries or changing kernel settings. Requires a compatible perf installation. Hardware cycles are preferred; cpu-clock sampling is a fallback. Symbol visibility and PMU support depend on the executable and running kernel. Use the text report for further analysis, not the raw perf.data file.

```bash
wget -O terra-verus-test9.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test9.sh
bash -n terra-verus-test9.sh && sudo bash terra-verus-test9.sh 60
```

### Test.10 — instruction-level CLHash analysis (offline)

The Raspberry Pi 5 test.9 captured 23K samples with zero loss; 90.39% of sampled user-space cycles were attributed to `verusclhash_port2_2_x2f_native_v23_js`. Test.10 annotates the existing `perf.data`, verifies the installed binary SHA-256 against the recording's diagnostic log, and extracts the most sampled instruction locations with context. Sampled instruction addresses can be affected by PMU skid. No compilation, new sampling or service changes. Requires perf and objdump. Provide the text output for analysis, not perf.data.

```bash
wget -O terra-verus-test10.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test10.sh
bash -n terra-verus-test10.sh && sudo bash terra-verus-test10.sh /var/lib/terra-verus-profile/run-XXXXXXXX
```

### Test.11 — targeted fused VerusHash 2.3 source experiment

Test.10 found sampled PCs concentrated near the common loop setup, indexed table loads and dispatch. PMU skid prevents interpreting a sampled PC as the precise cause of a stall. Test.11 compares independent, opt-in changes in the fused v2.3 entry only: adjacent K1/K2 table entries and selector-based same-slot detection (matching uint16_t truncation). Clang 16, generic profile, cortex-a53 tuning, three threads on CPUs 0,1,3. The unmodified x1 path remains the self-check reference. Each candidate passes upstream tests and a 60-second forced fused v2.3 cross-check before the two 90-second timed runs. No production binary replacement. Source anchors verified against v1.1.1; ARM compilation and performance must be validated on the device.

```bash
wget -O terra-verus-test11.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test11.sh
bash -n terra-verus-test11.sh && sudo env NO_FEE=1 THREADS=3 bash terra-verus-test11.sh bench
```

### Test.12 — confirm paired-table performance

Test.11 on Raspberry Pi 5 measured 4.30 MH/s with adjacent K1/K2 tables versus 4.28 MH/s for both references (+0.47%); selector-alias regressed to 4.175 MH/s. Test.12 reuses the saved test.11 binaries, verifies the installed miner matches the original snapshot, repeats the fused v2.3 self-check and compares three rotated 120-second rounds with CPU 0,1,3. Optional static disassembly counts are diagnostic only. No compilation or installation. Requires retained test.11 files in /var/tmp.

```bash
wget -O terra-verus-test12.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test12.sh
bash -n terra-verus-test12.sh && sudo bash terra-verus-test12.sh bench /var/lib/terra-verus-test-local/run-XXXXXXXX
```

### Test.13 — temporary pool trial

Test.12 confirmed pair-tables at 4.30 MH/s in all three rounds; baseline median 4.29, reference 4.28. Test.13 uses the retained pair-tables binary only if its SHA-256 matches test.12. The trial requires a non-root miner service and both node and tunnel active. It temporarily replaces only the miner binary, observes temperatures, service health and user share messages for 900 seconds, then restores the original. It is not a permanent install. After a hard kill or power loss, run `bash terra-verus-test13.sh recover` if recovery remains armed. Reports may contain wallet/pool details; share summary.txt only. Short trial is not a revenue comparison; zero shares can be inconclusive.

```bash
wget -O terra-verus-test13.sh https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/terra-verus-test13.sh
bash -n terra-verus-test13.sh
sudo bash terra-verus-test13.sh status
sudo bash terra-verus-test13.sh trial /var/lib/terra-verus-test-local/run-XXXXXXXX
```

## Desktop AMD64 / Ryzen 5950X / Corsair HX1000i

The desktop controller and optional standalone PSU fan-control installer have moved to **[terra-verus-amd64](https://github.com/terrakot2001/terra-verus-amd64)**. Existing ARM64 installers, benchmark scripts, full node and OpenPort scripts remain in this repository. Do not use the historical AMD64 scripts here to upgrade an installed controller; use the new repository's `bash install.sh --check` and `bash install.sh`. This repository retains compatibility notices at the old AMD64 paths so that a stale command cannot overwrite the desktop controller. The HX1000i fan helper is separate; do not reinstall a working service merely to update AMD64 mining.
