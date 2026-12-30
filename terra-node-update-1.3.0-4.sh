#!/bin/bash
set -Eeuo pipefail
umask 077
V=1.3.0-4
D=/root/verus-cli
A=Verus-CLI-Linux-v$V-arm64.tgz
SHA=f86970b2fd5ffd035d79041e1165d368b7869c2d1c35eec1c3808943bafb2bc9
trap 'echo "[Terra] Blad w linii $LINENO";' ERR
[[ $EUID == 0 && $(uname -m) == aarch64 ]]
for c in curl tar sha256sum jq timeout flock file; do command -v "$c"; done
exec 9>/run/lock/terra-verus-update.lock
flock -n 9
systemctl show -p ExecStart --value verus.service | grep -F "$D/verusd"
old=$("$D/verusd" --version)
echo "$old"
if [[ $old == *"$V"* ]]; then systemctl status verus.service --no-pager; exit 0; fi
[[ $old == *1.3.0-3* ]]
W=$(mktemp -d /root/verus-update.XXXXXX)
B=/root/verus-backups/$(date +%Y%m%d-%H%M%S)
mkdir -p "$W/outer" "$W/inner" "$B"
stopped=0
changed=0
cleanup() {
 rc=$?
 if ((rc && stopped && !changed)); then systemctl start verus.service || true; fi
 if ((rc)); then echo "[Terra] Blad. Kopia: $B; pliki robocze: $W"; else rm -rf "$W"; fi
}
trap cleanup EXIT
echo "[Terra] Pobieranie"
curl -fL --retry 3 "https://github.com/VerusCoin/VerusCoin/releases/download/v$V/$A" -o "$W/$A"
printf '%s  %s\n' "$SHA" "$W/$A" | sha256sum -c -
tar -xzf "$W/$A" -C "$W/outer"
mapfile -t inner < <(find "$W/outer" -type f -name '*.tar.gz')
if (( ${#inner[@]} == 1 )); then tar -xzf "${inner[0]}" -C "$W/inner"; else cp -a "$W/outer/." "$W/inner/"; fi
for n in verus verusd; do
 mapfile -t bins < <(find "$W/inner" -type f -name "$n")
 [[ ${#bins[@]} == 1 ]]
 file "${bins[0]}" | grep -Ei 'aarch64|ARM64'
 install -m 755 "${bins[0]}" "$W/$n"
done
"$W/verusd" --version | grep -F "$V"
systemctl is-active --quiet verus.service
timeout 30 "$D/verus" getinfo > "$B/getinfo-before.json"
cp -a "$D/verus" "$D/verusd" "$B/"
systemctl cat verus.service > "$B/service.txt"
DATA=/root/.komodo/VRSC
if [[ ! -f "$DATA/VRSC.conf" ]]; then DATA=/root/.verus/VRSC; fi
[[ -f "$DATA/VRSC.conf" && -f "$DATA/wallet.dat" ]] || { echo "Nie znaleziono portfela lub konfiguracji"; exit 1; }
stopped=1
systemctl stop verus.service
! pgrep -x verusd
cp -a "$DATA/wallet.dat" "$DATA/VRSC.conf" "$B/"
sync
for n in verus verusd; do install -m 755 "$W/$n" "$D/$n.new"; done
changed=1
for n in verus verusd; do mv -f "$D/$n.new" "$D/$n"; done
systemctl start verus.service
for ((i=0;i<180;i++)); do
 if timeout 8 "$D/verus" getinfo > "$W/info.json" 2>/dev/null && jq -e '.blocks >= 0 and .version > 0' "$W/info.json" >/dev/null; then
  cp "$W/info.json" "$B/getinfo-after.json"
  "$D/verusd" --version
  jq '{version,blocks,longestchain,connections,errors}' "$W/info.json"
  systemctl is-active verus.service openport-verus.service verus-miner.service || true
  echo "[Terra] Gotowe. Kopia: $B"
  exit 0
 fi
 systemctl is-active --quiet verus.service || break
 sleep 5
done
journalctl -u verus.service -n 30 --no-pager
exit 1
