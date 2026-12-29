#!/data/data/com.termux/files/usr/bin/bash
# New phone only, matched to original v0.4 directory and interfaces.
set -Eeuo pipefail
umask 077
fail(){ echo "BLAD: $*" >&2; exit 1; }
[[ ${PREFIX:-} == /data/data/com.termux/files/usr && ${HOME:-} == /data/data/com.termux/files/home ]] || fail 'Uruchom w aplikacji Termux.'
(( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
[[ $(/system/bin/getprop ro.product.device) == a20e && $(/system/bin/getprop ro.build.version.release) == 13 ]] || fail 'Profil testowy tylko dla SM-A202F, Android 13.'
[[ $(dpkg --print-architecture) == aarch64 ]] || fail 'Wymagany ARM64.'
src=$(cd -- "$(dirname -- "$0")" && pwd)
[[ -r $src/worker && -r $src/farm-key.pub && -r $src/expected-serial ]] || fail 'Brak plikow z prepare.'
worker=$(cat "$src/worker")
pub=$(cat "$src/farm-key.pub")
expected=$(cat "$src/expected-serial")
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
for cmd in python3 curl flock sv sv-enable sshd termux-battery-status termux-wake-lock; do
  command -v "$cmd" >/dev/null || fail "Brak $cmd; zainstaluj zaleznosci."
done
[[ -x $PREFIX/share/termux-services/svlogger ]] || fail 'Brak loggera termux-services.'
python3 "$src/controller.py" --check || fail 'Brak poprawnego odczytu czujnikow.'
wallet='RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox'
pool='stratum+tcp://verus.farm:9999'
echo "Worker $worker, serial $expected, pool $pool, publiczny adres $wallet; max 2, start 1."
echo 'Instalacja nowego telefonu i oficjalnego minera Primo; miner nie bedzie uruchomiony.'
read -rp 'Potwierdz dane i instalacje (TAK): ' answer
[[ $answer == TAK ]] || exit 1
work=$(mktemp -d "$HOME/.terra06.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/app/bin" "$work/service/log"
for f in controller.py report.py ctl mine; do install -m 700 "$src/$f" "$work/app/$f"; done
curl --proto '=https' --tlsv1.2 -fsSL --retry 2 https://primolab.dev/install.sh -o "$work/primo.sh"
sh -n "$work/primo.sh"
sha256sum "$work/primo.sh"
echo 'Oficjalny instalator Primo, weryfikuje sumy binarium; powyzsza suma instalatora jest informacyjna.'
read -rp 'Uruchomic instalator Primo (TAK)? ' answer
[[ $answer == TAK ]] || exit 1
env -u PRIMO_DOWNLOAD_URL -u PRIMO_BASE_URL PRIMO_INSTALL_DIR="$work/app/bin" sh "$work/primo.sh"
miner="$work/app/bin/primo-arm-miner"
[[ -x $miner ]] || fail 'Brak binarium w oczekiwanym katalogu. Nie uruchamiam.'
version_output=$("$miner" -V 2>&1) || fail 'Nie mozna sprawdzic wersji Primo.'
echo "$version_output"
[[ $version_output =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] || fail 'Nie rozpoznano wersji.'
dpkg --compare-versions "${BASH_REMATCH[1]}" ge 1.1.1 || fail 'Wymagane Primo >=1.1.1.'
{
    printf 'WALLET=%q\nPOOL=%q\nWORKER=%q\nTHREADS=2\nINITIAL=1\nPYTHON=%q\nMINER=%q\n' "$wallet" "$pool" "$worker" "$(command -v python3)" "$base/bin/primo-arm-miner"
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
touch "$work/app/.managed-v06"
chmod 700 "$work/service/run" "$work/boot"
bash -n "$work/app/ctl"; bash -n "$work/app/mine"; sh -n "$work/service/run"; sh -n "$work/boot"
python3 -m py_compile "$work/app/controller.py" "$work/app/report.py"
# Confirm sensor access once more before placing files.
python3 "$work/app/controller.py" --check || fail 'Odczyt przestal dzialac.'
mkdir -p "$PREFIX/var/service" "$HOME/.termux/boot"
# Initially DOWN, no armed marker. Never overwrite.
mv -Tn "$work/app" "$base"; [[ ! -e $work/app ]] || fail 'Konflikt katalogu.'
mv -Tn "$work/service" "$service"; [[ ! -e $work/service ]] || fail 'Konflikt uslugi.'
mv -Tn "$work/boot" "$boot"; [[ ! -e $work/boot ]] || fail 'Konflikt boot.'
# The original controller service can run in OBSERVE_ONLY even with a miner binary present.
"$base/ctl" start || fail 'Kontroler nie wystartowal; nie uruchamiam SSH w ciemno.'
bash "$src/farm-access.sh" phone "$worker" "$pub" || fail 'Kontroler jest rozbrojony, ale instalacja SSH nie powiodla sie.'
[[ ! -e "$HOME/farm-access.sh" ]] && install -m 700 "$src/farm-access.sh" "$HOME/farm-access.sh" || true
echo '=== STATUS: BEZ KOPANIA ==='
"$base/ctl" status
echo 'Porownaj odcisk klucza hosta z komunikatu SSH i zarejestruj telefon na PC (farm-access.sh register).'
