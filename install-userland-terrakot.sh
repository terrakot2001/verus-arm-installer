#!/usr/bin/env bash
set -Eeuo pipefail
wallet=RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox
pool=stratum+tcp://verus.farm:9999
threads=${VERUS_THREADS:-$(nproc)}
[[ $(uname -m) == aarch64 && $(getconf LONG_BIT) == 64 ]] || { echo 'ARM64 required'; exit 1; }
[[ $threads =~ ^[1-9][0-9]*$ ]] && (( threads <= $(nproc) )) || exit 2
if ! grep -m1 '^Features' /proc/cpuinfo | grep -qw aes || ! grep -m1 '^Features' /proc/cpuinfo | grep -qw pmull; then echo 'AES/PMULL not exposed; Primo may not work.' >&2; exit 1; fi
if ! command -v tmux >/dev/null || ! command -v curl >/dev/null || ! command -v python3 >/dev/null; then
  sudo apt-get update
  sudo apt-get install -y tmux curl ca-certificates python3 libcurl4 libjansson4
fi
dir="$HOME/verus-primo"
mkdir -p "$dir"
old="$HOME/ccminer/config.json"
worker=$(python3 - "$old" "$wallet" <<'PY'
import json,sys,re
try:
    d=json.load(open(sys.argv[1]))
    u=d.get("user","")
    if u.startswith(sys.argv[2]+"."):
        w=u.split(".",1)[1]
        if re.fullmatch(r"[A-Za-z0-9_-]+",w): print(w)
except (OSError,ValueError,AttributeError): pass
PY
)
if [[ -z $worker ]]; then
  read -r _ _ server_ip _ <<< "${SSH_CONNECTION:-}"
  worker="phone-${server_ip//./-}"
  [[ $worker != phone- ]] || worker="$(hostname -s)"
fi
worker=${VERUS_WORKER:-$worker}
[[ $worker =~ ^[A-Za-z0-9_-]+$ ]] || exit 2
tmp=$(mktemp); trap 'rm -f "$tmp"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL https://primolab.dev/install.sh -o "$tmp"
sh "$tmp"
export PATH="$HOME/.local/bin:$HOME/bin:/usr/local/bin:$PATH"
miner=$(command -v primo-arm-miner || command -v primo || true)
[[ -n $miner && -x $miner ]] || { echo 'Primo binary not found'; exit 1; }
"$miner" --help > "$dir/help.txt" 2>&1 || true
grep -qi verus "$dir/help.txt" || { echo 'Unable to verify Verus CLI'; exit 1; }
[[ ! -f $old ]] || cp -n "$old" "$dir/ccminer-config.backup.json"
cat > "$dir/start.sh" <<EOF
#!/usr/bin/env bash
cd "$dir"
while [[ -f "$dir/enabled" ]]; do
  "$miner" -a verus -o "$pool" -u "$wallet.$worker" -p x -t "$threads" >> "$dir/miner.log" 2>&1
  sleep 30
done
EOF
chmod 700 "$dir/start.sh"
cat > "$dir/ensure-running.sh" <<'AUTOSTART'
#!/usr/bin/env bash
dir="$HOME/verus-primo"
[[ -f "$dir/enabled" && -x "$dir/start.sh" ]] || exit 0
command -v tmux >/dev/null || exit 0
pgrep -u "$(id -u)" -x ccminer >/dev/null && exit 0
tmux has-session -t verus-primo 2>/dev/null && exit 0
tmux new-session -d -s verus-primo 'bash "$HOME/verus-primo/start.sh"' 2>/dev/null || true
AUTOSTART
chmod 700 "$dir/ensure-running.sh"
# UserLAnd starts a login shell when opening an SSH terminal.
# Respect existing Bash login file precedence.
login="$HOME/.profile"
if [[ -f "$HOME/.bash_profile" ]]; then login="$HOME/.bash_profile"
elif [[ -f "$HOME/.bash_login" ]]; then login="$HOME/.bash_login"; fi
for rc in "$login" "$HOME/.bashrc"; do
  touch "$rc"
  if ! grep -Fq '# verus-primo-autostart' "$rc"; then
    cat >> "$rc" <<'HOOK'

# verus-primo-autostart
[ ! -x "$HOME/verus-primo/ensure-running.sh" ] || bash "$HOME/verus-primo/ensure-running.sh" >/dev/null 2>&1
HOOK
  fi
done
touch "$dir/enabled"
tmux kill-session -t verus-primo 2>/dev/null || true
pkill -TERM -u "$(id -u)" -x ccminer || true
sleep 3
if pgrep -u "$(id -u)" -x ccminer >/dev/null; then echo 'ccminer still active; stop its watchdog and retry'; exit 1; fi
bash "$dir/ensure-running.sh"
sleep 5
if ! tmux has-session -t verus-primo 2>/dev/null; then tail -n 40 "$dir/miner.log"; exit 1; fi
tail -n 25 "$dir/miner.log"
printf '\nWorker: %s | Threads: %s\nLogs: tail -f ~/verus-primo/miner.log\n' "$worker" "$threads"
