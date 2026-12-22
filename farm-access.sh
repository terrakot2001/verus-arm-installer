#!/usr/bin/env bash
# Terra Farm Access v0.1 — separate SSH management module for Verus Android.
set -Eeuo pipefail
umask 077
URL='https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/main/farm-access.sh'
PORT=8022
LAN='192.168.0.0/24'
PHONE_DIR="$HOME/.verus-farm-access"
PC_DIR="$HOME/.config/verus-farm"
fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
valid_worker() { [[ ${1:-} =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer telefonu musi byc 1-20.'; }
label() { printf 'A20E-%02d' "$1"; }
valid_ip() { [[ ${1:-} =~ ^192\.168\.0\.([1-9][0-9]{0,2})$ ]] && (( 10#${BASH_REMATCH[1]} <= 254 )); }
valid_login() { [[ ${1:-} =~ ^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$ ]]; }
phone_only() {
  [[ ${PREFIX:-} == /data/data/com.termux/files/usr && "$HOME" == /data/data/com.termux/files/home ]] || fail 'Wykonaj w Termuxie na telefonie.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
}
pc_only() {
  [[ ${PREFIX:-} != /data/data/com.termux/files/usr ]] || fail 'Wykonaj na komputerze.'
  (( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
}
pc_prepare() {
  pc_only
  for x in ssh ssh-keygen timeout; do command -v "$x" >/dev/null || fail "Brakuje $x."; done
  mkdir -p "$PC_DIR/targets"
  chmod 700 "$PC_DIR" "$PC_DIR/targets"
  touch "$PC_DIR/known_hosts"
  chmod 600 "$PC_DIR/known_hosts"
}
setup_pc() {
  valid_worker "$1"; pc_prepare
  local key="$PC_DIR/id_ed25519" pub
  if [[ ! -e $key && ! -e $key.pub ]]; then
    ssh-keygen -t ed25519 -f "$key" -C verus-farm-controller
  fi
  [[ -f $key && -f $key.pub ]] || fail 'Brakuje klucza prywatnego lub publicznego. Nie nadpisuje.'
  chmod 600 "$key"
  pub=$(awk 'NR==1 {print $1" "$2}' "$key.pub")
  [[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Niepoprawny klucz publiczny.'
  ssh-keygen -l -f "$key.pub" >/dev/null || fail 'Niepoprawny klucz publiczny.'
  printf '\nTelefon %s: skopiuj CALA ponizsza linie do Termuksa:\n\n' "$(label "$1")"
  printf "curl -fsSL '%s' -o farm-access.sh && bash farm-access.sh phone %s '%s'\n\n" "$URL" "$1" "$pub"
  printf 'Klucz prywatny zostaje tylko na PC: %s\n' "$key"
  printf 'Jesli chronisz klucz haslem, dodaj go do ssh-agent: ssh-add %q\n' "$key"
}
phone_start() {
  local service="$PREFIX/var/service/verus-farm-ssh"
  [[ -f $PHONE_DIR/managed-v01 && -x $service/run ]] || fail 'Brak zarzadzanej uslugi SSH.'
  export SVDIR="$PREFIX/var/service" LOGDIR="$PREFIX/var/log"
  # This is deliberately separate from the miner (no ctl start/stop calls).
  . "$PREFIX/etc/profile.d/start-services.sh"
  local i expected live
  for ((i=0;i<20;i++)); do
    if sv status "$service" >/dev/null 2>&1; then break; fi
    sleep 1
  done
  (( i < 20 )) || fail 'Nadzorca runit nie odpowiada.'
  "$PREFIX/bin/sshd" -t -f "$PHONE_DIR/sshd_config" || fail 'Niepoprawne ustawienia sshd.'
  touch "$service/down"
  sv-enable verus-farm-ssh || { touch "$service/down"; fail 'Nie udalo sie wlaczyc SSH.'; }
  expected=$(awk '{print $1" "$2}' "$PHONE_DIR/host_ed25519.pub")
  for ((i=0;i<20;i++)); do
    if sv status "$service" | grep -q '^run:'; then
      live=$(ssh-keyscan -T 2 -t ed25519 -p "$PORT" 127.0.0.1 2>/dev/null | awk '$2=="ssh-ed25519" {print $2" "$3}' || true)
      if [[ $live == "$expected" ]]; then
        sv status "$service"
        printf 'Worker: %s | login: %s | port: %s\n' "$(cat "$PHONE_DIR/worker")" "$(whoami)" "$PORT"
        printf 'Odcisk klucza HOSTA (porownaj na PC):\n'
        ssh-keygen -lf "$PHONE_DIR/host_ed25519.pub"
        printf 'Na PC: bash farm-access.sh register %s ADRES_IP %s\n' "$(cat "$PHONE_DIR/worker")" "$(whoami)"
        return
      fi
    fi
    sleep 1
  done
  touch "$service/down"
  sv -w 10 down "$service" || true
  fail 'SSH nie dziala stabilnie. Sprawdz log var/log/sv/verus-farm-ssh/current.'
}
install_phone() {
  phone_only; local worker="$1" pub="$2" keyline login service boot work
  valid_worker "$worker"
  [[ $pub =~ ^ssh-ed25519\ [A-Za-z0-9+/]+={0,2}$ ]] || fail 'Oczekiwano jednego klucza publicznego Ed25519 z PC.'
  [[ -f "$HOME/verus-android/config" && -x "$HOME/verus-android/ctl" ]] || fail 'Zainstaluj najpierw minera Android.'
  grep -qx "WORKER=$worker" "$HOME/verus-android/config" || fail 'Numer nie zgadza sie z konfiguracja minera.'
  service="$PREFIX/var/service/verus-farm-ssh"
  boot="$HOME/.termux/boot/verus-farm-ssh"
  keyline="from=\"$LAN\",no-port-forwarding,no-agent-forwarding,no-X11-forwarding $pub"
  if [[ -f $PHONE_DIR/managed-v01 ]]; then
    [[ $(cat "$PHONE_DIR/worker") == "$worker" && $(cat "$PHONE_DIR/authorized_keys") == "$keyline" ]] || fail 'Istnieje konfiguracja innego workera lub klucza. Nie nadpisuje.'
    [[ -x $boot ]] || fail 'Brakuje skryptu boot.'
    phone_start; return
  fi
  for x in "$PHONE_DIR" "$service" "$boot"; do
    [[ ! -e $x && ! -L $x ]] || fail "Nieznany istniejacy plik $x. Nie nadpisuje."
  done
  # The installed miner already provides termux-services.
  command -v sv >/dev/null || fail 'Brakuje termux-services.'
  if ! command -v sshd >/dev/null; then pkg install -y openssh; fi
  if pgrep -x sshd >/dev/null 2>&1; then fail 'Dziala juz inny sshd. Nie uruchamiam drugiego.'; fi
  if [[ -d "$PREFIX/var/service/sshd" && ! -e "$PREFIX/var/service/sshd/down" ]]; then fail 'Inna usluga sshd ma wlaczony autostart.'; fi
  login=$(whoami); valid_login "$login" || fail 'Niepoprawny login Termux.'
  work=$(mktemp -d)
  trap "rm -rf -- $(printf %q "$work")" EXIT
  mkdir -p "$work/app" "$work/service/log"
  printf '%s\n' "$pub" > "$work/pub"
  ssh-keygen -lf "$work/pub" >/dev/null || fail 'Niepoprawny klucz publiczny.'
  printf '%s\n' "$keyline" > "$work/app/authorized_keys"
  printf '%s\n' "$worker" > "$work/app/worker"
  ssh-keygen -q -t ed25519 -N '' -f "$work/app/host_ed25519" -C "$(label "$worker")"
  cat > "$work/app/sshd_config" <<EOF
Port $PORT
AddressFamily inet
ListenAddress 0.0.0.0
HostKey $PHONE_DIR/host_ed25519
PidFile $PHONE_DIR/sshd.pid
AuthorizedKeysFile $PHONE_DIR/authorized_keys
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
AllowUsers $login
StrictModes yes
PermitTTY yes
AllowTcpForwarding no
AllowAgentForwarding no
X11Forwarding no
PermitTunnel no
PermitUserEnvironment no
MaxAuthTries 3
MaxSessions 4
LogLevel VERBOSE
EOF
  # Validate staged configuration and host keys before activation.
  sed "s|$PHONE_DIR/|$work/app/|g" "$work/app/sshd_config" > "$work/test.conf"
  "$PREFIX/bin/sshd" -t -f "$work/test.conf" || fail 'Serwer SSH odrzucil konfiguracje.'
  cat > "$work/service/run" <<'RUN'
#!/data/data/com.termux/files/usr/bin/sh
exec 2>&1
sleep 1
exec "$PREFIX/bin/sshd" -D -e -f "$HOME/.verus-farm-access/sshd_config"
RUN
  ln -s "$PREFIX/share/termux-services/svlogger" "$work/service/log/run"
  touch "$work/service/down"
  cat > "$work/boot" <<'BOOT'
#!/data/data/com.termux/files/usr/bin/sh
[ -e "$PREFIX/var/service/verus-farm-ssh/down" ] && exit 0
termux-wake-lock || true
. "$PREFIX/etc/profile.d/start-services.sh"
BOOT
  touch "$work/app/managed-v01"
  chmod 700 "$work/service/run" "$work/boot"
  mkdir -p "$HOME/.termux/boot"
  mv -Tn "$work/app" "$PHONE_DIR"
  [[ ! -e "$work/app" ]] || fail 'Konflikt katalogu konfiguracji.'
  mv -Tn "$work/service" "$service"
  [[ ! -e "$work/service" ]] || fail 'Konflikt katalogu uslugi.'
  mv -Tn "$work/boot" "$boot"
  [[ ! -e "$work/boot" ]] || fail 'Konflikt skryptu boot.'
  phone_start
  printf '\nGotowe. Otworz Termux:Boot raz i sprawdz optymalizacje baterii.\n'
}
phone_stop() {
  phone_only
  [[ -f "$PHONE_DIR/managed-v01" ]] || fail 'Nie znaleziono modulu.'
  export SVDIR="$PREFIX/var/service"
  local service="$SVDIR/verus-farm-ssh"
  touch "$service/down"
  sv -w 15 down "$service"
  echo 'SSH wylaczone. Miner pozostaje bez zmian.'
}
ssh_base() {
  local worker="$1" ip="$2" login="$3" checking="$4"; shift 4
  local batch=yes
  [[ $checking != ask ]] || batch=no
  ssh -F /dev/null -p "$PORT" -i "$PC_DIR/id_ed25519" \
    -o IdentitiesOnly=yes -o PreferredAuthentications=publickey -o PasswordAuthentication=no \
    -o BatchMode="$batch" -o StrictHostKeyChecking="$checking" \
    -o UserKnownHostsFile="$PC_DIR/known_hosts" -o GlobalKnownHostsFile=/dev/null \
    -o "HostKeyAlias=$(label "$worker")" -o HostKeyAlgorithms=ssh-ed25519 -o UpdateHostKeys=no \
    -o ConnectTimeout=5 -o ConnectionAttempts=1 -o ServerAliveInterval=5 -o ServerAliveCountMax=2 \
    "$login@$ip" "$@"
}
register_pc() {
  local worker="$1" ip="$2" login="$3" actual
  valid_worker "$worker"; valid_ip "$ip" || fail 'Adres musi byc w 192.168.0.0/24.'; valid_login "$login" || fail 'Niepoprawny login.'
  pc_prepare
  [[ -f "$PC_DIR/id_ed25519" ]] || fail 'Najpierw wykonaj setup.'
  printf 'Porownaj odcisk SHA256 klucza z odciskiem wydrukowanym na telefonie.\n' >&2
  actual=$(ssh_base "$worker" "$ip" "$login" ask 'cat "$HOME/.verus-farm-access/worker"') || fail 'Nie udalo sie polaczyc. Sprawdz LAN, klucz i adres.'
  [[ $actual == "$worker" ]] || fail "Polaczenie z innym workerem (oczekiwano $worker)."
  printf '%s %s\n' "$ip" "$login" > "$PC_DIR/targets/$worker"
  printf '%s zarejestrowany: %s@%s\n' "$(label "$worker")" "$login" "$ip"
}
load_target() {
  valid_worker "$1"
  [[ -f "$PC_DIR/targets/$1" ]] || fail "Nie zarejestrowano telefonu $1."
  read -r IP LOGIN EXTRA < "$PC_DIR/targets/$1"
  valid_ip "$IP" && valid_login "$LOGIN" && [[ -z "$EXTRA" ]] || fail 'Niepoprawny zapis telefonu.'
}
remote_cmd() {
  local action="$1" worker="$2" limit=30
  load_target "$worker"
  case "$action" in start|restart|stop) limit=90;; esac
  # Use a fixed remote command, never execute a user-supplied shell string.
  # The check prevents sending commands to a misconfigured worker.
  local prefix='export PREFIX=/data/data/com.termux/files/usr; export PATH="$PREFIX/bin:$PATH"; '
  local check='[ "$(cat "$HOME/.verus-farm-access/worker")" = '"$worker"' ] || exit 75; '
  if [[ $action == log || $action == shell ]]; then
    if [[ $action == log ]]; then
      ssh_base "$worker" "$IP" "$LOGIN" yes "$prefix$check"'exec "$HOME/verus-android/ctl" log'
    else
      ssh_base "$worker" "$IP" "$LOGIN" yes
    fi
  else
    # Bound the remote command; ConnectTimeout/ServerAlive bound network faults.
    ssh_base "$worker" "$IP" "$LOGIN" yes "$prefix$check"'exec timeout '"$limit"' "$HOME/verus-android/ctl" '"$action"
  fi
}
list_pc() {
  pc_prepare
  local i
  for i in {1..20}; do
    [[ -f "$PC_DIR/targets/$i" ]] || continue
    load_target "$i"
    printf '%-8s %-16s %s\n' "$(label "$i")" "$IP" "$LOGIN"
  done
}
all_pc() {
  local action="$1" i p jobs=0 failed=0 tmp
  tmp=$(mktemp -d)
  local -a nums=() pids=()
  # At most five simultaneous connections, deterministic output order.
  for i in {1..20}; do
    [[ -f "$PC_DIR/targets/$i" ]] || continue
    nums+=("$i")
    (remote_cmd "$action" "$i" > "$tmp/$i" 2>&1) & pids+=("$!")
    (( ++jobs ))
    if (( jobs == 5 )); then
      for p in "${pids[@]}"; do wait "$p" || failed=1; done
      pids=(); jobs=0
    fi
  done
  for p in "${pids[@]}"; do wait "$p" || failed=1; done
  if (( ${#nums[@]} == 0 )); then rm -rf "$tmp"; fail 'Brak zarejestrowanych telefonow.'; fi
  for i in "${nums[@]}"; do printf '\n===== %s =====\n' "$(label "$i")"; cat "$tmp/$i"; done
  rm -rf "$tmp"
  return "$failed"
}
screen_pc() {
  local worker="$1" endpoint
  load_target "$worker"
  command -v adb >/dev/null && command -v scrcpy >/dev/null || fail 'Brakuje adb lub scrcpy.'
  endpoint=$(adb mdns services | awk -v ip="$IP" '$2=="_adb-tls-connect._tcp" && index($3,ip":")==1 {print $3}' | sort -u)
  [[ $endpoint =~ ^192\.168\.0\.[0-9]+:[0-9]+$ ]] || fail 'Nie znaleziono jednego portu ADB. Wlacz debugowanie Wi-Fi; SSH dziala niezaleznie.'
  timeout 12s adb connect "$endpoint" || fail 'Brak polaczenia ADB.'
  [[ $(timeout 8s adb -s "$endpoint" get-state) == device ]] || fail 'ADB nie jest gotowy.'
  exec scrcpy -s "$endpoint" --window-title="$(label "$worker")" --max-fps=15
}
usage() {
  cat <<'HELP'
Terra Farm Access v0.1
PC:
  bash farm-access.sh setup NR                  # generuje klucz i komende do Termuksa
  bash farm-access.sh register NR IP LOGIN     # dodaje telefon; porownaj odcisk hosta
  bash farm-access.sh list
  bash farm-access.sh status NR|all
  bash farm-access.sh report NR|all
  bash farm-access.sh start|stop|restart NR    # stop wylacza autostart minera
  bash farm-access.sh log NR                   # Ctrl+C konczy podglad
  bash farm-access.sh shell NR                  # terminal SSH
  bash farm-access.sh screen NR                 # scrcpy gdy ADB Wi-Fi jest wlaczone
Telefon:
  bash farm-access.sh phone NR 'ssh-ed25519 KLUCZ' # uzyj komendy z setup na PC
  bash farm-access.sh phone-start
  bash farm-access.sh phone-stop                # wylacza tylko SSH
LAN: 192.168.0.0/24, port SSH 8022, tylko klucz; nie przekierowuj portu na internet.
HELP
}
action=${1:-help}; shift || true
case "$action" in
  setup) [[ $# == 1 ]] || fail 'Uzyj setup NR'; setup_pc "$1";;
  phone) [[ $# == 2 ]] || fail 'Uzyj komendy z setup NR na PC'; install_phone "$1" "$2";;
  phone-start) [[ $# == 0 ]] || fail 'Nie podawaj argumentow'; phone_only; phone_start;;
  phone-stop) [[ $# == 0 ]] || fail 'Nie podawaj argumentow'; phone_stop;;
  register) [[ $# == 3 ]] || fail 'Uzyj register NR IP LOGIN'; register_pc "$@";;
  list) [[ $# == 0 ]] || fail 'Nie podawaj argumentow'; list_pc;;
  status|report) [[ $# == 1 ]] || fail 'Podaj NR lub all'; pc_prepare; if [[ $1 == all ]]; then all_pc "$action"; else remote_cmd "$action" "$1"; fi;;
  start|stop|restart|log|shell) [[ $# == 1 ]] || fail 'Podaj jeden numer'; pc_prepare; remote_cmd "$action" "$1";;
  screen) [[ $# == 1 ]] || fail 'Podaj jeden numer'; pc_prepare; screen_pc "$1";;
  help|-h|--help) usage;;
  *) usage >&2; exit 2;;
esac
