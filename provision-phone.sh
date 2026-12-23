#!/usr/bin/env bash
# Terra Farm Provision v0.1. No root; uses tested v0.4 miner and v0.1 SSH.
set -Eeuo pipefail
umask 077
REPO=https://raw.githubusercontent.com/terrakot2001/verus-arm-installer
SELF_URL="$REPO/main/provision-phone.sh"
MINER_URL="$REPO/768becf93f9731badfcef2a038eea8b51bd4d23e/install-android.sh"
MINER_SHA=4a5ff9b85882cf3ae5b641050b0ced3e23a832e86de896fe5036029f1ae920e4
FARM_URL="$REPO/31d953417340ed8d07ce5127a13aece343c452c5/farm-access.sh"
FARM_SHA=a4f86ce0e95042d7e9cc2530a803f40dd10ad6ab9203499cf5b25879fd046c52
FARM_SSID='NETIASPOT-Ahn6'
FIRST_SERIAL='R58N32C7V4A'
PC_DIR="$HOME/.config/verus-farm"
CACHE="$PC_DIR/provision-apks"
SERIAL_DIR="$PC_DIR/provision-serials"
fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
valid_worker() { [[ ${1:-} =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer telefonu musi byc 1-20.'; }
pc_only() {
  [[ ${PREFIX:-} != /data/data/com.termux/files/usr ]] || fail 'To polecenie wykonaj na PC.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
  for x in adb curl ssh-keygen sha256sum timeout; do command -v "$x" >/dev/null || fail "Brakuje $x na PC."; done
  mkdir -p "$PC_DIR" "$CACHE" "$SERIAL_DIR"
}
phone_only() {
  [[ ${PREFIX:-} == /data/data/com.termux/files/usr && "$HOME" == /data/data/com.termux/files/home ]] || fail 'Wykonaj w Termuxie na telefonie.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
}
fetch() {
  local url="$1" sha="$2" out="$3"
  curl --proto '=https' --tlsv1.2 -fsSL --retry 2 "$url" -o "$out"
  printf '%s  %s\n' "$sha" "$out" | sha256sum -c - || fail "Suma kontrolna pliku $out nie zgadza sie."
  bash -n "$out"
}
ad() { timeout 20s adb -s "$DEVICE" "$@"; }
shell_ad() { ad shell "$@" | tr -d '\r'; }
select_device() {
  local want="$1" explicit="${2:-}" d sn model
  valid_worker "$want"
  local -a matches=()
  local -A seen=()
  if [[ -n $explicit ]]; then
    matches=("$explicit")
  else
    while read -r d state _; do
      [[ $state == device ]] || continue
      sn=$(timeout 8s adb -s "$d" shell getprop ro.serialno | tr -d '\r\n') || continue
      [[ $sn =~ ^[A-Za-z0-9_-]+$ ]] || continue
      if [[ $want == 1 ]]; then [[ $sn == "$FIRST_SERIAL" ]] || continue
      else [[ $sn != "$FIRST_SERIAL" ]] || continue; fi
      [[ ! -v 'seen[$sn]' ]] || continue
      seen["$sn"]=1
      matches+=("$d")
    done < <(adb devices -l)
  fi
  if (( ${#matches[@]} != 1 )); then
    adb devices -l >&2
    fail "Nie ma jednego pasujacego telefonu nr $want. Podaj identyfikator ADB jako drugi argument."
  fi
  DEVICE="${matches[0]}"
  [[ $(ad get-state) == device ]] || fail 'Telefon nie jest polaczony przez ADB.'
  SERIAL=$(shell_ad getprop ro.serialno)
  model=$(shell_ad getprop ro.product.model)
  [[ $SERIAL =~ ^[A-Za-z0-9_-]+$ ]] || fail 'Nie udalo sie potwierdzic sprzetowego numeru seryjnego.'
  [[ $model == SM-A202F || $model == SM_A202F ]] || fail "Inny model ($model), oczekiwano Samsung SM-A202F."
  if [[ $want != 1 && $SERIAL == "$FIRST_SERIAL" ]]; then fail 'To jest telefon nr 1. Nie zmieniam go.'; fi
  if [[ $want == 1 && $SERIAL != "$FIRST_SERIAL" ]]; then fail 'Wybrano inny telefon niz sprawdzony nr 1.'; fi
  if [[ -f "$SERIAL_DIR/$want" && $(cat "$SERIAL_DIR/$want") != "$SERIAL" ]]; then fail 'Inny numer seryjny niz zapisany dla tego workera.'; fi
  for d in "$SERIAL_DIR"/*; do
    [[ -f $d && ${d##*/} != "$want" ]] || continue
    [[ $(cat "$d") != "$SERIAL" ]] || fail "Ten telefon jest juz przypisany do workera ${d##*/}."
  done
  printf 'Telefon nr %s | model: %s | numer seryjny: %s | ADB: %s\n' "$want" "$model" "$SERIAL" "$DEVICE"
}
installed() { shell_ad pm path "$1" | grep -q '^package:'; }
cache_apps() {
  local package file path
  select_device 1 "${1:-}"
  local stage
  stage=$(mktemp -d "$CACHE/.stage.XXXXXX")
  trap "rm -rf -- $(printf %q "$stage")" EXIT
  for package in com.termux com.termux.boot; do
    path=$(shell_ad pm path "$package")
    [[ $path == package:*.apk && $path != *$'\n'* ]] || fail "Nie znaleziono pojedynczego APK $package."
    path="${path#package:}"
    printf 'Kopiuje wyłącznie APK %s, bez danych aplikacji.\n' "$package"
    timeout 240s adb -s "$DEVICE" pull "$path" "$stage/$package.apk"
    [[ -s "$stage/$package.apk" ]] || fail 'Pusty plik APK.'
  done
  # Never take any app data, only the two installed packages.
  (cd "$stage"; sha256sum com.termux.apk com.termux.boot.apk > SHA256SUMS)
  for file in com.termux.apk com.termux.boot.apk SHA256SUMS; do
    mv -f "$stage/$file" "$CACHE/$file"
  done
  printf 'Zapisano APK z telefonu nr 1 w %s\n' "$CACHE"
}
verify_cache() {
  [[ -s "$CACHE/com.termux.apk" && -s "$CACHE/com.termux.boot.apk" && -f "$CACHE/SHA256SUMS" ]] || fail 'Brak kopii APK. Wykonaj najpierw cache albo zainstaluj Termux i Termux:Boot z F-Droid.'
  (cd "$CACHE"; sha256sum -c SHA256SUMS)
}
local_farm() {
  # Keep a versioned verified helper here without overwriting the user's existing file.
  local path="$PC_DIR/farm-access-v01.sh"
  if [[ ! -f $path ]] || ! printf '%s  %s\n' "$FARM_SHA" "$path" | sha256sum -c --status; then
    local work
    work=$(mktemp "$PC_DIR/.farm.XXXXXX")
    fetch "$FARM_URL" "$FARM_SHA" "$work" >&2
    mv -f "$work" "$path"
  fi
  printf '%s\n' "$path"
}
prepare_phone() {
  local worker="$1" package path abi status pub helper
  select_device "$worker" "${2:-}"
  abi=$(shell_ad getprop ro.product.cpu.abilist)
  [[ $abi == *arm64-v8a* ]] || fail 'Telefon nie ma ABI ARM64.'
  active_wifi
  printf 'Siec farmy: %s (ID %s)\n' "$FARM_SSID" "$KEEP_ID"
  for package in com.termux com.termux.boot; do
    if ! installed "$package"; then
      verify_cache
      printf 'Instaluje %s (nie nadpisuje zainstalowanych aplikacji).\n' "$package"
      timeout 180s adb -s "$DEVICE" install "$CACHE/$package.apk"
      installed "$package" || fail "Nie udalo sie zainstalowac $package."
    fi
  done
  # Same permission used on the first phone; only for the thermal service.
  shell_ad pm grant com.termux android.permission.DUMP
  status=$(shell_ad dumpsys package com.termux)
  grep -Eq 'android\.permission\.DUMP: granted=true' <<< "$status" ||
    fail 'Termux nie ma DUMP. Uzyj wersji F-Droid; nie odinstalowuje istniejacej aplikacji.'
  printf 'Sprawdzam czujnik AP...\n'
  status=$(shell_ad dumpsys thermalservice)
  grep -q 'mName=AP' <<< "$status" || fail 'Nie znaleziono czujnika AP.'
  printf '%s\n' "$SERIAL" > "$SERIAL_DIR/$worker"
  # Initial launch of both apps to make boot receiver eligible.
  shell_ad am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.termux.boot
  shell_ad am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.termux
  helper=$(local_farm)
  printf 'Przygotowuje klucz SSH (jezeli jeszcze go nie ma)...\n'
  bash "$helper" setup "$worker" >/dev/null
  pub=$(awk 'NR==1 {print $1" "$2}' "$PC_DIR/id_ed25519.pub")
  [[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Brak poprawnego klucza publicznego SSH.'
  printf '\nSkopiuj ponizsza JEDNA komende do Termuksa na WYBRANYM telefonie:\n\n'
  printf "pkg update -y && pkg install -y curl && curl -fsSL '%s' -o provision-phone.sh && bash provision-phone.sh phone %s '%s'\n\n" "$SELF_URL" "$worker" "$pub"
  printf 'Po instalacji wykonaj polecenie register wydrukowane na telefonie.\n'
  printf 'Termux i Termux:Boot: wylacz optymalizacje baterii i sprawdz autostart.\n'
}
active_wifi() {
  local status
  status=$(shell_ad cmd wifi status) || fail 'Brak odczytu stanu Wi-Fi.'
  grep -Fxq "Wifi is connected to \"$FARM_SSID\"" <<< "$status" || fail "Telefon nie jest polaczony z $FARM_SSID. Nie kasuje sieci."
  KEEP_ID=$(sed -nE 's/.*Net ID: ([0-9]+).*/\1/p' <<< "$status")
  [[ $KEEP_ID =~ ^[0-9]+$ ]] || fail 'Nie udalo sie ustalic ID aktywnej sieci.'
}
wifi_clean() {
  local worker="$1" id before listing answer current
  select_device "$worker" "${2:-}"
  active_wifi; before="$KEEP_ID"
  listing=$(shell_ad cmd wifi list-networks)
  printf '%s\n' "$listing"
  printf '\nPozostawie tylko aktywna siec %s, ID %s.\n' "$FARM_SSID" "$before"
  printf 'Usuniecie innych profili usunie ich zapamietane hasla. Wpisz TAK, aby zatwierdzic: '
  read -r answer </dev/tty || fail 'Nie potwierdzono operacji.'
  [[ $answer == TAK ]] || { echo 'Anulowano. Niczego nie usunieto.'; return; }
  mapfile -t ids < <(awk '$1 ~ /^[0-9]+$/ {print $1}' <<< "$listing")
  (( ${#ids[@]} > 0 )) || fail 'Nie ma listy zapisanych sieci.'
  printf '%s\n' "${ids[@]}" | grep -qx "$before" || fail 'Aktywna siec nie znajduje sie na liscie.'
  for id in "${ids[@]}"; do
    [[ $id != "$before" ]] || continue
    active_wifi; [[ $KEEP_ID == "$before" ]] || fail 'Aktywna siec ulegla zmianie. Przerywam.'
    shell_ad cmd wifi forget-network "$id"
  done
  current=$(shell_ad cmd wifi list-networks)
  printf '%s\n' "$current"
  mapfile -t ids < <(awk '$1 ~ /^[0-9]+$/ {print $1}' <<< "$current")
  [[ ${#ids[@]} == 1 && ${ids[0]} == "$before" ]] || fail 'Nie wszystkie nieaktywne profile zostaly usuniete.'
  active_wifi; printf 'OK: tylko %s.\n' "$FARM_SSID"
}
install_phone() {
  phone_only
  local worker="$1" pub="$2" work
  valid_worker "$worker"
  [[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Oczekiwano klucza publicznego z PC.'
  if ! command -v curl >/dev/null || ! command -v sha256sum >/dev/null; then
    pkg install -y curl ca-certificates coreutils
  fi
  work=$(mktemp -d)
  trap "rm -rf -- $(printf %q "$work")" EXIT
  fetch "$MINER_URL" "$MINER_SHA" "$work/install-android.sh"
  fetch "$FARM_URL" "$FARM_SHA" "$work/farm-access.sh"
  printf '\nEtap 1/2: miner v0.4, worker %s\n' "$worker"
  bash "$work/install-android.sh" "$worker"
  printf '\nEtap 2/2: niezalezne SSH v0.1\n'
  if ! bash "$work/farm-access.sh" phone "$worker" "$pub"; then
    fail 'Miner zostal zainstalowany, lecz SSH nie potwierdzono. Po rozwiazaniu bledu ponow komende.'
  fi
  [[ -e "$HOME/farm-access.sh" ]] || cp "$work/farm-access.sh" "$HOME/farm-access.sh"
  printf '\nStatus minera:\n'
  "$HOME/verus-android/ctl" status
  printf '\nZakonczono konfiguracje telefonu nr %s. Zarejestruj go na PC zgodnie z komunikatem SSH.\n' "$worker"
}
usage() {
  cat <<'HELP'
Terra Farm Provision v0.1
Na PC:
  bash provision-phone.sh cache [ADB_ID]           # kopiuje APK Termux + Boot z telefonu nr 1
  bash provision-phone.sh prepare NR [ADB_ID]      # wybiera telefon, instaluje brakujace APK, nadaje DUMP
  bash provision-phone.sh wifi-clean NR [ADB_ID]   # opcjonalnie usuwa inne zapisane sieci; wymaga TAK
W Termuxie:
  bash provision-phone.sh phone NR 'ssh-ed25519 ...' # gotowa komende generuje prepare na PC
Nie kasuje danych istniejacych aplikacji. Nie zmienia telefonu nr 1 podczas przygotowania nr 2.
HELP
}
action=${1:-help}; shift || true
case "$action" in
  cache) [[ $# -le 1 ]] || fail 'Uzyj cache [ADB_ID]'; pc_only; cache_apps "${1:-}";;
  prepare) [[ $# -ge 1 && $# -le 2 ]] || fail 'Uzyj prepare NR [ADB_ID]'; pc_only; prepare_phone "$1" "${2:-}";;
  wifi-clean) [[ $# -ge 1 && $# -le 2 ]] || fail 'Uzyj wifi-clean NR [ADB_ID]'; pc_only; wifi_clean "$1" "${2:-}";;
  phone) [[ $# == 2 ]] || fail 'Uzyj komendy wygenerowanej przez prepare'; install_phone "$1" "$2";;
  help|-h|--help) usage;;
  *) usage >&2; exit 2;;
esac
