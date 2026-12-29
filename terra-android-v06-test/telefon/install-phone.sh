#!/data/data/com.termux/files/usr/bin/bash
# New phone only, matched to original v0.4 directory and interfaces.
set -Eeuo pipefail
umask 077
fail(){ echo "BLAD: $*" >&2; exit 1; }
[[ ${PREFIX:-} == /data/data/com.termux/files/usr && ${HOME:-} == /data/data/com.termux/files/home ]] || fail 'Uruchom w aplikacji Termux.'
(( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
src=$(cd -- "$(dirname -- "$0")" && pwd)
[[ -r $src/worker && -r $src/farm-key.pub && -r $src/expected-serial && -r $src/expected-firmware && -r $src/adb-id && -r $src/api-available ]] || fail 'Brak plikow z prepare.'
(cd "$src"; sha256sum -c SHA256SUMS) || fail 'Niekompletna paczka.'
source "$src/device-check.sh"
prop(){ /system/bin/getprop "$1"; }
terra_device_ok "$(prop ro.build.version.sdk)" "$(prop ro.product.model)" "$(prop ro.product.vendor.model)" "$(prop ro.product.device)" "$(prop ro.product.vendor.device)" "$(prop ro.product.cpu.abilist)" ||
  fail 'Niepotwierdzony A20e/Android 13/ARM64.'
[[ $(dpkg --print-architecture) == aarch64 ]] || fail 'Wymagany Termux ARM64.'
[[ $(prop ro.build.fingerprint) == "$(cat "$src/expected-firmware")" ]] || fail 'Firmware zmienilo sie po przygotowaniu.'
worker=$(cat "$src/worker")
pub=$(cat "$src/farm-key.pub")
expected=$(cat "$src/expected-serial")
adb_id=$(cat "$src/adb-id")
api_available=$(cat "$src/api-available")
[[ $adb_id =~ ^[A-Za-z0-9_.:-]+$ && $api_available =~ ^[01]$ ]] || fail 'Niepoprawne metadane PC.' 
[[ $worker =~ ^([1-9]|1[0-9]|20)$ && $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ && $expected =~ ^[A-Za-z0-9_-]+$ ]] || fail 'Niepoprawne parametry przygotowania.'
# ro.serialno can be restricted in app context: PC already checked exact target.
# Require worker and serial on screen, refuse contradictory readable serial.
serial=$(/system/bin/getprop ro.serialno)
[[ -z $serial || $serial == unknown || $serial == "$expected" ]] || fail 'Inny telefon.'
base="$HOME/verus-android"
service="$PREFIX/var/service/verus-android"
boot="$HOME/.termux/boot/90-verus-android"
for p in "$base" "$service" "$boot" "$HOME/.verus-farm-access" "$PREFIX/var/service/verus-farm-ssh" "$HOME/.termux/boot/verus-farm-ssh"; do
  [[ ! -e $p && ! -L $p ]] || fail "Istnieje $p. Nie nadpisuje."
done
for name in ccminer primo primo-arm-miner; do
  ! pgrep -x "$name" >/dev/null 2>&1 || fail "Dziala miner $name."
done
wallet=${VERUS_WALLET:-RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox}
pool=${VERUS_POOL:-stratum+tcp://verus.farm:9999}
[[ $wallet =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ && $pool =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ ]] || fail 'Niepoprawny portfel/pool.'
echo "Worker $worker, serial $expected, pool $pool, publiczny adres $wallet; max 8, start 1."
echo "Firmware: $(prop ro.build.fingerprint)"
echo 'Instaluje tylko na nowym telefonie, bez uruchamiania minera.'
read -rp 'Potwierdz dane, zaleznosci i instalacje (TAK): ' answer
[[ $answer == TAK ]] || exit 1
# Install missing dependencies, do not upgrade unrelated packages.
declare -a missing=()
for spec in python:python3 curl:curl coreutils:timeout procps:pgrep util-linux:flock termux-services:sv openssh:sshd; do
    command -v "${spec#*:}" >/dev/null || missing+=("${spec%:*}")
done
if (( ${#missing[@]} > 0 )); then
    pkg update && pkg install -y "${missing[@]}" ca-certificates || fail 'Nie udalo sie zainstalowac zaleznosci.'
fi
for cmd in python3 curl flock sv sv-enable sshd termux-wake-lock service-daemon pgrep timeout; do
  command -v "$cmd" >/dev/null || fail "Brak $cmd; sprawdz pakiety Termux."
done
for name in ccminer primo primo-arm-miner; do
  ! pgrep -x "$name" >/dev/null 2>&1 || fail "Dziala miner $name."
done
python3 -c 'import sys; assert sys.version_info >= (3,10)'  || fail 'Wymagany Python >=3.10.'
[[ -x $PREFIX/share/termux-services/svlogger ]] || fail 'Brak loggera termux-services.'
# API is optional; use it only if native battery telemetry is not accessible.
if ! command -v termux-battery-status >/dev/null; then
    if [[ $api_available == 1 ]]; then
        pkg install -y termux-api || echo 'UWAGA: brak narzedzia API; proba natywnego odczytu baterii.'
    fi
fi
# Do not replace a customized profile. Recognize package stock script or our exact guard.
profile="$PREFIX/etc/profile.d/start-services.sh"
backup="$profile.terra-original"
[[ -f $profile && ! -L $profile ]] || fail 'Nieznany profil uslug Termux.'
profile_sha=$(sha256sum "$profile" | awk '{print $1}')
if ! cmp -s "$profile" "$src/guarded-services.sh"; then
    canon=$(sed '/^[[:space:]]*#/d;/^[[:space:]]*$/d;s/[[:space:]]//g' "$profile")
    stock=$(printf '%s\n' 'exportSVDIR=$PREFIX/var/service' 'exportLOGDIR=$PREFIX/var/log' '(service-daemonstart>/dev/null2>&1&)')
    [[ $canon == "$stock" && ! -e $backup && ! -L $backup ]] || fail 'Profil uslug niestandardowy; nie nadpisuje. Przeslij zawartosc start-services.sh.'
fi
work=$(mktemp -d "$HOME/.terra06.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/app/bin" "$work/service/log"
for f in controller.py report.py ctl mine guarded-services.sh; do install -m 700 "$src/$f" "$work/app/$f"; done
python3 "$work/app/controller.py" --probe "$work/app/sensor-profile.json" || fail 'Brak trzech poprawnych odczytow. Jesli bateria niedostepna, zainstaluj Termux:API z tego samego zrodla oraz pkg install termux-api; otworz aplikacje i ponow. Nie uruchamiam minera.'
# A new global binary may be installed by upstream. Never replace a known existing one.
! command -v primo-arm-miner >/dev/null || fail 'Istnieje globalny Primo. Nie nadpisuje; potrzebna osobna migracja.'
! command -v primo >/dev/null || fail 'Istnieje globalny Primo. Nie nadpisuje.'

curl --proto '=https' --tlsv1.2 -fsSL --retry 2 https://primolab.dev/install.sh -o "$work/primo.sh"
sh -n "$work/primo.sh"
sha256sum "$work/primo.sh"
echo 'Oficjalny instalator Primo, weryfikuje sumy binarium; powyzsza suma instalatora jest informacyjna.'
read -rp 'Uruchomic instalator Primo (TAK)? ' answer
[[ $answer == TAK ]] || exit 1
env -u PRIMO_DOWNLOAD_URL -u PRIMO_BASE_URL PRIMO_INSTALL_DIR="$work/app/bin" sh "$work/primo.sh"
miner="$work/app/bin/primo-arm-miner"
if [[ ! -x $miner ]]; then
    candidate=$(command -v primo-arm-miner || true)
    [[ -n $candidate && -f $candidate && -x $candidate ]] || fail 'Brak binarium Primo. Nie uruchamiam.'
    install -m 700 "$candidate" "$miner"
fi
version_output=$(timeout 10 "$miner" -V 2>&1) || fail 'Nie mozna sprawdzic wersji Primo.'
echo "$version_output"
[[ $version_output =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] || fail 'Nie rozpoznano wersji.'
dpkg --compare-versions "${BASH_REMATCH[1]}" ge 1.1.1 || fail 'Wymagane Primo >=1.1.1.'
{
    printf 'WALLET=%q\nPOOL=%q\nWORKER=%q\nTHREADS=8\nINITIAL=1\nPYTHON=%q\nMINER=%q\n' "$wallet" "$pool" "$worker" "$(command -v python3)" "$base/bin/primo-arm-miner"
} > "$work/app/config"
cat > "$work/service/run" <<'RUN'
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
sleep 10
exec "$HOME/verus-android/mine"
RUN
ln -s "$PREFIX/share/termux-services/svlogger" "$work/service/log/run"
touch "$work/service/down"
cat > "$work/boot" <<'BOOT'
#!/data/data/com.termux/files/usr/bin/sh
[ -e "$PREFIX/var/service/verus-android/down" ] && exit 0
termux-wake-lock || exit 1
. "$PREFIX/etc/profile.d/start-services.sh"
BOOT
touch "$work/app/.managed-v06" "$work/app/.managed-android13-r5"
chmod 700 "$work/service/run" "$work/boot"
bash -n "$work/app/ctl"; bash -n "$work/app/mine"; sh -n "$work/service/run"; sh -n "$work/boot"
python3 -m py_compile "$work/app/controller.py" "$work/app/report.py"
# Confirm sensor access once more before placing files.
python3 "$work/app/controller.py" --check-profile "$work/app/sensor-profile.json" || fail 'Odczyt przestal dzialac.'
mkdir -p "$PREFIX/var/service" "$HOME/.termux/boot"
# Save original profile and replace atomically only on a fresh install.
[[ $(sha256sum "$profile" | awk '{print $1}') == "$profile_sha" ]] || fail 'Profil zmienil sie podczas instalacji; nie nadpisuje.'
if ! cmp -s "$profile" "$src/guarded-services.sh"; then
    (set -o noclobber; cat "$profile" > "$backup") || fail 'Konflikt kopii profilu.'
    tmp_profile=$(mktemp "$PREFIX/etc/profile.d/.terra-XXXXXXXX")
    install -m 644 "$src/guarded-services.sh" "$tmp_profile"
    bash -n "$tmp_profile"; sh -n "$tmp_profile"
    mv -T "$tmp_profile" "$profile"
fi
# Initially DOWN, no armed marker. Never overwrite.
mv -Tn "$work/app" "$base"; [[ ! -e $work/app ]] || fail 'Konflikt katalogu.'
mv -Tn "$work/service" "$service"; [[ ! -e $work/service ]] || fail 'Konflikt uslugi.'
mv -Tn "$work/boot" "$boot"; [[ ! -e $work/boot ]] || fail 'Konflikt boot.'
# The original controller service can run in OBSERVE_ONLY even with a miner binary present.
"$base/ctl" start || fail 'Kontroler nie wystartowal; nie uruchamiam SSH w ciemno.'
bash "$src/farm-access.sh" phone "$worker" "$pub" || fail 'Kontroler jest rozbrojony, ale instalacja SSH nie powiodla sie.'
[[ ! -e "$HOME/farm-access.sh" ]] && install -m 700 "$src/farm-access.sh" "$HOME/farm-access.sh" || true
echo '=== STATUS: BEZ KOPANIA ==='
echo 'Zachowano profil czujnikow i kopie start-services.sh. Po testach pod nadzorem: ~/verus-android/ctl auto-on (jednorazowa zgoda).'

"$base/ctl" status
echo 'Porownaj odcisk klucza hosta z komunikatu SSH. Na PC w tym samym katalogu repo wykonaj:'
printf 'bash register-v06.sh %s %s %s\n' "$worker" "$adb_id" "$(whoami)"
echo 'Adres wlan0 zostanie odczytany przez ADB. Nie odlaczaj jeszcze telefonu.'
