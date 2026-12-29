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
prop(){ ADB shell getprop "$1" | tr -d '\r\n'; }
source "$root/telefon/device-check.sh"
serial=$(prop ro.serialno)
model=$(prop ro.product.model)
vendor_model=$(prop ro.product.vendor.model)
product=$(prop ro.product.device)
vendor_product=$(prop ro.product.vendor.device)
android=$(prop ro.build.version.release)
sdk=$(prop ro.build.version.sdk)
abi=$(prop ro.product.cpu.abilist)
rom=$(prop ro.build.fingerprint)
[[ $serial =~ ^[A-Za-z0-9_-]+$ && $serial != unknown && $serial != UNKNOWN && -n $rom ]] || fail 'Nie mozna potwierdzic serialu lub firmware.'
terra_device_ok "$sdk" "$model" "$vendor_model" "$product" "$vendor_product" "$abi" ||
    fail "Niepotwierdzony A20e/ARM64/SDK33: model=$model vendor=$vendor_model product=$product vendor_device=$vendor_product SDK=$sdk."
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
printf 'Telefon: %s (%s), Android %s / SDK %s, firmware %s, proponowany wolny worker %s.\n' "$model" "$serial" "$android" "$sdk" "$rom" "$worker"
echo 'Sprawdz, czy numer nie jest przydzielony niezarejestrowanemu telefonowi. Nie nadpisuje rejestru PC.'
read -rp 'Przygotowac TYLKO ten telefon (DUMP, brakujace APK z cache, kopiowanie plikow)? (TAK): ' answer
[[ $answer == TAK ]] || exit 1
[[ $(prop ro.serialno) == "$serial" && $(prop ro.build.fingerprint) == "$rom" ]] || fail 'Urzadzenie zmienilo sie po potwierdzeniu.'
cache="$pc/provision-apks"
for pkg in com.termux com.termux.boot; do
    result=$(ADB shell pm path "$pkg" || true)
    if [[ $result != package:* ]]; then
        [[ -s $cache/$pkg.apk && -f $cache/SHA256SUMS ]] || fail "Brak $pkg. Zainstaluj oficjalne Termux i Termux:Boot z tego samego zrodla, potem powtorz."
        # Verify the exact named cached APK, no -r, no uninstall.
        (cd "$cache"; awk -v name="$pkg.apk" '$2==name {print}' SHA256SUMS | sha256sum -c -) || fail "Niepoprawna suma $pkg."
        timeout 180s adb -s "$dev" install "$cache/$pkg.apk" || fail "Nie zainstalowano $pkg."
    fi
done
# Only read-oriented DUMP permission, explicitly authorized above.
ADB shell pm grant com.termux android.permission.DUMP || fail 'Nie udalo sie nadac DUMP. Sprawdz wersje Termux; nie obchodze zabezpieczen.'
status=$(ADB shell dumpsys package com.termux); grep -Eq 'android\.permission\.DUMP: granted=true' <<< "$status" || fail 'DUMP niepotwierdzone.'
result=$(ADB shell pm path com.termux.api || true)
[[ $result != package:* ]] || echo 'Termux:API dostepne jako alternatywne zrodlo danych baterii.'
dir="/sdcard/Download/terra-v06-$worker"
if ADB shell test -e "$dir"; then fail "Katalog $dir juz istnieje; nie nadpisuje."; fi
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
cp "$root"/telefon/{controller.py,report.py,ctl,mine,farm-access.sh,install-phone.sh,guarded-services.sh,device-check.sh} "$stage/"
printf '%s\n' "$worker" > "$stage/worker"
printf '%s\n' "$serial" > "$stage/expected-serial"
printf '%s\n' "$pub" > "$stage/farm-key.pub"
printf '%s\n' "$rom" > "$stage/expected-firmware"
(cd "$stage"; sha256sum -- * > SHA256SUMS)
ADB shell mkdir "$dir"
ADB push "$stage/." "$dir/" 
echo 'W Termux (po termux-setup-storage i zezwoleniu, jesli jeszcze nie nadano):'
printf 'cd %s && sha256sum -c SHA256SUMS && bash install-phone.sh\n' "$dir"
echo 'Pliki na telefonie zawieraja tylko publiczny klucz farmy, nie prywatny.'
