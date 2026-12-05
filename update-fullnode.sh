#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
die(){ echo "ERROR: $*" >&2; exit 1; }
[[ $EUID == 0 && $(uname -m) == aarch64 ]] || die 'Run as root on ARM64'
cd /root/verus-cli
[[ -x verus && -x verusd && ! -L verus && ! -L verusd ]] || die 'Expected regular executables in /root/verus-cli'
exec 9>/run/lock/verus-fullnode-update.lock
flock -n 9 || die 'Another update is running'
mapfile -t pids < <(pgrep -x verusd || true)
[[ $# -eq 0 ]] || die 'No arguments supported'
[[ ${#pids[@]} -eq 1 ]] || die 'Expected exactly one running daemon'
pid=${pids[0]}
[[ $(readlink -f "/proc/$pid/exe") == /root/verus-cli/verusd ]] || die 'Unexpected daemon path'
mapfile -d '' -t args < "/proc/$pid/cmdline"
[[ ${#args[@]} -eq 2 && ${args[1]} == -daemon ]] || die 'Unexpected daemon arguments; manual update required'
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
url=https://github.com/VerusCoin/VerusCoin/releases/download/v1.3.0/Verus-CLI-Linux-v1.3.0-arm64.tgz
curl -fL --retry 3 "$url" -o "$work/release.tgz"
echo "28061fd4bc1f8222b422328988f44e1f69d8a929dd2e131f66767c3f8c7b6521  $work/release.tgz" | sha256sum -c -
mkdir "$work/outer" "$work/inner"
tar --no-same-owner -xzf "$work/release.tgz" -C "$work/outer"
mapfile -t nested < <(find "$work/outer" -type f -name '*.tar.gz')
if (( ${#nested[@]} == 1 )); then
  tar --no-same-owner -xzf "${nested[0]}" -C "$work/inner"
elif (( ${#nested[@]} != 0 )); then die 'Ambiguous inner archives'; fi
mapfile -t clients < <(find "$work/outer" "$work/inner" -type f -name verus)
mapfile -t daemons < <(find "$work/outer" "$work/inner" -type f -name verusd)
[[ ${#clients[@]} == 1 && ${#daemons[@]} == 1 ]] || die 'Unexpected release layout'
chmod +x "${clients[0]}" "${daemons[0]}"
"${clients[0]}" --version
"${daemons[0]}" --version
backup="/root/verus-backup-$(date +%Y%m%d-%H%M%S)-$$"
mkdir -m 700 "$backup"
cp -a verus verusd "$backup/"
# Verus restricts backupwallet to alphanumeric names in exportdir.
# Instead take an offline copy after a clean RPC shutdown.
data=/root/.komodo/VRSC
[[ -s "$data/wallet.dat" ]] || die 'Default wallet not found; inspect custom wallet/data paths before updating'
echo "Backup directory: $backup"
timeout 60 ./verus stop || die 'RPC stop failed; inspect daemon manually'
for ((i=0;i<180;i++)); do
  kill -0 "$pid" 2>/dev/null || break
  sleep 1
done
if pgrep -x verusd >/dev/null; then die 'Daemon still running or restarted; no replacement performed'; fi
[[ -s "$data/wallet.dat" ]] || die 'Wallet missing after shutdown'
install -m 600 "$data/wallet.dat" "$backup/wallet.dat"
cmp -s "$data/wallet.dat" "$backup/wallet.dat" || die 'Wallet copy verification failed'
if [[ -f "$data/VRSC.conf" ]]; then install -m 600 "$data/VRSC.conf" "$backup/VRSC.conf"; fi
echo "Verified offline wallet backup: $backup/wallet.dat"
# Preserve configuration and existing blockchain directory.
install -m 755 "${clients[0]}" .verus.new
install -m 755 "${daemons[0]}" .verusd.new
mv -f .verus.new verus
mv -f .verusd.new verusd
./verusd -daemon || die "Startup failed; backups in $backup. Do not downgrade across the fork without review."
for ((i=0;i<120;i++)); do
  if timeout 5 ./verus getblockchaininfo > "$work/info" 2>/dev/null; then
    cat "$work/info"
    echo "RPC ready. Backup: $backup"
    echo 'Check chain height and peers; RPC readiness alone does not establish synchronization.'
    exit 0
  fi
  sleep 2
done
die "RPC not ready. Check daemon logs. Backup: $backup"
