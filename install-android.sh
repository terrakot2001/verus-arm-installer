#!/data/data/com.termux/files/usr/bin/bash
# Verus Android installer v0.2 — based on terrakot2001/verus-arm-installer.
# Designed for standard F-Droid Termux, ARM64 Android, without root.
set -Eeuo pipefail

fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
[[ ${PREFIX:-} == /data/data/com.termux/files/usr && ${HOME:-} == /data/data/com.termux/files/home ]] ||
  fail 'Uruchom w aplikacji Termux, nie w adb shell ani na komputerze.'
(( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
if (( $# > 1 )); then fail 'Uzycie: bash install-android.sh [numer 1-20]'; fi
if [[ ${1:-} == --help ]]; then
  printf '%s\n' 'Uzycie: bash install-android.sh [numer 1-20]' 'Domyslnie: 2 watki, portfel terrakot2001, verus.farm:9999.'
  exit 0
fi
worker=${1:-${VERUS_WORKER:-}}
if [[ -z $worker ]]; then
  printf 'Podaj numer telefonu (1-20): '
  read -r worker </dev/tty || fail 'Nie podano numeru. Uruchom z argumentem 1-20.'
fi
wallet=${VERUS_WALLET:-RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox}
pool=${VERUS_POOL:-stratum+tcp://verus.farm:9999}
threads=${VERUS_THREADS:-2}

[[ $worker =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer telefonu musi byc od 1 do 20.'
[[ $wallet =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ ]] || fail 'Niepoprawny adres VRSC.'
[[ $pool =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ ]] || fail 'Niepoprawny pool.'
[[ $threads =~ ^[1-9][0-9]?$ ]] || fail 'Niepoprawna liczba watkow.'
(( threads <= $(nproc) )) || fail 'Liczba watkow przekracza dostepne CPU.'
[[ $(dpkg --print-architecture) == aarch64 ]] ||
  fail 'Termux nie jest ARM64 (aarch64). Primo nie zostanie zainstalowany.'
abi=$(getprop ro.product.cpu.abilist)
[[ $abi == *arm64-v8a* ]] || fail 'Android nie zglasza ABI arm64-v8a.'
features=$(grep -m1 '^Features[[:space:]]*:' /proc/cpuinfo 2>/dev/null || true)
if [[ -n $features ]]; then
  [[ " $features " =~ [[:space:]]aes[[:space:]] && " $features " =~ [[:space:]]pmull[[:space:]] ]] ||
    fail 'Brak wymaganych instrukcji AES/PMULL w /proc/cpuinfo.'
else
  printf 'UWAGA: brak dostepu do CPU Features. Zgodnosc sprawdzimy testem minera.\n'
fi
base="$HOME/verus-android"
service="$PREFIX/var/service/verus-android"
boot="$HOME/.termux/boot/90-verus-android"
# Re-running a completed installation with the same configuration is safe.
# Do not overwrite any existing or unmanaged files.
if [[ -f $base/.managed-v02 && -x $base/ctl && -f $base/config && -f $service/run && -f $boot ]]; then
  if (
      source "$base/config"
      [[ $WORKER == "$worker" && $WALLET == "$wallet" && $POOL == "$pool" && $THREADS == "$threads" ]]
  ); then
    printf 'Konfiguracja telefonu %s jest juz zainstalowana. Uruchamiam usluge.\n' "$worker"
    exec "$base/ctl" start
  fi
  fail 'Istnieje konfiguracja o innych ustawieniach. Nie nadpisuje jej automatycznie.'
fi
for p in "$base" "$service" "$boot"; do
  [[ ! -e $p && ! -L $p ]] || fail "Istnieje $p. Nie nadpisuje poprzedniej instalacji."
done
printf 'Telefon: %s | pool: %s | worker: %s | watki: %s\n' "$worker" "$pool" "$worker" "$threads"
printf 'Adres wyplat: %s\n' "$wallet"
pkg update -y
pkg install -y curl ca-certificates coreutils procps util-linux termux-services
for name in ccminer primo-arm-miner primo; do
  if pgrep -x "$name" >/dev/null 2>&1; then
    fail "Dziala juz $name. Zatrzymaj poprzedni miner przed instalacja."
  fi
done
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
curl --proto '=https' --tlsv1.2 -fsSL https://primolab.dev/install.sh -o "$work/primo.sh"
sh -n "$work/primo.sh"
sh "$work/primo.sh"
export PATH="$PREFIX/bin:$HOME/.local/bin:$HOME/bin:$PATH"
miner=$(command -v primo-arm-miner || command -v primo || true)
[[ $miner == /* && -x $miner ]] || fail 'Nie znaleziono pliku wykonywalnego Primo.'
version_output=$("$miner" -V 2>&1) || fail 'Nie mozna wykonac Primo. Sprawdz ABI i biblioteki.'
printf '%s\n' "$version_output"
[[ $version_output =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] || fail 'Nie rozpoznano wersji.'
dpkg --compare-versions "${BASH_REMATCH[1]}" ge 1.1.1 || fail 'Primo 1.1.1 lub nowszy jest wymagany.'
[[ -x $PREFIX/share/termux-services/svlogger ]] || fail 'Brak loggera termux-services.'
command -v flock >/dev/null || fail 'Brak flock.'
umask 077
mkdir -p "$work/app" "$work/service/log"
{
  printf 'WALLET=%q\n' "$wallet"
  printf 'POOL=%q\n' "$pool"
  printf 'WORKER=%q\n' "$worker"
  printf 'THREADS=%q\n' "$threads"
  printf 'MINER=%q\n' "$miner"
} > "$work/app/config"
cat > "$work/app/mine" <<'MINE'
#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail
base="$HOME/verus-android"
source "$base/config"
cd "$base"
# flock prevents a test and the supervised miner running simultaneously.
exec flock -n -F "$base/miner.lock" "$MINER" -a verus -o "$POOL" -u "$WALLET.$WORKER" -p x -t "$THREADS" -r -1 -R 10
MINE
cat > "$work/app/ctl" <<'CTL'
#!/data/data/com.termux/files/usr/bin/bash
# Control only the service managed by this installer.
set -Eeuo pipefail
base="$HOME/verus-android"
source "$base/config"
export SVDIR="$PREFIX/var/service" LOGDIR="$PREFIX/var/log"
service="$SVDIR/verus-android"
log="$LOGDIR/sv/verus-android/current"
export PATH="$PREFIX/bin:$PATH"

lock_busy() {
  local rc=0
  flock -n -E 42 "$base/miner.lock" true || rc=$?
  [[ $rc -eq 42 ]]
}
running_miner() {
  local status pid exe expected
  status=$(sv status "$service" 2>/dev/null) || return 1
  status=${status%%;*}
  [[ $status =~ ^run:.*\(pid[[:space:]]+([0-9]+)\) ]] || return 1
  pid=${BASH_REMATCH[1]}
  lock_busy || return 1
  kill -0 "$pid" 2>/dev/null || return 1
  # The same-UID /proc link is normally readable; lock and runit are
  # still useful when an Android build denies access to /proc/PID/exe.
  exe=$(readlink "/proc/$pid/exe" 2>/dev/null || true)
  expected=$(readlink -f "$MINER")
  [[ -z $exe || $exe == "$expected" ]]
}
start() {
  [[ -f $service/run ]] || { echo 'Brak uslugi.' >&2; return 1; }
  if [[ -e $service/down ]] && lock_busy; then
    echo 'Miner jest uruchomiony recznie. Najpierw zatrzymaj poprzedni test (Ctrl+C).' >&2
    return 1
  fi
  termux-wake-lock || { echo 'Nie udalo sie uzyskac Wake Lock.' >&2; return 1; }
  # The installer runs before a fresh login shell, so start runit now.
  . "$PREFIX/etc/profile.d/start-services.sh"
  local ready=0
  for ((i=0;i<20;i++)); do
    if sv status "$service" >/dev/null 2>&1; then ready=1; break; fi
    sleep 1
  done
  if (( ! ready )); then
    touch "$service/down"
    if ! lock_busy; then termux-wake-unlock || true; fi
    echo 'Nadzorca uslug nie odpowiada. Otworz ponownie Termux i wykonaj ~/verus-android/ctl start.' >&2
    return 1
  fi
  if ! sv-enable verus-android; then
    touch "$service/down"
    sv down "$service" || true
    if ! lock_busy; then termux-wake-unlock || true; fi
    echo 'Nie udalo sie wlaczyc uslugi.' >&2
    return 1
  fi
  # runit first runs a 10 s restart delay. Require an actual miner
  # process holding the lock for two consecutive checks.
  for ((i=0;i<40;i++)); do
    if running_miner; then
      sleep 3
      if running_miner; then
        printf 'Worker %s dziala. Autostart wlaczony.\n' "$WORKER"
        sv status "$service"
        return 0
      fi
    fi
    sleep 1
  done
  touch "$service/down"
  sv down "$service" || true
  if ! lock_busy; then termux-wake-unlock || true; fi
  echo 'Miner nie wystartowal stabilnie. Wylaczono autostart.' >&2
  [[ ! -f $log ]] || tail -n 25 "$log" >&2
  return 1
}
stop() {
  touch "$service/down"
  if sv down "$service"; then
    # This is an app-wide Termux wake lock. Release only if no
    # foreground copy of our miner is still running.
    if ! lock_busy; then termux-wake-unlock || true; fi
    echo 'Miner zatrzymany; autostart wylaczony.'
  else
    echo 'Nie potwierdzono zatrzymania procesu; autostart wylaczony.' >&2
    return 1
  fi
}
case "${1:-status}" in
  start) start ;;
  stop) stop ;;
  restart) stop; start ;;
  status)
    printf 'Worker: %s | Watki: %s | Pool: %s\n' "$WORKER" "$THREADS" "$POOL"
    if [[ -e $service/down ]]; then echo 'Autostart: OFF'; else echo 'Autostart: ON'; fi
    sv status "$service"
    ;;
  log) exec tail -n 30 -F "$log" ;;
  *) echo 'Uzycie: ctl start|stop|restart|status|log' >&2; exit 2 ;;
esac
CTL
cat > "$work/service/run" <<'RUN'
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
# Limit restart frequency if the binary or network configuration is broken.
sleep 10
exec "$HOME/verus-android/mine"
RUN
ln -s "$PREFIX/share/termux-services/svlogger" "$work/service/log/run"
touch "$work/service/down"
cat > "$work/boot" <<'BOOT'
#!/data/data/com.termux/files/usr/bin/sh
# Managed by verus-android installer. Respect a disabled service.
[ -e "$PREFIX/var/service/verus-android/down" ] && exit 0
termux-wake-lock || exit 1
. "$PREFIX/etc/profile.d/start-services.sh"
BOOT
touch "$work/app/.managed-v02"
chmod 700 "$work/app/mine" "$work/app/ctl" "$work/service/run" "$work/boot"
bash -n "$work/app/mine"
bash -n "$work/app/ctl"
sh -n "$work/service/run"
sh -n "$work/boot"
mkdir -p "$PREFIX/var/service" "$HOME/.termux/boot"
# Initial installation only: never replace an existing configuration.
mv -Tn "$work/app" "$base"
[[ ! -e $work/app ]] || fail 'Katalog instalacji pojawil sie podczas instalacji.'
mv -Tn "$work/service" "$service"
[[ ! -e $work/service ]] || fail 'Usluga pojawila sie podczas instalacji.'
mv -Tn "$work/boot" "$boot"
[[ ! -e $work/boot ]] || fail 'Skrypt boot pojawil sie podczas instalacji.'
printf '\nZainstalowano worker %s. Uruchamiam miner i autostart...\n' "$worker"
printf '%s\n' 'Pierwszy start: 2 watki domyslnie, obserwuj temperature i zaakceptowane udzialy.'
"$base/ctl" start
printf '\n%s\n' 'Gotowe. Upewnij sie, ze Termux:Boot zostal otwarty raz i nie jest usypiany przez Androida.'
printf '%s\n' 'Status: ~/verus-android/ctl status' 'Log: ~/verus-android/ctl log' 'Stop: ~/verus-android/ctl stop' 'Start: ~/verus-android/ctl start'
