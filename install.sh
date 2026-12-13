#!/usr/bin/env bash
set -Eeuo pipefail
# Run as your normal account with sudo available (or as root).
wallet=${1:-${VERUS_WALLET:-}}
pool=${VERUS_POOL:-stratum+tcp://verus.farm:9999}
threads=${VERUS_THREADS:-$(nproc)}
worker=${VERUS_WORKER:-$(hostname -s)}
[[ $wallet =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ ]] || { echo 'Usage: bash install.sh YOUR_VRSC_ADDRESS' >&2; exit 2; }
[[ $pool =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ && $worker =~ ^[A-Za-z0-9_-]+$ && $threads =~ ^[1-9][0-9]*$ ]] || { echo 'Invalid pool, worker or thread count' >&2; exit 2; }
(( threads <= $(nproc) )) || { echo 'Too many threads' >&2; exit 2; }
[[ $(uname -m) == aarch64 && $(getconf LONG_BIT) == 64 ]] || { echo 'ARM64 Linux required' >&2; exit 2; }
command -v apt-get >/dev/null; command -v systemctl >/dev/null
S=(); (( EUID == 0 )) || S=(sudo)
unit_path=/etc/systemd/system/verus-miner.service
miner_path=/opt/verus-arm/primo-arm-miner
if systemctl cat verus-miner.service >/dev/null 2>&1 || [[ -e $unit_path || -L $unit_path ]]; then
  if [[ ! -f $unit_path || -L $unit_path ]] || ! grep -Fxq '# Managed by verus-arm-installer' "$unit_path"; then
    echo 'Existing unmanaged verus-miner.service: inspect and migrate it manually; refusing to overwrite.' >&2
    exit 1
  fi
fi
# Never stop verus.service: it may be a full Verus node (verusd).
# Do not terminate arbitrary mining processes or disable cron jobs.
if systemctl is-active --quiet ccminer.service || pgrep -x ccminer >/dev/null; then
  echo 'CCminer is still running. Stop its dedicated mining service/watchdog manually before continuing.' >&2
  echo 'Do not stop verus.service if it runs verusd.' >&2
  exit 1
fi
if ! grep -Eq '^Features[[:space:]]*:.*[[:space:]]aes([[:space:]]|$)' /proc/cpuinfo || ! grep -Eq '^Features[[:space:]]*:.*[[:space:]]pmull([[:space:]]|$)' /proc/cpuinfo; then
  echo 'ARM AES/PMULL crypto extensions are required by Primo for Verus mining.' >&2
  exit 1
fi
"${S[@]}" apt-get update
"${S[@]}" apt-get install -y curl ca-certificates procps
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL https://primolab.dev/install.sh -o "$work/primo.sh"
sh -n "$work/primo.sh"
sh "$work/primo.sh"
export PATH="$HOME/.local/bin:$HOME/bin:/usr/local/bin:$PATH"
miner=$(command -v primo-arm-miner || command -v primo || true)
[[ -n $miner && -x $miner ]] || { echo 'Primo binary not found' >&2; exit 1; }
version_output=$("$miner" -V 2>&1)
printf '%s\n' "$version_output"
if [[ $version_output =~ ([0-9]+\.[0-9]+\.[0-9]+) ]]; then
  version=${BASH_REMATCH[1]}
else
  echo 'Cannot determine Primo version; refusing to install.' >&2; exit 1
fi
if ! dpkg --compare-versions "$version" ge 1.1.1; then
  echo 'Primo 1.1.1 or newer is required for VerusHash 2.3.' >&2; exit 1
fi
# Recheck for a legacy watchdog before touching our managed service.
if systemctl is-active --quiet ccminer.service || pgrep -x ccminer >/dev/null; then
  echo 'CCminer restarted; disable its dedicated watchdog and retry.' >&2; exit 1
fi
"${S[@]}" install -d -m 755 /opt/verus-arm
if ! id verusminer >/dev/null 2>&1; then "${S[@]}" useradd --system --no-create-home --shell /usr/sbin/nologin verusminer; fi
backup=""
if [[ -f $miner_path && -f $unit_path ]]; then
  backup=$("${S[@]}" mktemp -d /opt/verus-arm/backup.XXXXXXXX)
  "${S[@]}" cp -p "$miner_path" "$backup/primo-arm-miner"
  "${S[@]}" cp -p "$unit_path" "$backup/verus-miner.service"
  printf 'Previous installation backed up to %s\n' "$backup"
fi
# Stage the executable beside the destination so replacement is atomic.
staged=$("${S[@]}" mktemp /opt/verus-arm/.primo.XXXXXXXX)
"${S[@]}" install -m 755 "$miner" "$staged"
"${S[@]}" mv -fT "$staged" "$miner_path"
cat > "$work/verus-miner.service" <<UNIT
# Managed by verus-arm-installer
[Unit]
Description=Verus Primo ARM Miner
Wants=network-online.target
After=network-online.target
[Service]
User=verusminer
WorkingDirectory=/opt/verus-arm
ExecStart=/opt/verus-arm/primo-arm-miner -a verus -o $pool -u $wallet.$worker -p x -t $threads
Restart=on-failure
RestartSec=10
Nice=5
NoNewPrivileges=true
PrivateTmp=true
[Install]
WantedBy=multi-user.target
UNIT
if ! "${S[@]}" install -m 644 "$work/verus-miner.service" "$unit_path" ||
   ! "${S[@]}" systemctl daemon-reload ||
   ! "${S[@]}" systemctl restart verus-miner.service ||
   ! sleep 10 ||
   ! "${S[@]}" systemctl is-active --quiet verus-miner.service ||
   ! "${S[@]}" systemctl enable verus-miner.service; then
  echo 'Primo service failed to start or enable. See journalctl -u verus-miner.' >&2
  "${S[@]}" journalctl -u verus-miner.service -n 25 --no-pager || true
  if [[ -n $backup ]]; then
    echo "Restoring the previous managed installation from $backup" >&2
    "${S[@]}" systemctl stop verus-miner.service || true
    "${S[@]}" install -m 755 "$backup/primo-arm-miner" "$miner_path"
    "${S[@]}" install -m 644 "$backup/verus-miner.service" "$unit_path"
    "${S[@]}" systemctl daemon-reload
    "${S[@]}" systemctl restart verus-miner.service
  else
    "${S[@]}" systemctl disable --now verus-miner.service || true
  fi
  exit 1
fi
"${S[@]}" systemctl is-active verus-miner.service
"${S[@]}" journalctl -u verus-miner.service -n 25 --no-pager
printf '\nWorker: %s | Threads: %s\nCheck accepted shares: sudo journalctl -u verus-miner -f\n' "$worker" "$threads"
