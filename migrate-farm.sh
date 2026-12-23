#!/usr/bin/env bash
# Terra Farm Migration v0.2. Single device at a time; no root or data deletion.
set -Eeuo pipefail
umask 077
REPO=https://raw.githubusercontent.com/terrakot2001/verus-arm-installer
PROVISION_URL="$REPO/11ec1bb9884ff5e74806391323adffaa9d8ec39d/provision-phone.sh"
PROVISION_SHA=ab65ac85036226a3cd80e65815f17a442a708c51cefe7524bf73b01c6a797ad8
MINER_URL="$REPO/768becf93f9731badfcef2a038eea8b51bd4d23e/install-android.sh"
MINER_SHA=4a5ff9b85882cf3ae5b641050b0ced3e23a832e86de896fe5036029f1ae920e4
MANAGED_URL="$REPO/a6157e1907c8a7776272e649c5812d0fd69adc4f/migrate-managed.sh"
MANAGED_SHA=ee0122b21222f0fa8b30b4e5b6ebabd2c3727e3ce943c9c2f70ecd8fa9a02cce
FARM_URL="$REPO/31d953417340ed8d07ce5127a13aece343c452c5/farm-access.sh"
FARM_SHA=a4f86ce0e95042d7e9cc2530a803f40dd10ad6ab9203499cf5b25879fd046c52
FARM_WALLET='RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox'
FARM_POOL='stratum+tcp://verus.farm:9999'
BASE="$HOME/verus-android"
BOOT="$HOME/.termux/boot"
fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
valid_worker() { [[ ${1:-} =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer telefonu musi byc 1-20.'; }
valid_wallet() { [[ ${1:-} =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ ]]; }
valid_pool() { [[ ${1:-} =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ ]]; }
phone_only() {
  [[ ${PREFIX:-} == /data/data/com.termux/files/usr && "$HOME" == /data/data/com.termux/files/home ]] || fail 'Uruchom w Termuxie.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
}
pc_only() {
  [[ ${PREFIX:-} != /data/data/com.termux/files/usr ]] || fail 'Uruchom na komputerze.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
}
fetch() {
  local url="$1" sha="$2" dest="$3"
  curl --proto '=https' --tlsv1.2 -fsSL --retry 2 "$url" -o "$dest"
  printf '%s  %s\n' "$sha" "$dest" | sha256sum -c -
  bash -n "$dest"
}
pc_scan() {
  pc_only
  printf 'Sparowane i polaczone urzadzenia:\n'
  adb devices -l
  printf '\nUslugi Wi-Fi ADB (moga jeszcze wymagac parowania):\n'
  adb mdns services
  printf '\nZarejestrowane workery SSH:\n'
  local file
  for file in "$HOME"/.config/verus-farm/targets/*; do
    [[ -f $file && ${file##*/} =~ ^([1-9]|1[0-9]|20)$ ]] || continue
    printf 'Worker %s: %s\n' "${file##*/}" "$(cat "$file")"
  done
}
pc_provision() {
  pc_only
  local action="$1" work; shift
  work=$(mktemp -d)
  trap "rm -rf -- $(printf %q "$work")" EXIT
  fetch "$PROVISION_URL" "$PROVISION_SHA" "$work/provision.sh"
  if [[ $action == prepare ]]; then
    valid_worker "${1:-}"
    [[ ! -f "$HOME/.config/verus-farm/targets/$1" ]] ||
      fail "Worker $1 jest juz zarejestrowany w SSH. Wybierz wolny numer; nie tworze duplikatu."
    # Use the verified preparer's existing device/serial safeguards. Launch
    # applications manually: Samsung may reject generic launcher intents.
    sed -i '/^  shell_ad am start -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -p com.termux/d' "$work/provision.sh"
    bash -n "$work/provision.sh"
    bash "$work/provision.sh" prepare "$@" | sed '/^pkg update -y /s/provision-phone\.sh/migrate-farm.sh/g'
    printf '\nOtworz Termux:Boot raz, potem Termux na WYBRANYM telefonie. Wklej komende MIGRACJI powyzej.\n'
  else
    bash "$work/provision.sh" "$action" "$@"
  fi
}
# Interactive discovery/pairing for Android 11 wireless debugging.
# Never touch adb kill-server or disconnect other phones.
valid_endpoint() {
  local endpoint="$1" ip port
  [[ $endpoint =~ ^192\.168\.0\.([1-9][0-9]{0,2}):([1-9][0-9]{0,4})$ ]] || return 1
  ip=${BASH_REMATCH[1]}; port=${BASH_REMATCH[2]}
  (( 10#$ip <= 254 && 10#$port <= 65535 ))
}
service_serial() {
  [[ $1 =~ ^adb-([A-Za-z0-9]+)-[A-Za-z0-9_-]+$ ]] || return 1
  printf '%s\n' "${BASH_REMATCH[1]}"
}
allowed_candidate() {
  local worker="$1" serial="$2" ip="$3" f saved existing_ip user
  [[ $serial =~ ^[A-Za-z0-9]+$ ]] || return 1
  if [[ $worker == 1 ]]; then
    [[ $serial == R58N32C7V4A ]] || return 1
  else
    [[ $serial != R58N32C7V4A ]] || return 1
  fi
  local base="$HOME/.config/verus-farm"
  if [[ -f "$base/provision-serials/$worker" ]]; then
    [[ $(cat "$base/provision-serials/$worker") == "$serial" ]] || return 1
  fi
  for f in "$base"/provision-serials/*; do
    [[ -f $f && ${f##*/} != "$worker" ]] || continue
    saved=$(cat "$f")
    [[ $serial != "$saved" ]] || return 1
  done
  for f in "$base"/targets/*; do
    [[ -f $f && ${f##*/} != "$worker" ]] || continue
    read -r existing_ip user < "$f" || continue
    [[ $ip != "$existing_ip" ]] || return 1
  done
}
wizard_candidates() {
  local worker="$1" name type ep serial ip table devices row alias
  local -a pairing=() connected=()
  table=$(timeout 8s adb mdns services 2>/dev/null) || return 1
  devices=$(timeout 8s adb devices 2>/dev/null) || return 1
  while read -r name type ep _; do
    valid_endpoint "${ep:-}" || continue
    serial=$(service_serial "${name:-}") || continue
    ip=${ep%:*}
    allowed_candidate "$worker" "$serial" "$ip" || continue
    case "$type" in
      _adb-tls-pairing._tcp|_adb-tls-pairing._tcp.)
        pairing+=("$serial $name $ep PAIR");;
      _adb-tls-connect._tcp|_adb-tls-connect._tcp.)
        alias="$name._adb-tls-connect._tcp"
        if awk -v a="$alias" -v e="$ep" '($1==a || $1==e) && $2=="device" {ok=1} END{exit !ok}' <<< "$devices"; then
          connected+=("$serial $name $ep CONNECTED")
        fi;;
    esac
  done <<< "$table"
  # If a user opened the pairing dialog, prefer this explicit intent.
  if (( ${#pairing[@]} )); then printf '%s\n' "${pairing[@]}" | sort -u
  elif (( ${#connected[@]} )); then printf '%s\n' "${connected[@]}" | sort -u
  fi
}
wizard_link() {
  local sn="$1" expected_ip="$2" name type ep actual alias
  local table deadline=$((SECONDS+45))
  while (( SECONDS < deadline )); do
    table=$(timeout 8s adb mdns services 2>/dev/null || true)
    while read -r name type ep _; do
      [[ $type == _adb-tls-connect._tcp || $type == _adb-tls-connect._tcp. ]] || continue
      valid_endpoint "${ep:-}" || continue
      [[ ${ep%:*} == "$expected_ip" && $(service_serial "$name" || true) == "$sn" ]] || continue
      alias="$name._adb-tls-connect._tcp"
      for actual in "$alias" "$ep"; do
        if [[ $(timeout 4s adb -s "$actual" get-state 2>/dev/null || true) == device ]] &&
           [[ $(timeout 4s adb -s "$actual" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n' || true) == "$sn" ]]; then
          printf '%s\n' "$actual"
          return
        fi
      done
      printf 'Lacze z aktualnym portem %s...\n' "$ep" >&2
      timeout 8s adb connect "$ep" >&2 || true
      if [[ $(timeout 4s adb -s "$ep" get-state 2>/dev/null || true) == device ]] &&
         [[ $(timeout 4s adb -s "$ep" shell getprop ro.serialno 2>/dev/null | tr -d '\r\n' || true) == "$sn" ]]; then
        printf '%s\n' "$ep"
        return
      fi
    done <<< "$table"
    sleep 2
  done
  return 1
}
pc_wizard() {
  pc_only
  local worker="$1" table i selected sn name ep kind answer actual deadline
  local -a rows=()
  valid_worker "$worker"
  [[ ! -f "$HOME/.config/verus-farm/targets/$worker" ]] || fail "Worker $worker jest juz zarejestrowany. Wybierz wolny numer."
  for tool in adb timeout sort awk; do command -v "$tool" >/dev/null || fail "Brakuje $tool."; done
  timeout 10s adb start-server
  printf '\nKROK 1. Telefon %s: ustawienia -> opcje programisty -> debugowanie bezprzewodowe.\n' "$worker"
  printf 'Wlacz Wi-Fi NETIASPOT-Ahn6 i otworz okno "Sparuj urządzenie przy pomocy kodu parowania". Pozostaw je otwarte.\n'
  printf 'Wykrywam niezarejestrowane telefony przez mDNS (ok. 60 s)...\n'
  deadline=$((SECONDS+60))
  while (( SECONDS < deadline )); do
    table=$(wizard_candidates "$worker" || true)
    if [[ -n $table ]]; then mapfile -t rows <<< "$table"; break; fi
    sleep 2
  done
  (( ${#rows[@]} )) || fail 'Nie wykryto nowego telefonu. Sprawdz okno parowania i Wi-Fi, potem uruchom wizard ponownie.'
  printf '\nKROK 2. Wykryte urzadzenia:\n'
  for i in "${!rows[@]}"; do
    read -r sn name ep kind <<< "${rows[i]}"
    printf '  %s) %s  %s  %s\n' "$((i+1))" "$sn" "$ep" "$kind"
  done
  if (( ${#rows[@]} > 1 )); then
    printf 'Wybierz numer pozycji: '; read -r selected </dev/tty || fail 'Anulowano.'
    [[ $selected =~ ^[1-9][0-9]{0,2}$ ]] && (( 10#$selected <= ${#rows[@]} )) || fail 'Niepoprawny wybor.'
    i=$((10#$selected-1))
  else
    i=0
  fi
  read -r sn name ep kind <<< "${rows[i]}"
  printf 'Wybrano worker %s, Samsung %s, %s. Wpisz TAK, aby kontynuowac: ' "$worker" "$sn" "$ep"
  read -r answer </dev/tty || fail 'Anulowano.'
  [[ $answer == TAK ]] || { printf 'Anulowano.\n'; return; }
  allowed_candidate "$worker" "$sn" "${ep%:*}" || fail 'Zmiana przydzialu urzadzen. Nie kontynuuje.'
  if [[ $kind == PAIR ]]; then
    printf '\nKROK 3. Wpisz aktualny szesciocyfrowy kod z telefonu (ADB zapyta o kod).\n'
    # Do not place the pairing code in arguments, files or shell history.
    timeout --foreground 90s adb pair "$ep" </dev/tty ||
      fail 'Nie udalo sie sparowac. Wygeneruj nowy kod na telefonie i uruchom wizard ponownie.'
  else
    printf '\nKROK 3. Telefon juz jest sparowany. Pomijam ponowne parowanie.\n'
  fi
  printf '\nKROK 4. Szukam portu polaczenia ADB i weryfikuje tozsamosc telefonu...\n'
  actual=$(wizard_link "$sn" "${ep%:*}") ||
    fail 'Brak potwierdzonego polaczenia ADB. Sprawdz aktualny port w telefonie; ponow wizard.'
  printf 'Polaczenie potwierdzone: %s (%s).\n' "$actual" "$sn"
  printf '\nKROK 5. Przygotowuje TYLKO worker %s.\n' "$worker"
  pc_provision prepare "$worker" "$actual"
}

managed_version() {
  local count=0 candidate
  VERSION=legacy
  for candidate in 02 03 04; do
    if [[ -f $BASE/.managed-v$candidate && ! -L $BASE/.managed-v$candidate ]]; then
      VERSION="0.${candidate#0}"; (( ++count ))
    fi
  done
  (( count <= 1 )) || fail 'Niejednoznaczne znaczniki wersji Terra.'
  if [[ $VERSION == legacy && ( -e $BASE || -L $BASE || -e "$PREFIX/var/service/verus-android" || -L "$PREFIX/var/service/verus-android" ) ]]; then
    VERSION=unknown
  fi
}
# Lists only direct known process names owned by Termux's own UID.
miner_pids() {
  local name uid
  uid=$(id -u)
  for name in ccminer ccminer-vrsc primo-arm-miner primo cpuminer minerd; do
    pgrep -u "$uid" -x "$name" 2>/dev/null || true
  done | sort -un
}
unknown_miner_names() {
  local processes
  processes=$(ps -u "$(id -u)" -o pid=,comm=) || return 1
  awk 'tolower($2) ~ /ccminer|cpuminer|minerd|primo|verus|miner/ &&
       $2 !~ /^(ccminer|ccminer-vrsc|primo-arm-miner|primo|cpuminer|minerd)$/ {print $1, $2}' <<< "$processes"
}
proc_identity() {
  local p="$1" exe stat tail
  [[ $p =~ ^[0-9]+$ && -r /proc/$p/stat ]] || return 1
  [[ $(stat -c '%u' "/proc/$p") == "$(id -u)" ]] || return 1
  exe=$(readlink "/proc/$p/exe") || return 1
  stat=$(cat "/proc/$p/stat") || return 1
  tail=${stat##*) }
  local -a fields=()
  read -r -a fields <<< "$tail"
  [[ ${#fields[@]} -ge 20 && ${fields[19]} =~ ^[0-9]+$ && ${fields[0]} != Z ]] || return 1
  printf '%s|%s\n' "$exe" "${fields[19]}"
}
# Detect simple ccminer/Primo CLI settings without printing any pool password.
detect_args() {
  local p="$1" i val
  local -a a=()
  OLD_WALLET=; OLD_POOL=; OLD_PASSWORD=unknown
  mapfile -d '' -t a < "/proc/$p/cmdline" || return 1
  for ((i=0;i<${#a[@]};i++)); do
    val=${a[i+1]:-}
    case "${a[i]}" in
      -u|--user) OLD_WALLET=${val%%.*};;
      --user=*) val=${a[i]#*=}; OLD_WALLET=${val%%.*};;
      -o|--url) OLD_POOL=$val;;
      --url=*) OLD_POOL=${a[i]#*=};;
      -p|--pass) if [[ $val == x ]]; then OLD_PASSWORD=x; else OLD_PASSWORD=custom; fi;;
      --pass=*) if [[ ${a[i]#*=} == x ]]; then OLD_PASSWORD=x; else OLD_PASSWORD=custom; fi;;
    esac
  done
  if ! valid_wallet "$OLD_WALLET"; then OLD_WALLET=; fi
  if ! valid_pool "$OLD_POOL"; then OLD_POOL=; fi
}
collect_legacy() {
  BOOT_FILES=(); MINER_SERVICES=(); OTHER_SERVICES=(); RC_HOOKS=()
  local p service name
  shopt -s nullglob dotglob
  for p in "$BOOT"/*; do
    [[ -e $p || -L $p ]] || continue
    if [[ ${p##*/} == verus-farm-ssh && -f "$HOME/.verus-farm-access/managed-v01" ]]; then continue; fi
    BOOT_FILES+=("$p")
  done
  shopt -u dotglob
  for service in "$PREFIX"/var/service/*; do
    [[ -d $service && -r $service/run ]] || continue
    name=${service##*/}
    case "$name" in
      sshd|ssh-agent|verus-farm-ssh) continue;;
    esac
    if [[ $name =~ ^(ccminer|ccminer-vrsc|primo-arm-miner|primo|verus|minerd|cpuminer|verus-miner)([-_].*)?$ ]] ||
       grep -Eiq '(^|[^[:alnum:]_])(ccminer|primo-arm-miner|cpuminer|minerd)([^[:alnum:]_]|$)' "$service/run"; then
      MINER_SERVICES+=("$service")
    else
      OTHER_SERVICES+=("$service")
    fi
  done
  shopt -u nullglob
  for p in "$HOME/.bashrc" "$HOME/.bash_profile" "$HOME/.profile" "$HOME/.zshrc" "$HOME/.config/fish/config.fish"; do
    if [[ -f $p ]] && grep -Eiq 'ccminer|primo-arm-miner|cpuminer|minerd|start[-_]?miner|miner\.sh|start\.sh|verus-android' "$p"; then
      RC_HOOKS+=("$p")
    fi
  done
}
audit_phone() {
  phone_only; managed_version; collect_legacy
  printf 'Rozpoznana instalacja: %s\n' "$VERSION"
  if [[ $VERSION == 0.* ]]; then
    printf 'Ustawienia Terra (bez sekretow):\n'
    grep -E '^(WORKER|WALLET|POOL|THREADS|INITIAL)=' "$BASE/config" || true
  fi
  printf '\nZnane procesy minerow:\n'
  local p identity; local -a pids=()
  if command -v pgrep >/dev/null; then
    mapfile -t pids < <(miner_pids)
    for p in "${pids[@]}"; do
      identity=$(proc_identity "$p" || true)
      printf 'PID %s: %s\n' "$p" "${identity%%|*}"
      if detect_args "$p"; then
        printf '  portfel: %s | pool: %s | haslo: %s\n' "${OLD_WALLET:-nierozpoznany}" "${OLD_POOL:-nierozpoznany}" "$OLD_PASSWORD"
      fi
    done
    (( ${#pids[@]} > 0 )) || echo '(brak)'
  else
    echo '(brak pgrep; migrator zainstaluje procps przed migracja)'
  fi
  printf '\nSkrypty rozruchowe Termux (oprocz zarzadzanego SSH):\n'
  for p in "${BOOT_FILES[@]}"; do printf '  %q\n' "$p"; done
  printf '\nRozpoznane uslugi minerow:\n'
  for p in "${MINER_SERVICES[@]}"; do printf '  %q\n' "$p"; done
  printf '\nPozostale uslugi (pozostana bez zmian):\n'
  for p in "${OTHER_SERVICES[@]}"; do printf '  %q\n' "$p"; done
  printf '\nPotencjalne haki w plikach startowych powloki (wymagaja recznej kontroli):\n'
  for p in "${RC_HOOKS[@]}"; do printf '  %q\n' "$p"; done
}
confirm() {
  local answer
  printf '\nWpisz MIGRUJ, aby zatwierdzic dla TEGO telefonu: '
  read -r answer </dev/tty || fail 'Nie potwierdzono operacji.'
  [[ $answer == MIGRUJ ]] || fail 'Anulowano bez zmiany starego minera.'
}
require_thermal() {
  local dump
  # Never stop an old installation until the new sensor prerequisite succeeds.
  dump=$(timeout 5 /system/bin/dumpsys thermalservice 2>/dev/null) || fail 'Brakuje DUMP; wykonaj prepare na PC.'
  [[ $dump == *'Current temperatures from HAL:'* && $dump == *'mName=AP'* && $dump == *'Thermal Status:'* ]] ||
    fail 'Brak poprawnego odczytu AP. Nie zatrzymuje starej instalacji.'
}
legacy_migrate() {
  local worker="$1" installer="$2" bdir p identity selected_wallet selected_pool reply
  local detected_wallet='' detected_pool='' mixed=0 unknown custom_password=0
  local -a pids=()
  local -A identities=()
  collect_legacy
  unknown=$(unknown_miner_names) || fail 'Nie mozna sprawdzic wszystkich procesow Termuksa.'
  [[ -z $unknown ]] || { printf 'Nierozpoznane procesy: %s\n' "$unknown"; fail 'Najpierw zidentyfikuj nierozpoznane minery/nadzorcow. Nie zmieniam niczego.'; }
  (( ${#RC_HOOKS[@]} == 0 )) || fail 'Znaleziono potencjalny autostart w plikach powloki. Przeslij audit; nie nadpisuje plikow startowych.'
  mapfile -t pids < <(miner_pids)
  for p in "${pids[@]}"; do
    identity=$(proc_identity "$p") || fail "Nie mozna bezpiecznie rozpoznac PID $p."
    identities["$p"]=$identity
    detect_args "$p" || fail "Nie mozna odczytac argumentow PID $p."
    [[ $OLD_PASSWORD != custom ]] || custom_password=1
    if [[ -n $OLD_WALLET ]]; then
      if [[ -n $detected_wallet && $detected_wallet != "$OLD_WALLET" ]]; then mixed=1; fi
      detected_wallet=$OLD_WALLET
    fi
    if [[ -n $OLD_POOL ]]; then
      if [[ -n $detected_pool && $detected_pool != "$OLD_POOL" ]]; then mixed=1; fi
      detected_pool=$OLD_POOL
    fi
  done
  if (( mixed )); then fail 'Rozne portfele lub poole wsrod aktywnych minerow. Najpierw ustal docelowy profil.'; fi
  selected_wallet=${detected_wallet:-$FARM_WALLET}; selected_pool=${detected_pool:-$FARM_POOL}
  printf '\nDocelowy worker: %s.\n' "$worker"
  printf 'Portfel [%s] (Enter zachowuje wykryty lub domyslny): ' "$selected_wallet"
  read -r reply </dev/tty || fail 'Nie podano portfela.'
  [[ -z $reply ]] || selected_wallet=$reply
  printf 'Pool [%s] (Enter zachowuje wykryty lub domyslny): ' "$selected_pool"
  read -r reply </dev/tty || fail 'Nie podano poola.'
  [[ -z $reply ]] || selected_pool=$reply
  valid_wallet "$selected_wallet" && valid_pool "$selected_pool" || fail 'Niepoprawny portfel lub pool.'
  if (( custom_password )) && [[ $selected_pool != "$FARM_POOL" ]]; then
    fail 'Stary miner ma niestandardowe haslo. v0.4 uzywa x; nie przejmuje tego poola bez osobnej konfiguracji.'
  fi
  (( ! custom_password )) || printf 'UWAGA: wykryto niestandardowe stare haslo. Nowy pool farmy uzyje x, stare argumenty zachowam tylko lokalnie.\n'
  printf 'Nowy profil: %s.%s | %s | haslo poola x | adaptacyjne 2-8 watkow.\n' "$selected_wallet" "$worker" "$selected_pool"
  printf 'Wczesniejsze pliki i logi nie beda usuwane. Wszystkie wymienione skrypty boot (takze poboczne) beda przeniesione do kopii; rozpoznane uslugi minera wylaczone.\n'
  printf 'Zakoncze wylacznie rozpoznane procesy: %s. Inne uslugi nie beda zmieniane.\n' "${pids[*]:-brak}"
  confirm
  # Reconfirm nothing changed during the prompt. Abort on unexpected process changes.
  local -a current=()
  mapfile -t current < <(miner_pids)
  [[ "${current[*]}" == "${pids[*]}" ]] || fail 'Lista procesow zmienila sie; ponow audit.'
  for p in "${pids[@]}"; do
    [[ $(proc_identity "$p" || true) == "${identities[$p]}" ]] || fail 'Proces zmienil sie; ponow audit.'
  done
  mkdir -p "$HOME/verus-migration-backups"
  bdir=$(mktemp -d "$HOME/verus-migration-backups/legacy-worker-$worker.XXXXXXXX")
  mkdir -p "$bdir/boot" "$bdir/services" "$bdir/processes"
  printf 'WORKER=%s\nWALLET=%s\nPOOL=%s\n' "$worker" "$selected_wallet" "$selected_pool" > "$bdir/target-profile"
  printf 'Kopia lokalna: %s\n' "$bdir"
  for p in "${pids[@]}"; do
    [[ -r /proc/$p/cmdline ]] || fail "Proces zniknal; kopia $bdir"
    cp "/proc/$p/cmdline" "$bdir/processes/$p.cmdline"
    printf '%s\n' "${identities[$p]}" > "$bdir/processes/$p.identity"
  done
  # Copy all startup entries first, then move them with a no-clobber check.
  for p in "${BOOT_FILES[@]}"; do
    [[ -e $p || -L $p ]] || fail 'Skrypt boot zmienil sie.'
    cp -a -- "$p" "$bdir/boot/${p##*/}"
  done
  for p in "${MINER_SERVICES[@]}"; do
    mkdir -p "$bdir/services/${p##*/}"
    cp -a -- "$p/run" "$bdir/services/${p##*/}/run"
    if [[ -e $p/down ]]; then echo disabled; else echo enabled; fi > "$bdir/services/${p##*/}/previous-state"
  done
  # Preserve an actual copy above; deactivate by rename, never rm original data.
  mkdir -p "$bdir/disabled-boot"
  for p in "${BOOT_FILES[@]}"; do
    mv -Tn -- "$p" "$bdir/disabled-boot/${p##*/}"
    [[ ! -e $p && ! -L $p ]] || fail "Nie przeniesiono $p; kopia $bdir."
  done
  if (( ${#MINER_SERVICES[@]} )); then
    command -v sv >/dev/null || fail "Brak sv; kopia $bdir."
    export SVDIR="$PREFIX/var/service"
    for p in "${MINER_SERVICES[@]}"; do
      touch "$p/down"
      if sv status "$p" >/dev/null 2>&1; then
        sv -w 15 down "$p" || fail "Usluga nie zostala zatrzymana; kopia $bdir."
      fi
    done
  fi
  for p in "${pids[@]}"; do
    identity=$(proc_identity "$p" || true)
    if [[ -z $identity ]]; then
      if [[ -d /proc/$p ]] && kill -0 "$p" 2>/dev/null; then
        [[ $(ps -p "$p" -o stat= 2>/dev/null || true) =~ ^Z ]] ||
          fail "Nie mozna potwierdzic tozsamosci PID $p."
      fi
      continue
    fi
    [[ $identity == "${identities[$p]}" ]] || fail "Zmieniony PID $p; kopia $bdir."
    kill -TERM "$p" || fail "Nie udalo sie zakonczyc PID $p."
  done
  # Do not install if an old watcher relaunches the miner.
  local i
  for ((i=0;i<15;i++)); do
    [[ -z $(miner_pids) ]] && break
    sleep 1
  done
  [[ -z $(miner_pids) ]] || fail "Poprzedni miner nadal dziala lub sam sie wznawia. Kopia $bdir."
  sleep 10
  [[ -z $(miner_pids) ]] || fail "Wykryto ponowny rozruch starego minera. Kopia $bdir."
  unknown=$(unknown_miner_names) || fail "Nie mozna potwierdzic braku innych procesow. Kopia $bdir."
  [[ -z $unknown ]] || fail "Nierozpoznane procesy po zatrzymaniu. Kopia $bdir."
  printf 'Stary miner zatrzymany. Instalacja v0.4. Kopia: %s\n' "$bdir"
  if ! VERUS_WALLET="$selected_wallet" VERUS_POOL="$selected_pool" VERUS_THREADS=8 VERUS_START_THREADS=2 bash "$installer" "$worker"; then
    fail "Nowa instalacja nie zostala potwierdzona. Stare skrypty i logi sa zachowane ($bdir), nie uruchamiaj dwoch minerow."
  fi
}
phone_migrate() {
  phone_only
  local worker="$1" pub="$2" work old_worker
  valid_worker "$worker"
  [[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Uzyj publicznego klucza z PC.'
  managed_version
  [[ $VERSION != unknown ]] || { audit_phone; fail 'Nierozpoznana wersja w katalogu verus-android. Nie nadpisuje; przeslij audit.'; }
  require_thermal
  if ! command -v pgrep >/dev/null || ! command -v curl >/dev/null || ! command -v sha256sum >/dev/null; then
    pkg install -y procps curl ca-certificates coreutils
  fi
  audit_phone
  work=$(mktemp -d)
  trap "rm -rf -- $(printf %q "$work")" EXIT
  if [[ $VERSION == 0.4 ]]; then
    grep -qx "WORKER=$worker" "$BASE/config" || fail 'Istnieje juz v0.4 z innym numerem. Nie zmieniam workera.'
    echo 'Terra v0.4 jest juz skonfigurowana. Nie restartuje minera.'
  elif [[ $VERSION == 0.2 || $VERSION == 0.3 ]]; then
    # Only the known service and boot file must be present in managed mode.
    local p
    for p in "${BOOT_FILES[@]}"; do
      [[ ${p##*/} == 90-verus-android ]] || fail 'Dodatkowy skrypt boot w instalacji Terra. Najpierw skontroluj audit.'
    done
    (( ${#RC_HOOKS[@]} == 0 )) || fail 'Dodatkowy autostart powloki. Najpierw skontroluj audit.'
    old_worker=$(sed -nE 's/^WORKER=([0-9]+)$/\1/p' "$BASE/config")
    [[ $old_worker =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Niepoprawny numer starego workera.'
    fetch "$MANAGED_URL" "$MANAGED_SHA" "$work/migrate-managed.sh"
    printf '\nTerra %s: worker %s -> %s. Zachowuje portfel, pool i logi.\n' "$VERSION" "$old_worker" "$worker"
    [[ $VERSION != 0.2 ]] || printf 'Staly limit starej v0.2 zostanie zastapiony adaptacyjnym limitem 8; start najwyzej 2 watki.\n'
    confirm
    if ! command -v python3 >/dev/null; then pkg install -y python; fi
    bash "$work/migrate-managed.sh" "$worker"
  else
    fetch "$MINER_URL" "$MINER_SHA" "$work/install-android.sh"
    legacy_migrate "$worker" "$work/install-android.sh"
  fi
  # Keep the identical standalone SSH component tested on phones 1 and 2.
  fetch "$FARM_URL" "$FARM_SHA" "$work/farm-access.sh"
  if ! bash "$work/farm-access.sh" phone "$worker" "$pub"; then
    fail 'Miner v0.4 jest gotowy, lecz instalacja SSH nie powiodla sie. Nie restartuj starego minera.'
  fi
  [[ -e "$HOME/farm-access.sh" ]] || cp "$work/farm-access.sh" "$HOME/farm-access.sh"
  "$BASE/ctl" status
  printf '\nMIGRACJA WORKERA %s GOTOWA. Zarejestruj SSH i dopiero potem przejdz do kolejnego telefonu.\n' "$worker"
}
usage() {
  cat <<'HELP'
Terra Farm Migration v0.2
PC:
  bash migrate-farm.sh wizard NR            # wykrycie, kod parowania, polaczenie i przygotowanie
  bash migrate-farm.sh scan                 # ADB/mDNS i lista workera SSH
  bash migrate-farm.sh prepare NR [ADB_ID]  # przygotuj wybrany telefon; generuje komende do Termuksa
  bash migrate-farm.sh cache [ADB_ID]      # tylko gdy brakuje juz skopiowanych APK
  bash migrate-farm.sh wifi-clean NR [ADB_ID] # opcjonalne czyszczenie Wi-Fi z potwierdzeniem
Termux:
  bash migrate-farm.sh audit                # bez zmian
  bash migrate-farm.sh phone NR 'ssh-ed25519 ...' # komende generuje prepare na PC
Nie migruje calej farmy naraz. Nie usuwa danych Termuksa ani starego minera.
Nieznane autostarty i nieznane instalacje wymagaja indywidualnej kontroli.
HELP
}
action=${1:-help}; shift || true
case "$action" in
  wizard) [[ $# == 1 ]] || fail 'Uzyj wizard NR'; pc_wizard "$1";;
  scan) [[ $# == 0 ]] || fail 'Uzyj scan'; pc_scan;;
  prepare|wifi-clean) [[ $# -ge 1 && $# -le 2 ]] || fail "Uzyj $action NR [ADB_ID]"; pc_provision "$action" "$@";;
  cache) [[ $# -le 1 ]] || fail 'Uzyj cache [ADB_ID]'; pc_provision cache "$@";;
  audit) [[ $# == 0 ]] || fail 'Uzyj audit'; audit_phone;;
  phone) [[ $# == 2 ]] || fail 'Uzyj komendy z prepare na PC'; phone_migrate "$1" "$2";;
  help|-h|--help) usage;;
  *) usage >&2; exit 2;;
esac
