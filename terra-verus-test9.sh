#!/usr/bin/env bash
# Terra Verus ARM test.9: live CPU profiling; no binary or service changes.
# SPDX-License-Identifier: GPL-3.0-or-later
set -Eeuo pipefail
umask 077
export LC_ALL=C
SVC=verus-miner.service
STATE=/var/lib/terra-verus-profile
DURATION=${1:-60}
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
if [[ $DURATION == -h || $DURATION == --help ]]; then
  echo 'Usage: sudo bash terra-verus-test9.sh [30..180 seconds]'
  echo 'Read-only live profiler; requires working Linux perf. No restart or install.'
  exit 0
fi
[[ $EUID == 0 ]] || fail 'Uruchom jako root.'
[[ $DURATION =~ ^[1-9][0-9]{1,2}$ ]] && (( DURATION>=30 && DURATION<=180 )) || fail 'Czas: 30..180 sekund.'
[[ $(uname -m) == aarch64 ]] || fail 'Wymagany Linux ARM64.'
command -v perf >/dev/null || fail 'Brak perf. Na Debianie Bookworm: apt-get install linux-perf (jesli zgodne z jadrem).'
command -v timeout >/dev/null || fail 'Brak timeout.'
systemctl is-active --quiet "$SVC" || fail 'Miner nie dziala.'
PID=$(systemctl show -p MainPID --value "$SVC")
[[ $PID =~ ^[1-9][0-9]*$ ]] || fail 'Brak MainPID.'
BIN=$(readlink "/proc/$PID/exe") || fail 'Nie mozna odczytac exe.'
case "$BIN" in
 /opt/verus-arm/primo-arm-miner|/usr/local/bin/primo-arm-miner) ;;
 *) fail "Nieoczekiwany proces: $BIN" ;;
esac
[[ -f $BIN && ! -L $BIN ]] || fail 'Nieoczekiwana binarka.'
START_ID=$(systemctl show -p InvocationID --value "$SVC")
same_process(){
 systemctl is-active --quiet "$SVC" &&
 [[ $(systemctl show -p MainPID --value "$SVC") == "$PID" ]] &&
 [[ $(systemctl show -p InvocationID --value "$SVC") == "$START_ID" ]] &&
 [[ $(readlink "/proc/$PID/exe" 2>/dev/null) == "$BIN" ]]
}
[[ ! -L $STATE ]] || fail 'Katalog raportow jest dowiazaniem.'
install -d -o root -g root -m 700 "$STATE"
[[ ! -L $STATE/lock ]] || fail 'Nieprawidlowy lock.'
exec 9>"$STATE/lock"
flock -n 9 || fail 'Inne profilowanie juz trwa.'
RUN=$(mktemp -d "$STATE/run-XXXXXXXX")
trap 'printf "\nRaporty: %s\n" "$RUN"' EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
{
 printf 'Kernel: '; uname -r
 printf 'Perf: '; perf --version
 printf 'Binary: %s\nPID: %s\n' "$BIN" "$PID"
 sha256sum "$BIN"
 printf 'Service CPUs: '; awk '/^Cpus_allowed_list:/{print $2}' "/proc/$PID/status"
 printf 'Node active: '; systemctl is-active verus.service || true
 printf 'OpenPort active: '; systemctl is-active openport-verus.service || true
} > "$RUN/system.txt"
cat "$RUN/system.txt"
if command -v nm >/dev/null; then
 nm -an --defined-only "$BIN" 2>/dev/null | grep -Ei 'clhash|haraka|scanhash_verus|primo_hot_' > "$RUN/symbols.txt" || true
fi
if [[ ! -s $RUN/symbols.txt ]]; then
 echo '[Terra] Brak widocznych symboli CLHash/Haraka; raport moze miec same adresy.'
fi
# Attach only to the already-running miner. Do not execute it, change permissions,
# alter sysctl, set affinity, or pause any systemd unit.
EVENT=cycles:u
record(){
 local event=$1
 timeout --signal=INT --kill-after=10s "$((DURATION+20))s" \
   perf record -q -e "$event" -F 99 -p "$PID" \
   -o "$RUN/perf.data" -- sleep "$DURATION" \
   > "$RUN/record.log" 2>&1
}
echo "[Terra] Profilowanie aktywnego minera: $DURATION s, event=$EVENT."
same_process || fail 'Miner zmienil proces przed pomiarem.'
if ! record "$EVENT"; then
 cp "$RUN/record.log" "$RUN/record-cycles-failed.log"
 same_process || fail 'Miner zmienil proces.'
 EVENT=cpu-clock:u
 echo '[Terra] Liczniki cykli niedostepne; probuje profilowania czasowego cpu-clock.'
 if ! record "$EVENT"; then
  cat "$RUN/record.log" >&2
  fail 'perf record nie dziala. Nie zmieniam jadra ani perf_event_paranoid.'
 fi
fi
same_process || fail 'Miner zmienil proces podczas profilowania.'
printf '%s\n' "$EVENT" > "$RUN/event.txt"
perf report --stdio --no-children --sort dso,symbol --percent-limit 0.2 \
 -i "$RUN/perf.data" > "$RUN/profile.txt" 2> "$RUN/report-errors.log" || {
 cat "$RUN/report-errors.log" >&2
 fail 'Nie udalo sie odczytac perf.data.'
}
echo '[Terra] Dodatkowe liczniki (15 s, jesli dostepne).'
if ! timeout --signal=INT --kill-after=5s 30s perf stat -x ';' \
 -e cycles:u,instructions:u,cache-misses:u,context-switches,cpu-migrations \
 -p "$PID" -- sleep 15 > "$RUN/stat.stdout" 2> "$RUN/stat.txt"; then
 echo '[Terra] Nie wszystkie liczniki sa dostepne; zachowuje profil funkcji.'
fi
same_process || fail 'Miner zmienil proces podczas pomiaru licznikow.'
printf '\n=== PROFIL FUNKCJI (self, %s) ===\n' "$EVENT"
head -n 75 "$RUN/profile.txt"
printf '\n=== LICZNIKI ===\n'
cat "$RUN/stat.txt"
printf '\nMiner: '; systemctl is-active "$SVC"
printf 'Node: '; systemctl is-active verus.service || true
printf 'OpenPort: '; systemctl is-active openport-verus.service || true
echo 'Wynik diagnostyczny, bez zmian konfiguracji. Nie publikuj surowego perf.data.'
