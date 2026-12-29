#!/usr/bin/env bash
# Keep the old registration and its host-key verification; record serial only after success.
set -Eeuo pipefail
umask 077
fail(){ echo "BLAD: $*" >&2; exit 1; }
[[ $# == 4 ]] || fail 'Uzyj: bash register-v06.sh NR ADB_ID IP LOGIN'
worker=$1; dev=$2; ip=$3; login=$4
[[ $worker =~ ^([1-9]|1[0-9]|20)$ && $dev =~ ^[A-Za-z0-9_.:-]+$ ]] || fail 'Niepoprawny worker/ADB ID'
pc="$HOME/.config/verus-farm"
farm="$HOME/farma-a20e/farm-access.sh"
[[ -f $farm ]] || fail 'Brak dotychczasowego farm-access.sh.'
[[ ! -e $pc/targets/$worker && ! -L $pc/targets/$worker && ! -e $pc/provision-serials/$worker && ! -L $pc/provision-serials/$worker ]] || fail 'Istnieje rejestracja; nie nadpisuje.'
serial=$(timeout 10s adb -s "$dev" shell getprop ro.serialno | tr -d '\r\n')
[[ $serial =~ ^[A-Za-z0-9_-]+$ ]] || fail 'Brak serialu.'
expected=$(timeout 10s adb -s "$dev" shell cat "/sdcard/Download/terra-v06-$worker/expected-serial" | tr -d '\r\n')
[[ $expected == "$serial" ]] || fail 'Inny telefon niz przygotowany.'
echo "Porownaj odcisk HOSTA SSH z tym wyswietlonym bezposrednio w Termuxie. Nie akceptuj innego."
bash "$farm" register "$worker" "$ip" "$login"
mkdir -p "$pc/provision-serials"
(set -o noclobber; printf '%s\n' "$serial" > "$pc/provision-serials/$worker") || fail 'Rejestracja SSH gotowa, ale konflikt zapisu serialu. Nie nadpisano.'
bash "$farm" status "$worker"
