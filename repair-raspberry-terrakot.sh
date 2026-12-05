#!/usr/bin/env bash
set -Eeuo pipefail
wallet=RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox
mode=${1:---check}
[[ $mode == --check || $mode == --repair ]] || { echo "Usage: $0 --check|--repair"; exit 2; }
[[ $(uname -m) == aarch64 && $(getconf LONG_BIT) == 64 && $(cat /proc/1/comm) == systemd ]] || { echo 'Requires ARM64 Linux with systemd; not UserLAnd'; exit 2; }
S=(); (( EUID == 0 )) || S=(sudo)
"${S[@]}" -v 2>/dev/null || { (( EUID == 0 )) || exit 1; }
echo "Host: $(hostname) | Cores: $(nproc)"
homes=()
while IFS=: read -r user _ uid gid _ home shell; do
  [[ $home == /root || $home == /home/* ]] || continue
  if "${S[@]}" test -d "$home/verus-primo"; then
    homes+=("$user:$home")
    echo "Phone installation: $user $home/verus-primo"
  fi
done < /etc/passwd
systemctl list-unit-files --no-pager | grep -Ei 'ccminer|verus|primo' || true
ps -eo user,pid,args | grep -E '[c]cminer|[p]rimo-arm-miner|[v]erus-primo/start.sh' || true
echo 'Legacy cron entries (report only):'
for user in $(getent passwd | awk -F: '$6=="/root" || $6 ~ /^\/home\// {print $1}'); do
  "${S[@]}" crontab -u "$user" -l 2>/dev/null | grep -Ei 'ccminer|verus-primo|primo-arm-miner' || true
done
"${S[@]}" grep -REn 'ccminer|verus-primo|primo-arm-miner' /etc/crontab /etc/cron.d /etc/rc.local 2>/dev/null || true
[[ $mode == --repair ]] || { echo 'Check only: no files changed. Run with --repair to migrate.'; exit 0; }
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fsSL https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/install.sh -o "$work/install.sh"
bash -n "$work/install.sh"
backup="/var/backups/verus-repair-$(date +%Y%m%d-%H%M%S)-$$"
"${S[@]}" install -d -m 700 "$backup"
for entry in "${homes[@]}"; do
  user=${entry%%:*}; home=${entry#*:}
  "${S[@]}" install -d -m 700 "$backup/$user"
  for f in .profile .bashrc .bash_profile .bash_login; do
    if "${S[@]}" test -f "$home/$f"; then
      "${S[@]}" cp -a "$home/$f" "$backup/$user/"
      # Only remove the exact hook created by our phone installer.
      "${S[@]}" sed -i '/^# verus-primo-autostart$/d; /^\[ ! -x "\$HOME\/verus-primo\/ensure-running\.sh" \] || bash "\$HOME\/verus-primo\/ensure-running\.sh" >\/dev\/null 2>\&1$/d' "$home/$f"
    fi
  done
  "${S[@]}" cp -a "$home/verus-primo" "$backup/$user/"
  "${S[@]}" rm -f "$home/verus-primo/enabled"
  if command -v tmux >/dev/null; then
    "${S[@]}" runuser -u "$user" -- env HOME="$home" tmux kill-session -t verus-primo 2>/dev/null || true
  fi
done
if "${S[@]}" test -f /etc/systemd/system/verus-miner.service; then
  "${S[@]}" cp -a /etc/systemd/system/verus-miner.service "$backup/"
fi
# Stop known legacy processes, but do not kill a running systemd-managed Primo.
for entry in "${homes[@]}"; do
  user=${entry%%:*}; home=${entry#*:}
  "${S[@]}" pkill -TERM -u "$user" -x primo-arm-miner || true
  "${S[@]}" pkill -TERM -u "$user" -x primo || true
done
sleep 3
echo "Backup: $backup"
VERUS_WORKER="${VERUS_WORKER:-$(hostname -s)}" bash "$work/install.sh" "$wallet"
systemctl is-enabled verus-miner.service
systemctl is-active verus-miner.service
echo 'Review logs for accepted shares: sudo journalctl -u verus-miner -f'
echo 'Old custom cron/watchdog entries were NOT removed; disable them manually if reported.'
