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

Logs: `sudo journalctl -u verus-miner -f`. Stop: `sudo systemctl disable --now verus-miner`. Existing custom cron/watchdog jobs may need manual disabling. Review downloaded scripts before execution. Physical ARM hardware and accepted shares have not been tested by the author of the installer.
