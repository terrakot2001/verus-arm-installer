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
