#!/usr/bin/env bash
# Register exactly the reserved device in existing farm format.
set -Eeuo pipefail
umask 077
fail(){ echo "BLAD: $*" >&2; exit 1; }
adopt=0
if [[ ${1:-} == --adopt-r2 ]]; then adopt=1; shift; fi
[[ $# == 3 || $# == 4 ]] || fail 'Uzyj: bash register-v06.sh [--adopt-r2] NR ADB_ID LOGIN (lub NR ADB_ID IP LOGIN)'
worker=$1; dev=$2
[[ $worker =~ ^([1-9]|1[0-9]|20)$ && $dev =~ ^[A-Za-z0-9_.:-]+$ ]] || fail 'Niepoprawny worker/ADB ID'
pc="$HOME/.config/verus-farm"
farm="$HOME/farma-a20e/farm-access.sh"
[[ -f $farm ]] || fail 'Brak dotychczasowego farm-access.sh.'
exec 8>"$pc/provision-v06.lock"
flock -n 8 || fail 'Inne przygotowanie/rejestracja v06 jest w toku.'
[[ ! -e $pc/targets/$worker && ! -L $pc/targets/$worker && ! -e $pc/provision-serials/$worker && ! -L $pc/provision-serials/$worker ]] || fail 'Istnieje rejestracja; nie nadpisuje.'
serial=$(timeout 10s adb -s "$dev" shell getprop ro.serialno | tr -d '\r\n')
rom=$(timeout 10s adb -s "$dev" shell getprop ro.build.fingerprint | tr -d '\r\n')
[[ $serial =~ ^[A-Za-z0-9_-]+$ && -n $rom ]] || fail 'Brak serialu/firmware.'
reservation="$pc/pending-v06/$worker"
if [[ ! -e $reservation && ! -L $reservation && $adopt == 1 ]]; then
    if [[ -f $pc/known_hosts ]] && ssh-keygen -F "$(printf 'A20E-%02d' "$worker")" -f "$pc/known_hosts" >/dev/null; then
        fail 'Istnieje zapisany klucz hosta bez rejestracji; sprawdz recznie.'
    fi
    # r2 staged in shared storage. Read metadata over authorized ADB, never reinstall.
    old="/sdcard/Download/terra-v06-$worker"
    old_read(){ timeout 10s adb -s "$dev" shell cat "$old/$1" | tr -d '\r\n'; }
    [[ $(old_read worker) == "$worker" && $(old_read expected-serial) == "$serial" && $(old_read expected-firmware) == "$rom" ]] ||
        fail 'Brak zgodnych metadanych r2; nie rejestruje.'
    for p in "$pc"/pending-v06/* "$pc"/provision-serials/*; do
        [[ -f $p ]] || continue
        [[ $(sed -n '1p' "$p") != "$serial" ]] || fail 'Serial juz zarezerwowany/zarejestrowany pod innym numerem.'
    done
    echo "Dolaczenie juz zainstalowanego r2: worker $worker, $serial. Bez zmian na telefonie."
    read -rp 'Potwierdz rezerwacje i rejestracje (TAK): ' answer
    [[ $answer == TAK ]] || exit 1
    mkdir -p "$pc/pending-v06"
    (set -o noclobber; printf '%s\n%s\n' "$serial" "$rom" > "$reservation") || fail 'Konflikt rezerwacji.'
fi
[[ -f $reservation && ! -L $reservation ]] || fail 'Brak rezerwacji na PC; najpierw prepare r3 lub --adopt-r2 dla gotowej instalacji r2.' 
[[ $(sed -n '1p' "$reservation") == "$serial" && $(sed -n '2p' "$reservation") == "$rom" ]] || fail 'Inny telefon lub firmware niz przygotowany.'
for p in "$pc"/provision-serials/*; do
    [[ -f $p ]] || continue
    [[ $(cat "$p") != "$serial" ]] || fail 'Serial juz istnieje w farmie.'
done
if [[ $# == 3 ]]; then
    login=$3
    ip=$(timeout 10s adb -s "$dev" shell ip -4 -o addr show dev wlan0 | tr -d '\r' | awk '$3=="inet"{split($4,a,"/");print a[1]}' | sort -u)
else
    ip=$3; login=$4
fi
[[ $ip =~ ^192\.168\.0\.([1-9][0-9]{0,2})$ ]] && (( 10#${BASH_REMATCH[1]} <= 254 )) || fail 'Nie odnaleziono jednego IP farmy na wlan0. Polacz telefon z Wi-Fi farmy.'
[[ $login =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]] || fail 'Niepoprawny login.'
echo "Worker $worker, $serial, $login@$ip."
echo "Porownaj odcisk HOSTA SSH z tym wyswietlonym bezposrednio w Termuxie. Nie akceptuj innego."
# Delegate existing strict worker/host-key validation; never disable host verification.
bash "$farm" register "$worker" "$ip" "$login"
mkdir -p "$pc/provision-serials"
(set -o noclobber; printf '%s\n' "$serial" > "$pc/provision-serials/$worker") || fail 'Rejestracja SSH gotowa, ale konflikt zapisu serialu. Nie nadpisano.'
rm -- "$reservation"
bash "$farm" status "$worker"
