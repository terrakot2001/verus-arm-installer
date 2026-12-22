#!/data/data/com.termux/files/usr/bin/bash
# Verus Android installer v0.3 — based on terrakot2001/verus-arm-installer.
# Designed for standard F-Droid Termux, ARM64 Android, without root.
set -Eeuo pipefail

fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
[[ ${PREFIX:-} == /data/data/com.termux/files/usr && ${HOME:-} == /data/data/com.termux/files/home ]] ||
  fail 'Uruchom w aplikacji Termux, nie w adb shell ani na komputerze.'
(( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
if (( $# > 1 )); then fail 'Uzycie: bash install-android.sh [numer 1-20]'; fi
if [[ ${1:-} == --help ]]; then
  printf '%s\n' 'Uzycie: bash install-android.sh [numer 1-20]' 'Domyslnie: adaptacyjne 2-8 watkow, portfel terrakot2001, verus.farm:9999.'
  exit 0
fi
worker=${1:-${VERUS_WORKER:-}}
if [[ -z $worker ]]; then
  printf 'Podaj numer telefonu (1-20): '
  read -r worker </dev/tty || fail 'Nie podano numeru. Uruchom z argumentem 1-20.'
fi
wallet=${VERUS_WALLET:-RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox}
pool=${VERUS_POOL:-stratum+tcp://verus.farm:9999}
available=$(nproc)
default_max=$((available < 8 ? available : 8))
threads=${VERUS_THREADS:-$default_max}
default_initial=2
if [[ $threads == 1 ]]; then default_initial=1; fi
initial=${VERUS_START_THREADS:-$default_initial}

[[ $worker =~ ^([1-9]|1[0-9]|20)$ ]] || fail 'Numer telefonu musi byc od 1 do 20.'
[[ $wallet =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ ]] || fail 'Niepoprawny adres VRSC.'
[[ $pool =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ ]] || fail 'Niepoprawny pool.'
[[ $threads =~ ^[1-8]$ && $initial =~ ^[1-8]$ ]] || fail 'Liczba watkow musi byc od 1 do 8.'
(( initial <= threads && threads <= available )) || fail 'Niepoprawny limit watkow dla tego telefonu.' 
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
# Never install an unguarded miner. The DUMP permission is granted once via ADB.
dump=$(timeout 5 /system/bin/dumpsys thermalservice 2>/dev/null) ||
  fail 'Brak dostepu do thermalservice. Na komputerze: adb shell pm grant com.termux android.permission.DUMP'
[[ $dump == *"Current temperatures from HAL:"* && $dump == *"mName=AP"* && $dump == *"Thermal Status:"* ]] ||
  fail 'Brak odczytu AP. Sprawdz Termux z F-Droid i uprawnienie DUMP.'
base="$HOME/verus-android"
service="$PREFIX/var/service/verus-android"
boot="$HOME/.termux/boot/90-verus-android"
# Re-running a completed installation with the same configuration is safe.
# Do not overwrite any existing or unmanaged files.
if [[ -f $base/.managed-v03 && -x $base/ctl && -f $base/config && -f $service/run && -f $boot ]]; then
  if (
      source "$base/config"
      [[ $WORKER == "$worker" && $WALLET == "$wallet" && $POOL == "$pool" && $THREADS == "$threads" && $INITIAL == "$initial" ]]
  ); then
    printf 'Konfiguracja telefonu %s jest juz zainstalowana. Uruchamiam usluge.\n' "$worker"
    exec "$base/ctl" start
  fi
  fail 'Istnieje konfiguracja o innych ustawieniach. Nie nadpisuje jej automatycznie.'
fi
for p in "$base" "$service" "$boot"; do
  [[ ! -e $p && ! -L $p ]] || fail "Istnieje $p. Nie nadpisuje poprzedniej instalacji."
done
printf 'Telefon: %s | pool: %s | worker: %s | watki start/max: %s/%s\n' "$worker" "$pool" "$worker" "$initial" "$threads"
printf 'Adres wyplat: %s\n' "$wallet"
pkg update -y
pkg install -y curl ca-certificates coreutils procps util-linux termux-services python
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
python_bin=$(command -v python3 || true)
[[ $python_bin == /* && -x $python_bin ]] || fail 'Brak Python 3.' 
umask 077
mkdir -p "$work/app" "$work/service/log"
{
  printf 'WALLET=%q\n' "$wallet"
  printf 'POOL=%q\n' "$pool"
  printf 'WORKER=%q\n' "$worker"
  printf 'THREADS=%q\n' "$threads"
  printf 'INITIAL=%q\n' "$initial"
  printf 'PYTHON=%q\n' "$python_bin"
  printf 'MINER=%q\n' "$miner"
} > "$work/app/config"
cat > "$work/app/mine" <<'MINE'
#!/data/data/com.termux/files/usr/bin/bash
set -Eeuo pipefail
base="$HOME/verus-android"
source "$base/config"
cd "$base"
# flock prevents a test and the supervised miner running simultaneously.
# The thermal controller owns the miner lifecycle. Its lock prevents duplicate guards.
exec flock -n -F "$base/miner.lock" "$PYTHON" "$base/controller.py" --miner "$MINER" --wallet "$WALLET" --pool "$POOL" --worker "$WORKER" --maximum "$THREADS" --initial "$INITIAL" --state "$base/status.json"
MINE
cat > "$work/app/controller.py" <<'PYCONTROLLER'
#!/usr/bin/env python3
"""Terra Android thermal guard for a Samsung A20e, no root."""
import argparse
import ctypes
import json
import math
import os
from pathlib import Path
import re
import signal
import subprocess
import time
import sys
from dataclasses import dataclass

# Conservative experimental settings, not manufacturer's hardware limits.
UP_BELOW = 72.0
DOWN_ABOVE = 75.0
HARD_STOP = 78.0
RESUME_BELOW = 68.0
SAMPLE_SECONDS = 5.0
RAMP_SECONDS = 120.0
REDUCE_SECONDS = 10.0
RESUME_SECONDS = 15.0
START_SECONDS = 5.0

@dataclass(frozen=True)
class Sample:
    temp: float
    global_status: int
    ap_status: int

    @property
    def status(self):
        return max(self.global_status, self.ap_status)

def parse_thermal(text):
    """Use a fresh AP from the current HAL section; never a cached or BAT value."""
    if re.search(r"Permission Denial|Permission denied|IsStatusOverride:\s*true", text, re.I):
        raise ValueError("permission denied or thermal status overridden")
    if not re.search(r"(?m)^\s*HAL Ready:\s*true\s*$", text):
        raise ValueError("thermal HAL not ready")
    status = re.search(r"(?m)^\s*Thermal Status:\s*([0-6])\s*$", text)
    if not status:
        raise ValueError("global thermal status unavailable")
    _, sep, current = text.partition("Current temperatures from HAL:")
    if not sep:
        raise ValueError("fresh temperatures missing")
    current = current.split("Current cooling devices from HAL:", 1)[0]
    values = []
    for line in re.findall(r"Temperature\s*\{([^}]+)\}", current):
        fields = dict(re.findall(r"(mValue|mType|mName|mStatus)\s*=\s*([^,\s]+)", line))
        if fields.get("mName") != "AP" or fields.get("mType") != "0":
            continue
        try:
            temp = float(fields["mValue"])
            ap_status = int(fields["mStatus"])
        except (KeyError, ValueError):
            raise ValueError("invalid AP fields") from None
        if not math.isfinite(temp) or not (0 < temp <= 120) or not (0 <= ap_status <= 6):
            raise ValueError("invalid AP reading")
        values.append((temp, ap_status))
    if not values:
        raise ValueError("AP CPU sensor unavailable")
    return Sample(max(v[0] for v in values), int(status.group(1)), max(v[1] for v in values))

def read_sample():
    p = subprocess.run(
        ["/system/bin/dumpsys", "thermalservice"], capture_output=True,
        text=True, errors="replace", timeout=4, check=False,
    )
    if p.returncode != 0:
        raise ValueError(f"dumpsys returned {p.returncode}")
    return parse_thermal(p.stdout + "\n" + p.stderr)

class Policy:
    """Pure state machine; desired threads are separate from child process state."""
    def __init__(self, maximum, initial):
        if not 1 <= initial <= maximum <= 8:
            raise ValueError("invalid thread limits")
        self.maximum = maximum
        self.initial = initial
        self.threads = 0
        self.cooldown = False
        self.cool_since = None
        self.good_since = None
        self.below_since = None
        self.last_reduce = float("-inf")
        self.prev_temp = None

    def _stop(self, reason):
        self.threads = 0
        self.cooldown = True
        self.cool_since = self.good_since = self.below_since = None
        return reason

    def update(self, sample, now, running=False):
        if sample is None:
            self.prev_temp = None
            return self._stop("SENSOR_LOST")
        temp, status = sample.temp, sample.status
        rapid_rise = self.prev_temp is not None and temp - self.prev_temp > 1.0
        self.prev_temp = temp
        if temp >= HARD_STOP or status >= 2:
            return self._stop("THERMAL_STOP")
        if self.cooldown:
            if temp < RESUME_BELOW and status == 0:
                if self.cool_since is None:
                    self.cool_since = now
                if now - self.cool_since >= RESUME_SECONDS:
                    self.cooldown = False
                    self.cool_since = self.below_since = None
                    self.threads = 1
                    return "RESUME"
            else:
                self.cool_since = None
            return "COOLING"
        if self.threads == 0:
            # At first start, observe two safe readings before starting mining.
            if temp < UP_BELOW and status == 0 and not rapid_rise:
                if self.good_since is None:
                    self.good_since = now
                if now - self.good_since >= START_SECONDS:
                    self.threads = self.initial
                    self.good_since = None
                    return "START"
            else:
                self.good_since = None
            return "WAIT_SAFE"
        if temp > DOWN_ABOVE or status == 1:
            self.below_since = None
            if now - self.last_reduce >= REDUCE_SECONDS:
                self.last_reduce = now
                if self.threads == 1:
                    return self._stop("MINIMUM_TOO_HOT")
                self.threads -= 1
                return "REDUCE"
            return "HOLD_HOT"
        if temp >= UP_BELOW:
            self.below_since = None
            return "HOLD"
        if not running or rapid_rise:
            self.below_since = None
            return "WAIT_STABLE"
        if self.below_since is None:
            self.below_since = now
        if now - self.below_since >= RAMP_SECONDS and self.threads < self.maximum:
            self.threads += 1
            self.below_since = None
            return "INCREASE"
        return "RAMP_WAIT" if self.threads < self.maximum else "MAX_THREADS"

def parent_death_guard(parent_pid):
    # The miner must not survive an unexpectedly killed controller.
    # This runs in the single-threaded pre-exec child, on Linux/Android only.
    libc = ctypes.CDLL(None, use_errno=True)
    prctl = libc.prctl
    prctl.argtypes = [ctypes.c_int, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong, ctypes.c_ulong]
    prctl.restype = ctypes.c_int
    if prctl(1, signal.SIGKILL, 0, 0, 0) != 0:  # PR_SET_PDEATHSIG
        raise OSError(ctypes.get_errno(), "PR_SET_PDEATHSIG")
    if os.getppid() != parent_pid:
        os._exit(125)

class Miner:
    def __init__(self, args):
        self.args = args
        self.proc = None
        self.threads = 0
        self.failures = 0
        self.retry_at = 0.0
        self.launched_at = 0.0

    def reap(self, now):
        if self.proc is None:
            return
        rc = self.proc.poll()
        if rc is None:
            if now - self.launched_at >= 60:
                self.failures = 0
            return
        self.proc = None
        self.threads = 0
        self._failure(now, f"miner exited rc={rc}")

    def _failure(self, now, reason):
        self.failures = min(self.failures + 1, 4)
        delay = min(60, 10 * (2 ** (self.failures - 1)))
        self.retry_at = now + delay
        print(f"[Terra Android] {reason}; retry in {delay}s", flush=True)

    def stop(self):
        proc = self.proc
        self.proc = None
        self.threads = 0
        if proc is None or proc.poll() is not None:
            return
        proc.terminate()
        try:
            proc.wait(timeout=3)
        except subprocess.TimeoutExpired:
            proc.kill()
            proc.wait(timeout=2)

    def apply(self, target, now):
        if target != self.threads:
            self.stop()
        if target <= 0 or self.proc is not None or now < self.retry_at:
            return
        parent = os.getpid()
        cmd = [
            self.args.miner, "-a", "verus", "-o", self.args.pool,
            "-u", f"{self.args.wallet}.{self.args.worker}", "-p", "x",
            "-t", str(target), "-r", "-1", "-R", "10",
        ]
        try:
            self.proc = subprocess.Popen(
                cmd, stdin=subprocess.DEVNULL, close_fds=True,
                preexec_fn=lambda: parent_death_guard(parent),
            )
        except (OSError, subprocess.SubprocessError) as exc:
            self.proc = None
            self._failure(now, f"miner launch failed: {exc}")
            return
        self.threads = target
        self.launched_at = now
        print(f"[Terra Android] worker={self.args.worker}; started {target} threads, PID={self.proc.pid}", flush=True)

def write_status(path, state):
    tmp = path.with_suffix(".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        json.dump(state, f, ensure_ascii=False)
        f.write("\n")
    os.replace(tmp, path)

def run(args):
    # No extra threads are started; preexec_fn is only used in this single-thread process.
    stopping = False
    def on_signal(_signum, _frame):
        nonlocal stopping
        stopping = True
    signal.signal(signal.SIGTERM, on_signal)
    signal.signal(signal.SIGINT, on_signal)
    policy = Policy(args.maximum, args.initial)
    miner = Miner(args)
    path = Path(args.state)
    last_log = float("-inf")
    last_key = None
    try:
        while not stopping:
            start = time.monotonic()
            miner.reap(start)
            sample = None
            error = None
            try:
                sample = read_sample()
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                error = str(exc)
            if stopping:
                break
            now = time.monotonic()
            reason = policy.update(sample, now, running=miner.proc is not None)
            miner.apply(policy.threads, now)
            # If controller dies, PR_SET_PDEATHSIG kills the miner as a second line of defense.
            state = {
                "worker": args.worker, "controller_pid": os.getpid(),
                "updated_at": time.time(),
                "temperature_ap_c": sample.temp if sample else None,
                "thermal_status": sample.status if sample else None,
                "desired_threads": policy.threads, "active_threads": miner.threads,
                "max_threads": args.maximum, "reason": reason,
                "miner_pid": miner.proc.pid if miner.proc else None, "sensor_error": error,
            }
            write_status(path, state)
            key = (reason, policy.threads, miner.threads, error)
            if key != last_key or now - last_log >= 30:
                print("[Terra Android] " + json.dumps(state, ensure_ascii=False), flush=True)
                last_log, last_key = now, key
            time.sleep(max(0.0, SAMPLE_SECONDS - (time.monotonic() - start)))
    finally:
        miner.stop()
        write_status(path, {
            "worker": args.worker, "controller_pid": os.getpid(), "updated_at": time.time(),
            "active_threads": 0, "desired_threads": 0, "max_threads": args.maximum,
            "reason": "CONTROLLER_STOPPED", "miner_pid": None,
        })
        print("[Terra Android] Controller stopped; miner terminated.", flush=True)

def main():
    if sys.argv[1:] == ["--check"]:
        try:
            sample = read_sample()
        except (OSError, ValueError, subprocess.SubprocessError) as exc:
            print(f"Thermal sensor check failed: {exc}", file=sys.stderr)
            return 1
        print(f"AP={sample.temp:.1f} C; thermal status={sample.status}")
        return 0
    parser = argparse.ArgumentParser()
    parser.add_argument("--miner", required=True)
    parser.add_argument("--wallet", required=True)
    parser.add_argument("--pool", required=True)
    parser.add_argument("--worker", required=True)
    parser.add_argument("--maximum", type=int, required=True)
    parser.add_argument("--initial", type=int, required=True)
    parser.add_argument("--state", required=True)
    run(parser.parse_args())

if __name__ == "__main__":
    sys.exit(main())
PYCONTROLLER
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
running_controller() {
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
  expected=$(readlink -f "$PYTHON")
  [[ -z $exe || $exe == "$expected" ]] || return 1
  "$PYTHON" -c 'import json,sys,time; s=json.load(open(sys.argv[1])); sys.exit(0 if s.get("controller_pid")==int(sys.argv[2]) and 0 <= time.time()-s.get("updated_at",0) <= 15 and s.get("reason")!="CONTROLLER_STOPPED" else 1)' "$base/status.json" "$pid" 2>/dev/null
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
    sv -w 15 down "$service" || true
    if ! lock_busy; then termux-wake-unlock || true; fi
    echo 'Nie udalo sie wlaczyc uslugi.' >&2
    return 1
  fi
  # runit first runs a 10 s restart delay. Require an actual thermal controller
  # process holding the lock and publishing fresh status for two consecutive checks.
  for ((i=0;i<40;i++)); do
    if running_controller; then
      sleep 3
      if running_controller; then
        printf 'Kontroler workera %s dziala. Autostart wlaczony; miner ruszy po spelnieniu warunkow termicznych.\n' "$WORKER"
        cat "$base/status.json"
        sv status "$service"
        return 0
      fi
    fi
    sleep 1
  done
  touch "$service/down"
  sv -w 15 down "$service" || true
  if ! lock_busy; then termux-wake-unlock || true; fi
  echo 'Kontroler nie wystartowal stabilnie. Wylaczono autostart.' >&2
  [[ ! -f $log ]] || tail -n 25 "$log" >&2
  return 1
}
stop() {
  touch "$service/down"
  if sv -w 15 down "$service"; then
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
    printf 'Worker: %s | Maks. watki: %s | Pool: %s\n' "$WORKER" "$THREADS" "$POOL"
    if [[ -e $service/down ]]; then echo 'Autostart: OFF'; else echo 'Autostart: ON'; fi
    sv status "$service"
    if [[ -f $base/status.json ]]; then "$PYTHON" -m json.tool "$base/status.json"; else echo "Brak raportu kontrolera."; fi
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
touch "$work/app/.managed-v03"
chmod 700 "$work/app/mine" "$work/app/ctl" "$work/service/run" "$work/boot"
bash -n "$work/app/mine"
bash -n "$work/app/ctl"
sh -n "$work/service/run"
sh -n "$work/boot"
"$python_bin" -m py_compile "$work/app/controller.py"
"$python_bin" "$work/app/controller.py" --check || fail 'Nie mozna potwierdzic czujnika AP.'
mkdir -p "$PREFIX/var/service" "$HOME/.termux/boot"
# Initial installation only: never replace an existing configuration.
mv -Tn "$work/app" "$base"
[[ ! -e $work/app ]] || fail 'Katalog instalacji pojawil sie podczas instalacji.'
mv -Tn "$work/service" "$service"
[[ ! -e $work/service ]] || fail 'Usluga pojawila sie podczas instalacji.'
mv -Tn "$work/boot" "$boot"
[[ ! -e $work/boot ]] || fail 'Skrypt boot pojawil sie podczas instalacji.'
printf '\nZainstalowano worker %s. Uruchamiam kontroler termiczny i autostart...\n' "$worker"
printf '%s\n' 'Profil: <72 C zwiekszaj po 120 s; 72-75 C utrzymuj; >75 C zmniejszaj; >=78 C STOP. Wznowienie <68 C. Brak odczytu = STOP.'
"$base/ctl" start
printf '\n%s\n' 'Gotowe. Upewnij sie, ze Termux:Boot zostal otwarty raz i nie jest usypiany przez Androida.'
printf '%s\n' 'Status: ~/verus-android/ctl status' 'Log: ~/verus-android/ctl log' 'Stop: ~/verus-android/ctl stop' 'Start: ~/verus-android/ctl start'
