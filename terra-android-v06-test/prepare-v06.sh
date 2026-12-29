#!/usr/bin/env bash
# Stage just one Android 13 device; no changes to working farm/Pi.
set -Eeuo pipefail
umask 077
fail(){ echo "BLAD: $*" >&2; exit 1; }
[[ $# == 2 ]] || fail 'Uzyj: bash prepare-v06.sh auto|NR ADB_ID'
want=$1; dev=$2
[[ $dev =~ ^[A-Za-z0-9_.:-]+$ ]] || fail 'Niepoprawny ADB_ID.'
root=$(cd -- "$(dirname -- "$0")" && pwd)
pc="$HOME/.config/verus-farm"
ADB(){ timeout 30s adb -s "$dev" "$@"; }
[[ $(ADB get-state) == device ]] || fail 'Telefon nieautoryzowany.'
serial=$(ADB shell getprop ro.serialno | tr -d '\r\n')
model=$(ADB shell getprop ro.product.model | tr -d '\r\n')
product=$(ADB shell getprop ro.product.device | tr -d '\r\n')
android=$(ADB shell getprop ro.build.version.release | tr -d '\r\n')
[[ $serial =~ ^[A-Za-z0-9_-]+$ && ( $model == SM-A202F || $model == SM_A202F ) && $product == a20e && $android == 13 ]] || fail 'Nie jest to SM-A202F/a20e Android 13.'
[[ -s $pc/id_ed25519.pub && -f $pc/id_ed25519 ]] || fail 'Brak dotychczasowej pary kluczy farmy; nie generuje nowej.'
pub=$(awk 'NR==1 {print $1" "$2}' "$pc/id_ed25519.pub")
[[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Niepoprawny publiczny klucz.'
ssh-keygen -lf "$pc/id_ed25519.pub" >/dev/null || fail 'Niesprawny klucz publiczny.'
occupied(){ [[ -e "$pc/targets/$1" || -e "$pc/provision-serials/$1" || -L "$pc/targets/$1" || -L "$pc/provision-serials/$1" ]] || { [[ -f "$pc/known_hosts" ]] && ssh-keygen -F "$(printf 'A20E-%02d' "$1")" -f "$pc/known_hosts" >/dev/null; }; }
if [[ $want == auto ]]; then
    worker=''
    for i in {2..20}; do if ! occupied "$i"; then worker=$i; break; fi; done
    [[ -n $worker ]] || fail 'Brak wolnego numeru workera.'
else
    [[ $want =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer 1..20.'
    worker=$want
    ! occupied "$worker" || fail 'Worker jest juz zarejestrowany lub ma zapisany serial/klucz.'
fi
for p in "$pc"/provision-serials/*; do
    [[ -f $p ]] || continue
    [[ $(cat "$p") != "$serial" ]] || fail "Ten serial jest juz zarejestrowany jako ${p##*/}."
done
for pkg in com.termux com.termux.boot com.termux.api; do
    result=$(ADB shell pm path "$pkg")
    [[ $result == package:* ]] || fail "Brak $pkg."
done
printf 'Telefon: %s (%s), Android %s, proponowany wolny worker %s.\n' "$model" "$serial" "$android" "$worker"
echo 'Sprawdz, czy numer nie jest przydzielony niezarejestrowanemu telefonowi. Na PC niczego nie nadpisuje.'
read -rp 'Skopiowac pliki tylko na ten telefon (TAK)? ' answer
[[ $answer == TAK ]] || exit 1
dir="/sdcard/Download/terra-v06-$worker"
if ADB shell test -e "$dir"; then fail "Katalog $dir juz istnieje; nie nadpisuje."; fi
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
cp "$root"/telefon/{controller.py,report.py,ctl,mine,farm-access.sh,install-phone.sh} "$stage/"
printf '%s\n' "$worker" > "$stage/worker"
printf '%s\n' "$serial" > "$stage/expected-serial"
printf '%s\n' "$pub" > "$stage/farm-key.pub"
ADB shell mkdir "$dir"
ADB push "$stage/." "$dir/" 
echo 'W Termux (po termux-setup-storage i zezwoleniu, jesli jeszcze nie nadano):'
printf 'bash %s/install-phone.sh\n' "$dir"
echo 'Pliki na telefonie zawieraja tylko publiczny klucz farmy, nie prywatny.'
