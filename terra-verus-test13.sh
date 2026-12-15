#!/usr/bin/env bash
# Terra Verus ARM test.13 – temporary pool trial of verified test.11 pair-tables binary, Primo ARM Miner 1.1.1.
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PrimoLab (primolab.dev) – upstream GPL-3.0-or-later.
# Nie modyfikuje uslug verus.service ani openport-verus.service.
set -Eeuo pipefail
umask 077
export LC_ALL=C
SVC=verus-miner.service
BIN=''
STATE=/var/lib/terra-verus-test
MODE=${1:-status}
TRIAL_SECONDS=${TRIAL_SECONDS:-900}
TEMP_LIMIT=${TEMP_LIMIT:-80}
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
log(){ printf '\n[Terra] %s\n' "$*"; }
if [[ $MODE == --help || $MODE == -h ]]; then
 cat <<'HELP'
 sudo bash terra-verus-test13.sh trial /var/lib/terra-verus-test-local/run-TEST12
 sudo bash terra-verus-test13.sh status
 sudo bash terra-verus-test13.sh recover
 Optional: TRIAL_SECONDS=900 (120..3600), TEMP_LIMIT=80.
 Temporarily replaces ONLY miner binary; restores original after trial.
 Requires non-root miner service. No persistent configuration changes.
HELP
 exit 0
fi
[[ $EUID == 0 ]] || fail 'Uruchom przez sudo lub jako root.'
[[ $MODE =~ ^(trial|status|recover)$ ]] || fail 'test.13: trial, status lub recover.'
[[ $(uname -m) == aarch64 ]] || fail 'Wymagany Linux ARM64 (aarch64).'
command -v systemctl >/dev/null || fail 'Brak systemd.'
[[ $(systemctl show -p LoadState --value "$SVC") == loaded ]] || fail "Brak $SVC"
# Discover the executable from the dedicated miner service, never from PATH.
# Only allow the two known managed install locations; reject wrapper or multi-command units.
EXEC_SPEC=$(systemctl show -p ExecStart --value "$SVC")
[[ $EXEC_SPEC =~ ^\{[[:space:]]path=([^[:space:];]+)[[:space:]]\; ]] || fail 'Nie rozpoznano ExecStart uslugi minera.'
BIN=${BASH_REMATCH[1]}
[[ $EXEC_SPEC != *'} {'* ]] || fail 'Wiele polecen ExecStart – odmowa podmiany.'
case "$BIN" in
  /opt/verus-arm/primo-arm-miner) ;;
  /usr/local/bin/primo-arm-miner) STATE=/var/lib/terra-verus-test-local ;;
  *) fail "Nieobslugiwana sciezka ExecStart: $BIN" ;;
esac
[[ -f $BIN && ! -L $BIN && -x $BIN && $(readlink -f -- "$BIN") == "$BIN" ]] || fail "Brak zwyklej wykonywalnej binarki: $BIN"
# Replacement as root must not trust a path writable by a non-root account.
for p in "$BIN" "$(dirname "$BIN")" "$(dirname "$(dirname "$BIN")")" /; do
  [[ $(stat -c %u -- "$p") == 0 ]] || fail "Sciezka nie nalezy do root: $p"
  perms=$(stat -c %a -- "$p")
  (( (8#$perms & 0022) == 0 )) || fail "Sciezka zapisywalna przez grupe/innych: $p"
done
SERVICE_USER=$(systemctl show -p User --value "$SVC")
SERVICE_USER=${SERVICE_USER:-root}
show_status(){
  printf 'Binarka: %s\nUzytkownik uslugi: %s\n' "$BIN" "$SERVICE_USER"
  if [[ $SERVICE_USER == root ]]; then
    "$BIN" -V || true
  else
    runuser -u "$SERVICE_USER" -- "$BIN" -V || true
  fi
  local p
  p=$(systemctl show -p MainPID --value "$SVC")
  if [[ $p =~ ^[1-9][0-9]*$ ]]; then
    printf 'PID: %s | exe: %s\n' "$p" "$(readlink "/proc/$p/exe" || true)"
  fi
  systemctl is-active "$SVC" || true
  systemctl is-enabled "$SVC" || true
  sha256sum "$BIN"
  for unit in verus.service openport-verus.service; do
    printf '%s: ' "$unit"; systemctl is-active "$unit" || true
  done
  printf 'Logi i kopie: %s\n' "$STATE"
}
[[ $MODE != status ]] || { show_status; exit 0; }
[[ ! -L $STATE ]] || fail "Katalog stanu jest dowiazaniem."
install -d -o root -g root -m 700 "$STATE"
[[ ! -L $STATE/lock ]] || fail 'Nieprawidlowy plik blokady.'
exec 9>"$STATE/lock"; flock -n 9 || fail 'Inna operacja Terra jest uruchomiona.'
verify_process(){
  local p
  systemctl is-active --quiet "$SVC" || return 1
  p=$(systemctl show -p MainPID --value "$SVC")
  [[ $p =~ ^[1-9][0-9]*$ ]] && [[ $(readlink -f "/proc/$p/exe" 2>/dev/null) == "$BIN" ]]
}

# Recovery state is root-only and is kept even after an interrupted trial.
ACTIVE="$STATE/trial13-active"
replace_binary(){
 local src=$1 tmp
 tmp=$(mktemp "$(dirname "$BIN")/.terra13-XXXXXXXX") || return 1
 if ! cat -- "$src" > "$tmp" || ! chown --reference="$ACTIVE/original" "$tmp" || ! chmod --reference="$ACTIVE/original" "$tmp" || ! mv -fT -- "$tmp" "$BIN"; then
  rm -f -- "$tmp"; return 1
 fi
}
restore_original(){
 [[ -d $ACTIVE && ! -L $ACTIVE && -f $ACTIVE/original && -f $ACTIVE/original.sha256 ]] || return 1
 (cd "$ACTIVE" && sha256sum -c original.sha256) || return 1
 [[ $(cat "$ACTIVE/bin-path") == "$BIN" ]] || return 1
 systemctl stop "$SVC" || return 1
 replace_binary "$ACTIVE/original" || return 1
 systemctl reset-failed "$SVC" 2>/dev/null || true
 systemctl start "$SVC" && verify_process || return 1
 cmp -s "$BIN" "$ACTIVE/original" || return 1
 rm -f -- "$ACTIVE/armed"
 log 'Oryginalny miner przywrocony.'
}
if [[ $MODE == recover ]]; then
 [[ -f $ACTIVE/armed ]] || fail 'Brak aktywnej proby do odzyskania.'
 restore_original || fail "Odzyskiwanie nieudane; kopia: $ACTIVE/original."
 exit 0
fi
[[ ! -e $ACTIVE/armed ]] || fail 'Poprzednia proba niezakonczona. Uruchom recover.'
[[ $# == 2 ]] || fail 'Podaj katalog raportu test.12.'
[[ $TRIAL_SECONDS =~ ^[1-9][0-9]{2,3}$ && $TEMP_LIMIT =~ ^[1-9][0-9]$ ]] || fail 'Nieprawidlowe parametry.'
(( TRIAL_SECONDS>=120 && TRIAL_SECONDS<=3600 && TEMP_LIMIT>=50 && TEMP_LIMIT<=85 )) || fail 'Parametry poza zakresem.'
[[ $SERVICE_USER != root && $(id -u "$SERVICE_USER") != 0 ]] || fail 'Usluga minera pracuje jako root; nie uruchamiam eksperymentalnej binarki z uprawnieniami root. Pokaz status.'
# Refuse service-level privilege overrides rather than changing the unit.
if systemctl cat "$SVC" | grep -Eq '^[[:space:]]*ExecStart[[:space:]]*=[[:space:]]*[-:@|]*[+!]'; then
 fail 'ExecStart ma specjalny prefiks uprawnien.'
fi
[[ $(systemctl show -p AmbientCapabilities --value "$SVC") == "" ]] || fail 'Usluga ma dodatkowe ambient capabilities.'
verify_process || fail 'Miner musi aktualnie dzialac.'
[[ ! -u $BIN && ! -g $BIN ]] || fail 'Binarka ma specjalne bity uprawnien.'
OLDPID=$(systemctl show -p MainPID --value "$SVC")
[[ $(awk '/^Uid:/{print $3}' "/proc/$OLDPID/status") == "$(id -u "$SERVICE_USER")" ]] || fail 'Nieoczekiwany efektywny UID starego minera.'
[[ $(awk '/^CapEff:/{print $2}' "/proc/$OLDPID/status") =~ ^0+$ ]] || fail 'Stary miner ma dodatkowe uprawnienia.'
for unit in verus.service openport-verus.service; do
 systemctl is-active --quiet "$unit" || fail "$unit nie dziala."
done
T12=$(realpath -e -- "$2") || fail 'Brak raportu test.12.'
[[ $(dirname -- "$T12") == "$STATE" && $(basename -- "$T12") =~ ^run-[A-Za-z0-9]+$ && $(stat -c %u "$T12") == 0 ]] || fail 'Nieprawidlowy raport.'
[[ -f $T12/summary.txt && -f $T12/settings.txt && -f $T12/binaries.sha256 ]] || fail 'Niekompletny raport test.12.'
grep -Fq 'Metric: median of three benchmark summaries (rotating order)' "$T12/summary.txt" || fail 'Brak potwierdzenia test.12.'
T11=$(sed -n 's/^Previous report: //p' "$T12/settings.txt")
[[ $T11 == "$STATE"/run-* && $(realpath -e -- "$T11") == "$T11" && $(stat -c %u "$T11") == 0 ]] || fail 'Brak raportu test.11.'
grep -qx 'NO_FEE=1' "$T11/settings.txt" || fail 'Zachowany test.11 nie potwierdza NO_FEE=1.'
SRC=$(sed -n 's/^Source=//p' "$T11/settings.txt")
[[ $SRC =~ ^/var/tmp/terra-verus-[A-Za-z0-9]+/source$ ]] || fail 'Nieprawidlowe zrodlo.'
CAND="$(dirname -- "$SRC")/candidates/pair-tables"
EXPECTED=$(awk '$2 ~ /\/pair-tables$/ && length($1)==64 {print $1}' "$T12/binaries.sha256")
BASEHASH=$(awk '$2 ~ /\/baseline$/ && length($1)==64 {print $1}' "$T12/binaries.sha256")
[[ $EXPECTED =~ ^[0-9a-f]{64}$ && $BASEHASH =~ ^[0-9a-f]{64}$ ]] || fail 'Brak zapisanych sum kontrolnych.'
[[ $(sha256sum "$BIN" | awk '{print $1}') == "$BASEHASH" ]] || fail 'Miner zmienil sie od test.12.'
RUN=$(mktemp -d "$STATE/trial13-XXXXXXXX")
[[ ! -L $ACTIVE ]] || fail 'Nieprawidlowy katalog odzyskiwania.'
install -d -o root -g root -m 700 "$ACTIVE"
cp -p -- "$BIN" "$ACTIVE/original"
(cd "$ACTIVE" && sha256sum original > original.sha256)
printf '%s\n' "$BIN" > "$ACTIVE/bin-path"
# Read the candidate as its unprivileged build owner. The root-owned snapshot
# must match the candidate actually tested in test.12 before it is executable.
runuser -u terra-verus-build -- cat -- "$CAND" > "$RUN/candidate"
[[ $(sha256sum "$RUN/candidate" | awk '{print $1}') == "$EXPECTED" ]] || fail 'Kandydat nie odpowiada test.12.'
chmod 644 "$RUN/candidate"
printf '%s\n' "$T12" > "$RUN/test12-report.txt"
printf '%s\n' "$EXPECTED" > "$RUN/candidate.sha256"
ARMED=0
cleanup(){
 local rc=$?
 trap - EXIT INT TERM HUP
 if (( ARMED )); then
  if ! restore_original; then
   printf 'UWAGA: odzyskiwanie nieudane; uruchom recover. Kopia: %s/original\n' "$ACTIVE" >&2
   rc=1
  fi
 fi
 printf '\nRaporty: %s\n' "$RUN"
 exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
# Arm recovery before stopping or replacing anything. Keep the backup after success.
touch "$ACTIVE/armed"
ARMED=1
log 'Zatrzymuje TYLKO verus-miner i czasowo uruchamiam zweryfikowany pair-tables.'
systemctl stop "$SVC"
replace_binary "$RUN/candidate" || fail 'Podmiana nieudana.'
systemctl reset-failed "$SVC" 2>/dev/null || true
systemctl start "$SVC"
verify_process || fail 'Kandydat nie wystartowal.'
INV=$(systemctl show -p InvocationID --value "$SVC")
PID=$(systemctl show -p MainPID --value "$SVC")
[[ $INV =~ ^[0-9a-f]{32}$ ]] || fail 'Brak InvocationID.'
[[ $(awk '/^Uid:/{print $2}' "/proc/$PID/status") == "$(id -u "$SERVICE_USER")" ]] || fail 'Nieoczekiwany UID procesu.'
RESTARTS=$(systemctl show -p NRestarts --value "$SVC")
for ((i=0;i<TRIAL_SECONDS;i+=5)); do
 sleep 5
 verify_process || fail 'Miner przestal dzialac.'
 [[ $(systemctl show -p MainPID --value "$SVC") == "$PID" && $(systemctl show -p NRestarts --value "$SVC") == "$RESTARTS" ]] || fail 'Restart procesu.'
 for unit in verus.service openport-verus.service; do
  systemctl is-active --quiet "$unit" || fail "$unit przestal dzialac."
 done
 python3 - "$TEMP_LIMIT" <<'PY'
import pathlib,sys
v=[]
for p in pathlib.Path('/sys/class/thermal').glob('thermal_zone*/temp'):
 try:
  x=float(p.read_text()); x=x/1000 if abs(x)>1000 else x
  if 0<x<150:v.append(x)
 except (OSError,ValueError):pass
sys.exit(0 if v and max(v)<int(sys.argv[1]) else 1)
PY
 if (( (i+5)%60==0 )); then printf '[Terra] Proba pool: %ss / %ss\n' "$((i+5))" "$TRIAL_SECONDS"; fi
done
# Stop candidate to flush its final statistics, then restore before analyzing.
systemctl stop "$SVC"
restore_original || fail 'Odzyskanie nieudane.'
ARMED=0
journalctl -u "$SVC" "_SYSTEMD_INVOCATION_ID=$INV" --no-pager -o cat > "$RUN/pool.log"
python3 - "$RUN" <<'PY'
import pathlib,re,sys
r=pathlib.Path(sys.argv[1])
s=re.sub(r'\x1b\[[0-9;]*m','',(r/'pool.log').read_text(errors='replace'))
accepted=re.findall(r'\bAccepted share \d+/\d+ \(diff ([0-9.]+)\)',s)
rejected=re.findall(r'\bRejected share \d+/\d+',s)
dev=re.findall(r'\b(?:Accepted|Rejected) dev-fee share\b',s)
report=(f'Accepted user share messages: {len(accepted)}\n'
        f'Rejected user share messages: {len(rejected)}\n'
        f'Accepted difficulty sum (logged): {sum(map(float,accepted)):.3f}\n'
        f'Dev-fee share messages: {len(dev)}\n'
        'Counts cover this invocation only. Zero accepted shares is inconclusive, not proof of failure.\n'
        'No permanent installation. Compare long-term pool statistics before drawing revenue conclusions.\n')
(r/'summary.txt').write_text(report)
print(report)
PY
log 'Proba zakonczona. Oryginal pracuje; node i tunel nie byly zatrzymywane.'
