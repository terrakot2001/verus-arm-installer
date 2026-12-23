#!/data/data/com.termux/files/usr/bin/bash
# Verus Android v0.4 managed migration (v0.2/v0.3) — based on terrakot2001/verus-arm-installer.
# Designed for standard F-Droid Termux, ARM64 Android, without root.
set -Eeuo pipefail

fail() { printf 'BLAD: %s\n' "$*" >&2; exit 1; }
[[ ${PREFIX:-} == /data/data/com.termux/files/usr && ${HOME:-} == /data/data/com.termux/files/home ]] ||
  fail 'Uruchom w aplikacji Termux, nie w adb shell ani na komputerze.'
(( EUID != 0 )) || fail 'Nie uruchamiaj jako root.'
if (( $# > 1 )); then fail 'Uzycie: bash install-android.sh [numer 1-20]'; fi
if [[ ${1:-} == --help ]]; then
  printf '%s\n' 'Uzycie: bash install-android.sh [numer 1-20]' 'Domyslnie: adaptacyjne 2-8 watkow, portfel terrakot2001, verus.farm:9999. Automatyczna aktualizacja v0.3.'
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
# Try the sensor a few times before touching the configured service.
valid_dump=0
for attempt in 1 2 3; do
  dump=$(timeout 5 /system/bin/dumpsys thermalservice 2>/dev/null || true)
  if [[ $dump == *"Current temperatures from HAL:"* && $dump == *"mName=AP"* && $dump == *"Thermal Status:"* ]]; then
    valid_dump=1
    break
  fi
  sleep 1
done
(( valid_dump )) ||
  fail 'Brak odczytu AP. Sprawdz Termux F-Droid i adb shell pm grant com.termux android.permission.DUMP.'
base="$HOME/verus-android"
service="$PREFIX/var/service/verus-android"
boot="$HOME/.termux/boot/90-verus-android"
# Migration-only variant: retain the known runit service and its log history.
upgrade=1
previous_version=
for candidate in 02 03; do
  if [[ -f $base/.managed-v$candidate ]]; then
    [[ -z $previous_version ]] || fail 'Niejednoznaczna poprzednia instalacja.'
    previous_version="0.${candidate#0}"
  fi
done
[[ -n $previous_version && ! -e $base/.managed-v04 ]] || fail 'Ta wersja migratora obsluguje tylko Terra v0.2/v0.3.'
[[ -d $base && ! -L $base && -f $base/config && -x $base/ctl && -f $service/run && -f $boot ]] ||
  fail 'Niekompletna poprzednia instalacja. Nie nadpisuje.'
# Both versions have byte-for-byte identical service/run and boot semantics.
[[ $previous_version != 0.3 || -f $base/controller.py ]] || fail 'Brak starego kontrolera.'
source "$base/config"
old_worker=$WORKER
wallet=$WALLET; pool=$POOL
[[ $wallet =~ ^R[1-9A-HJ-NP-Za-km-z]{33}$ && $pool =~ ^stratum\+tcp://[A-Za-z0-9.-]+:[0-9]+$ && $THREADS =~ ^[1-8]$ ]] ||
  fail 'Niepoprawna konfiguracja poprzedniej wersji.'
if [[ $previous_version == 0.2 ]]; then
  # The old fixed thread count becomes the lower initial workload; the new
  # maximum is explicitly confirmed by the migration wrapper.
  threads=${MIGRATION_MAX_THREADS:-8}
  initial=2
  (( THREADS < initial )) && initial=$THREADS
  [[ $threads =~ ^[1-8]$ ]] || fail 'Niepoprawny limit migracji.'
  (( threads < initial )) && initial=$threads
  python_bin=$(command -v python3 || true)
else
  threads=$THREADS; initial=$INITIAL
  python_bin=$PYTHON
fi
[[ $initial =~ ^[1-8]$ && $threads =~ ^[1-8]$ ]] ||
  fail 'Niepoprawna konfiguracja watkow.'
(( initial <= threads && threads <= available )) || fail 'Niepoprawny limit watkow dla tego telefonu.'
miner=$MINER
[[ $miner == /* && -x $miner && $python_bin == /* && -x $python_bin ]] ||
  fail 'Brak poprzedniego minera lub Pythona.'
printf 'Migracja Terra v%s, worker %s -> %s; zachowuje portfel, pool i logi.\n' "$previous_version" "$old_worker" "$worker"
printf 'Telefon: %s | pool: %s | worker: %s | watki start/max: %s/%s\n' "$worker" "$pool" "$worker" "$initial" "$threads"
printf 'Adres wyplat: %s\n' "$wallet"
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
if (( ! upgrade )); then
  pkg update -y
  pkg install -y curl ca-certificates coreutils procps util-linux termux-services python
  for name in ccminer primo-arm-miner primo; do
    if pgrep -x "$name" >/dev/null 2>&1; then
      fail "Dziala juz $name. Zatrzymaj poprzedni miner przed instalacja."
    fi
  done
  curl --proto '=https' --tlsv1.2 -fsSL https://primolab.dev/install.sh -o "$work/primo.sh"
  sh -n "$work/primo.sh"
  sh "$work/primo.sh"
  export PATH="$PREFIX/bin:$HOME/.local/bin:$HOME/bin:$PATH"
  miner=$(command -v primo-arm-miner || command -v primo || true)
  python_bin=$(command -v python3 || true)
fi
[[ $miner == /* && -x $miner ]] || fail 'Nie znaleziono pliku wykonywalnego Primo.'
version_output=$("$miner" -V 2>&1) || fail 'Nie mozna wykonac Primo. Sprawdz ABI i biblioteki.'
printf '%s\n' "$version_output"
[[ $version_output =~ ([0-9]+\.[0-9]+\.[0-9]+) ]] || fail 'Nie rozpoznano wersji.'
dpkg --compare-versions "${BASH_REMATCH[1]}" ge 1.1.1 || fail 'Primo 1.1.1 lub nowszy jest wymagany.'
[[ -x $PREFIX/share/termux-services/svlogger ]] || fail 'Brak loggera termux-services.'
command -v flock >/dev/null || fail 'Brak flock.'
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
"""Terra Android v0.4 thermal guard for a Samsung A20e, no root."""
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
TIMEOUT_WINDOW = 7200.0
LAST_SAFE_MAX_AGE = 10.0
RELEASE = "0.4"

@dataclass(frozen=True)
class Sample:
    temp: float
    global_status: int
    ap_status: int
    battery: float | None = None
    real_battery: float | None = None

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
    battery = None
    real_battery = None
    for line in re.findall(r"Temperature\s*\{([^}]+)\}", current):
        fields = dict(re.findall(r"(mValue|mType|mName|mStatus)\s*=\s*([^,\s]+)", line))
        name = fields.get("mName")
        if fields.get("mType") == "2" and name in ("BAT", "REALBAT"):
            try:
                batt = float(fields["mValue"])
                if math.isfinite(batt) and -20 < batt <= 100:
                    if name == "BAT":
                        battery = batt
                    else:
                        real_battery = batt
            except (KeyError, ValueError):
                pass
        if name != "AP" or fields.get("mType") != "0":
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
    return Sample(max(v[0] for v in values), int(status.group(1)), max(v[1] for v in values), battery, real_battery)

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
        self.effective_maximum = maximum
        self.timeout_count = 0
        self.sensor_errors = 0
        self.timeout_at_eight = []
        self.cap_reason = "CONFIGURED"
        self.last_valid = None
        self.last_valid_at = None
        self.resume_target = 1
        self.initial = initial
        self.threads = 0
        self.cooldown = False
        self.cool_since = None
        self.good_since = None
        self.below_since = None
        self.last_reduce = float("-inf")
        self.prev_temp = None

    def _stop(self, reason, resume_target=1):
        self.resume_target = max(1, min(resume_target, self.effective_maximum))
        self.threads = 0
        self.cooldown = True
        self.cool_since = self.good_since = self.below_since = None
        return reason

    def update(self, sample, now, running=False, sensor_timeout=False):
        if sample is None:
            self.sensor_errors += 1
            self.prev_temp = None
            resume_target = 1
            if sensor_timeout:
                self.timeout_count += 1
                # A20e test: all 13 timeouts occurred at eight threads.
                # Two timeouts at eight within 2 h enable a session-local cap.
                if running and self.threads == 8:
                    self.timeout_at_eight = [
                        t for t in self.timeout_at_eight if now - t <= TIMEOUT_WINDOW
                    ] + [now]
                    if len(self.timeout_at_eight) >= 2:
                        self.effective_maximum = min(self.effective_maximum, 7)
                        self.cap_reason = "REPEATED_TIMEOUT_AT_8"
                # Only one isolated timeout after a recent genuinely cool reading
                # can use fast recovery. Missing/invalid readings still STOP.
                if (
                    running and self.threads > 1 and self.last_valid is not None
                    and self.last_valid_at is not None
                    and 0 <= now - self.last_valid_at <= LAST_SAFE_MAX_AGE
                    and self.last_valid.temp < RESUME_BELOW
                    and self.last_valid.status == 0
                ):
                    resume_target = max(1, min(self.threads - 1, self.effective_maximum))
            # A second failed reading during recovery cancels fast recovery.
            self.last_valid = None
            self.last_valid_at = None
            return self._stop("SENSOR_TIMEOUT" if sensor_timeout else "SENSOR_LOST", resume_target)
        temp, status = sample.temp, sample.status
        self.last_valid, self.last_valid_at = sample, now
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
                    self.threads = min(self.resume_target, self.effective_maximum)
                    return "RECOVER_SENSOR" if self.threads > 1 else "RESUME"
            else:
                self.cool_since = None
            return "COOLING"
        if self.threads == 0:
            # At first start, observe two safe readings before starting mining.
            if temp < UP_BELOW and status == 0 and not rapid_rise:
                if self.good_since is None:
                    self.good_since = now
                if now - self.good_since >= START_SECONDS:
                    self.threads = min(self.initial, self.effective_maximum)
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
        if now - self.below_since >= RAMP_SECONDS and self.threads < self.effective_maximum:
            self.threads += 1
            self.below_since = None
            return "INCREASE"
        return "RAMP_WAIT" if self.threads < self.effective_maximum else "MAX_THREADS"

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
        self.starts = 0
        self.unexpected_exits = 0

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
        self.unexpected_exits += 1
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
        self.starts += 1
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
            sensor_timeout = False
            try:
                sample = read_sample()
            except subprocess.TimeoutExpired as exc:
                sensor_timeout = True
                error = str(exc)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                error = str(exc)
            if stopping:
                break
            now = time.monotonic()
            reason = policy.update(sample, now, running=miner.proc is not None, sensor_timeout=sensor_timeout)
            miner.apply(policy.threads, now)
            # If controller dies, PR_SET_PDEATHSIG kills the miner as a second line of defense.
            state = {
                "release": RELEASE, "worker": args.worker, "controller_pid": os.getpid(),
                "updated_at": time.time(),
                "temperature_ap_c": sample.temp if sample else None,
                "temperature_bat_c": sample.battery if sample else None,
                "temperature_realbat_c": sample.real_battery if sample else None,
                "thermal_status": sample.status if sample else None,
                "desired_threads": policy.threads, "active_threads": miner.threads,
                "max_threads": args.maximum, "effective_max_threads": policy.effective_maximum,
                "cap_reason": policy.cap_reason, "reason": reason,
                "sensor_timeouts": policy.timeout_count, "sensor_errors": policy.sensor_errors,
                "miner_starts": miner.starts, "unexpected_miner_exits": miner.unexpected_exits,
                "miner_pid": miner.proc.pid if miner.proc else None, "sensor_error": error,
            }
            write_status(path, state)
            key = (reason, policy.threads, miner.threads, policy.effective_maximum, policy.sensor_errors, miner.starts, error)
            if key != last_key or now - last_log >= 30:
                print("[Terra Android] " + json.dumps(state, ensure_ascii=False), flush=True)
                last_log, last_key = now, key
            time.sleep(max(0.0, SAMPLE_SECONDS - (time.monotonic() - start)))
    finally:
        miner.stop()
        write_status(path, {
            "release": RELEASE, "worker": args.worker, "controller_pid": os.getpid(), "updated_at": time.time(),
            "active_threads": 0, "desired_threads": 0, "max_threads": args.maximum,
            "reason": "CONTROLLER_STOPPED", "miner_pid": None,
            "effective_max_threads": policy.effective_maximum,
            "sensor_timeouts": policy.timeout_count, "sensor_errors": policy.sensor_errors,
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
cat > "$work/app/report.py" <<'PYREPORT'
"""Summarize retained runit logs from Terra Android v0.4 (local only)."""
import collections
import datetime
import json
from pathlib import Path
import re
import statistics
import sys

def timestamp(line):
    m = re.match(r"(\d{4}-\d{2}-\d{2}_\d{2}:\d{2}:\d{2}(?:\.\d+)?)", line)
    if not m:
        return None
    try:
        return datetime.datetime.fromisoformat(m[1].replace("_", "T")).replace(
            tzinfo=datetime.timezone.utc).timestamp()
    except ValueError:
        return None

def main(directory):
    paths = sorted(p for p in directory.iterdir() if p.is_file() and re.fullmatch(r"@[0-9a-f]{24}\.[su]", p.name))
    if (directory / "current").is_file():
        paths.append(directory / "current")
    states, hashes = [], []
    accepted = rejected = dev = starts = timeouts = 0
    start_at = end_at = None
    active_release = None
    for path in paths:
        with path.open(encoding="utf-8", errors="replace") as f:
            for raw in f:
                line = re.sub(r"\x1b\[[0-9;]*m", "", raw)
                t = timestamp(line)
                if t is None:
                    continue
                state = None
                if "[Terra Android] {" in line:
                    try:
                        state = json.loads(line.split("[Terra Android] ", 1)[1])
                    except (ValueError, IndexError):
                        pass
                if state is not None:
                    active_release = state.get("release")
                if state and active_release == "0.4":
                    if start_at is None:
                        start_at = t
                    states.append((t, state))
                    timeouts += state.get("reason") == "SENSOR_TIMEOUT"
                if start_at is None or active_release != "0.4":
                    continue
                end_at = t
                m = re.search(r"Total: (\d+(?:\.\d+)?) ([kMGT]?H)/s", line)
                if m:
                    v = float(m[1]) * {"H": 1e-6, "kH": 1e-3, "MH": 1, "GH": 1e3, "TH": 1e6}[m[2]]
                    hashes.append(v)
                accepted += bool(re.search(r"\bAccepted share \d+/", line))
                rejected += bool(re.search(r"\bRejected share\b", line))
                dev += "Accepted dev-fee share" in line
                starts += bool(re.search(r"\[Terra Android\] worker=.*; started \d+ threads", line))
    if start_at is None or end_at is None:
        print("Brak zapisanych raportow v0.4.")
        return 0
    duration = max(0, end_at - start_at)
    print(f"Terra Android v0.4 | zachowane logi: {duration / 3600:.2f} h")
    print(f"Udzialy zaakceptowane: {accepted}; odrzucone (zdarzenia): {rejected}; dev-fee: {dev}")
    print(f"Starty minera: {starts}; timeouty czujnika: {timeouts}")
    if hashes:
        print(f"Hashrate (srednia z {len(hashes)} odczytow): {statistics.mean(hashes):.3f} MH/s; max: {max(hashes):.3f} MH/s")
    for field, name in (("temperature_ap_c", "AP"), ("temperature_bat_c", "BAT"), ("temperature_realbat_c", "REALBAT")):
        values = [s[field] for _, s in states if isinstance(s.get(field), (int, float))]
        if values:
            print(f"{name}: srednia z zapisow {statistics.mean(values):.1f} C; min/max {min(values):.1f}/{max(values):.1f} C")
    times = collections.Counter()
    for i, (t, state) in enumerate(states):
        end = states[i+1][0] if i+1 < len(states) else end_at
        # Never infer activity over a long gap (e.g. phone off).
        dt = max(0, min(40, end - t))
        times[state.get("active_threads", 0)] += dt
    total = sum(times.values())
    if total:
        print("Przyblizony czas wedlug zapisanych stanow:")
        for threads, seconds in sorted(times.items()):
            print(f"  {threads} watkow: {seconds/60:.1f} min ({seconds/total*100:.1f}%)")
    if states:
        print(f"Ostatni limit watkow: {states[-1][1].get('effective_max_threads', 'brak danych')}")
    print("Raport dotyczy tylko logow nadal zachowanych przez logger; nie jest pomiarem poola.")
    return 0

if __name__ == "__main__":
    sys.exit(main(Path(sys.argv[1])))
PYREPORT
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
  "$PYTHON" -c 'import json,sys,time; s=json.load(open(sys.argv[1])); sys.exit(0 if s.get("controller_pid")==int(sys.argv[2]) and 0 <= time.time()-s.get("updated_at",0) <= 15 and s.get("release")=="0.4" and s.get("reason")!="CONTROLLER_STOPPED" else 1)' "$base/status.json" "$pid" 2>/dev/null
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
    printf 'Terra Android v0.4 | Worker: %s | Maks. watki: %s | Pool: %s\n' "$WORKER" "$THREADS" "$POOL"
    if [[ -e $service/down ]]; then echo 'Autostart: OFF'; else echo 'Autostart: ON'; fi
    sv status "$service"
    if [[ -f $base/status.json ]]; then "$PYTHON" -m json.tool "$base/status.json"; else echo "Brak raportu kontrolera."; fi
    ;;
  log) exec tail -n 30 -F "$log" ;;
  report) exec "$PYTHON" "$base/report.py" "$LOGDIR/sv/verus-android" ;;
  *) echo 'Uzycie: ctl start|stop|restart|status|log|report' >&2; exit 2 ;;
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
touch "$work/app/.managed-v04"
chmod 700 "$work/app/mine" "$work/app/ctl" "$work/service/run" "$work/boot"
bash -n "$work/app/mine"
bash -n "$work/app/ctl"
sh -n "$work/service/run"
sh -n "$work/boot"
"$python_bin" -m py_compile "$work/app/controller.py" "$work/app/report.py"
sensor_ok=0
for attempt in 1 2 3; do
  if "$python_bin" "$work/app/controller.py" --check; then sensor_ok=1; break; fi
  sleep 1
done
(( sensor_ok )) || fail 'Nie mozna potwierdzic czujnika AP.' 
if (( upgrade )); then
  # The service and boot script are unchanged. Keep runit and its log history.
  # Move the old application directory only after a verified clean stop.
  backup_root="$HOME/verus-android-backups"
  mkdir -p "$backup_root"
  chmod 700 "$backup_root"
  backup=$(mktemp -d "$backup_root/v$previous_version.XXXXXXXX")
  printf 'Kopia poprzedniej instalacji: %s\n' "$backup"
  timeout 30s "$base/ctl" stop || fail 'Nie potwierdzono zatrzymania starej uslugi; nie aktualizuje.'
  flock -n "$base/miner.lock" true ||
    fail 'Stary kontroler nadal ma blokade; nie aktualizuje.'
  for name in ccminer primo-arm-miner primo; do
    if pgrep -x "$name" >/dev/null 2>&1; then
      fail "Miner $name nadal dziala; nie aktualizuje."
    fi
  done
  [[ -e $service/down ]] || fail 'Stara usluga nie jest wylaczona.'
  mv -T "$base" "$backup" || fail 'Nie udalo sie zachowac starej instalacji.'
  if ! mv -Tn "$work/app" "$base" || [[ -e $work/app ]]; then
    if [[ ! -e $base && ! -L $base ]]; then
      mv -Tn "$backup" "$base" || true
    fi
    fail "Nie udalo sie wdrozyc v0.4. Kopia poprzedniej wersji: $backup; usluga pozostaje wylaczona."
  fi
  if ! "$base/ctl" start; then
    # Roll back only after we have confirmed the new guard is stopped.
    if "$base/ctl" stop && flock -n "$base/miner.lock" true; then
      failed=$(mktemp -d "$backup_root/failed-v0.4.XXXXXXXX")
      if mv -T "$base" "$failed" && mv -Tn "$backup" "$base" && [[ ! -e $backup ]]; then
        fail "Wdrozenie v0.4 nie powiodlo sie; poprzednia wersja przywrocona, ale zatrzymana. Diagnostyka: $failed"
      fi
    fi
    fail "Nie potwierdzono aktualizacji. Kopia poprzednich plikow: $backup. Nie uruchamiaj drugiego minera."
  fi
  printf 'Aktualizacja zakonczona. Poprzednie pliki: %s\n' "$backup"
else
  mkdir -p "$PREFIX/var/service" "$HOME/.termux/boot"
  # Initial installation only: never replace an existing configuration.
  mv -Tn "$work/app" "$base"
  [[ ! -e $work/app ]] || fail 'Katalog instalacji pojawil sie podczas instalacji.'
  mv -Tn "$work/service" "$service"
  [[ ! -e $work/service ]] || fail 'Usluga pojawila sie podczas instalacji.'
  mv -Tn "$work/boot" "$boot"
  [[ ! -e $work/boot ]] || fail 'Skrypt boot pojawil sie podczas instalacji.'
  printf '\nZainstalowano worker %s. Uruchamiam kontroler termiczny i autostart...\n' "$worker"
  "$base/ctl" start
fi
printf '%s\n' 'Profil v0.4: <72 C zwiekszaj po 120 s; 72-75 C utrzymuj; >75 C zmniejszaj; >=78 C STOP. Wznowienie <68 C. Brak odczytu = STOP.'
printf '%s\n' 'Po izolowanym timeout: mozliwe szybsze wznowienie. Powtarzajace sie timeouty na 8 watkach: limit 7 do restartu kontrolera.'
printf '%s\n' 'Gotowe. Upewnij sie, ze Termux:Boot zostal otwarty raz i nie jest usypiany przez Androida.'
printf '%s\n' 'Status: ~/verus-android/ctl status' 'Log: ~/verus-android/ctl log' 'Raport: ~/verus-android/ctl report' 'Stop: ~/verus-android/ctl stop' 'Start: ~/verus-android/ctl start'
