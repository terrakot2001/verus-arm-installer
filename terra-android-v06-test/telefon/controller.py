#!/usr/bin/env python3
"""Terra Android 0.6 / Android 13 adaptive sensor profile; no root."""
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
import uuid
from dataclasses import dataclass

# Conservative experimental settings, not manufacturer's hardware limits.
UP_BELOW = 72.0
DOWN_ABOVE = 72.0
HARD_STOP = 75.0
RESUME_BELOW = 68.0
SAMPLE_SECONDS = 5.0
RAMP_SECONDS = 120.0
REDUCE_SECONDS = 10.0
RESUME_SECONDS = 15.0
START_SECONDS = 5.0
TIMEOUT_WINDOW = 7200.0
LAST_SAFE_MAX_AGE = 10.0
RELEASE = "0.6"

@dataclass(frozen=True)
class Sample:
    temp: float
    global_status: int
    ap_status: int
    battery: float | None = None
    real_battery: float | None = None
    cpu0: float | None = None
    cpu1: float | None = None
    powered: bool = False
    battery_good: bool = False
    battery_level: int = 0
    cpu_sensors: tuple = ()
    battery_source: str = "TERMUX_API"

    @property
    def status(self):
        return max(self.global_status, self.ap_status)

# Numeric Android TemperatureType.CPU is 0. Names are vendor-specific.
# Never infer CPU from GPU/SKIN/battery, raw sysfs or cache.
def _one(pattern, text, label):
    values = re.findall(pattern, text, re.M)
    if len(values) != 1:
        raise ValueError(f"{label} missing or ambiguous")
    return values[0]

def parse_hal(text):
    if re.search(r"Permission Denial|Permission denied|SecurityException", text, re.I):
        raise ValueError("thermal permission denied")
    if _one(r"^\s*IsStatusOverride:\s*(true|false)\s*$", text, "thermal override") != "false":
        raise ValueError("thermal override active")
    if _one(r"^\s*HAL Ready:\s*(true|false)\s*$", text, "HAL readiness") != "true":
        raise ValueError("thermal HAL not ready")
    status = int(_one(r"^\s*Thermal Status:\s*([0-6])\s*$", text, "thermal status"))
    if text.count("Current temperatures from HAL:") != 1:
        raise ValueError("live HAL section absent or ambiguous")
    current = text.split("Current temperatures from HAL:", 1)[1]
    current = current.split("Current cooling devices from HAL:", 1)[0].split("Temperature static thresholds from HAL:", 1)[0]
    values = {}
    records = re.findall(r"Temperature\s*\{([^}]+)\}", current)
    if not records or len(records) > 256 or len(re.findall(r"Temperature\s*\{", current)) != len(records):
        raise ValueError("incomplete or excessive HAL records")
    for line in records:
        pairs = re.findall(r"(mValue|mType|mName|mStatus)\s*=\s*([^,}]+)", line)
        fields = {k:v.strip() for k,v in pairs}
        if len(pairs) != len(fields) or "mType" not in fields:
            raise ValueError("ambiguous HAL record type")
        if fields["mType"] not in ("0", "CPU"):
            continue
        name = fields.get("mName", "")
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:/ -]{0,79}", name) or name in values:
            raise ValueError("invalid or duplicate CPU HAL name")
        try:
            temp, state = float(fields["mValue"]), int(fields["mStatus"])
        except (KeyError, ValueError):
            raise ValueError("invalid CPU HAL fields") from None
        if not math.isfinite(temp) or not 5 <= temp <= 120 or not 0 <= state <= 6:
            raise ValueError("invalid CPU HAL reading")
        values[name] = (temp, state)
    if not 1 <= len(values) <= 64:
        raise ValueError("no supported live CPU HAL sensors")
    return values, status

def parse_thermal(text):
    values, status = parse_hal(text)
    return (max(v[0] for v in values.values()), status, max(v[1] for v in values.values()),
            values.get("CPU0",(None,None))[0], values.get("CPU1",(None,None))[0])

def percent(level, scale):
    if type(level) is not int or type(scale) is not int or not 0 < scale <= 100000 or not 0 <= level <= scale:
        raise ValueError("invalid battery level/scale")
    return level*100//scale

def parse_battery(text):
    p = json.loads(text)
    if not isinstance(p, dict):
        raise ValueError("bad battery response")
    temp = p.get("temperature")
    level = p.get("percentage")
    if level is not None and (type(level) is not int or not 0 <= level <= 100):
        raise ValueError("invalid battery percentage")
    if "level" in p or "scale" in p:
        derived = percent(p.get("level"), p.get("scale"))
        if level is None:
            level = derived
        elif type(level) is not int or abs(level-derived)>2:
            raise ValueError("contradictory battery capacity")
        else:
            level = min(level, derived)
    if type(temp) not in (int,float) or not math.isfinite(temp) or not 0 <= temp <= 70:
        raise ValueError("invalid battery temperature")
    if type(level) is not int or not 0 <= level <= 100:
        raise ValueError("invalid battery percentage")
    present, health, power = p.get("present"), p.get("health"), p.get("plugged")
    if type(present) is not bool or not isinstance(health, str) or not isinstance(power, str):
        raise ValueError("missing battery power/health")
    power = power.upper()
    if power not in ("UNPLUGGED", "PLUGGED_AC", "PLUGGED_USB", "PLUGGED_WIRELESS", "PLUGGED_DOCK"):
        raise ValueError("unknown power state")
    return float(temp), present and health.upper() == "GOOD", power != "UNPLUGGED", level

def parse_battery_dump(text):
    if re.search(r"Permission Denial|Permission denied|SecurityException|UPDATES STOPPED|USE_FAKE_BATTERY:\s*true|simulation|simulated", text, re.I):
        raise ValueError("battery permission denied or simulated state")
    if "Current Battery Service state:" not in text:
        raise ValueError("battery service unavailable")
    # Read only the explicit BatteryService fields; never vendor backup data.
    core=text.split("Current Battery Service state:",1)[1]
    core=re.split(r"(?m)^[ \t]*technology:",core,maxsplit=1)[0]
    fields={}
    keys={"AC powered","USB powered","Wireless powered","Dock powered","present","health","level","scale","temperature"}
    for k,v in re.findall(r"^[ \t]*([^:\r\n]+):[ \t]*([^\r\n]+)$",core,re.M):
        k=k.strip()
        if k not in keys:
            continue
        if k in fields:
            raise ValueError("ambiguous battery service field")
        fields[k]=v.strip()
    required=keys-{"Dock powered"}
    if not required <= fields.keys():
        raise ValueError("missing battery service fields")
    flags=[fields[k] for k in ("AC powered","USB powered","Wireless powered","Dock powered") if k in fields]
    if any(v not in ("true","false") for v in flags+[fields["present"]]):
        raise ValueError("invalid battery flags")
    try:
        # AOSP BatteryService temperature is in tenths of degrees C.
        t=int(fields["temperature"])/10
        health=int(fields["health"])
        level=percent(int(fields["level"]),int(fields["scale"]))
    except (ValueError,TypeError):
        raise ValueError("invalid battery service readings") from None
    if not 0 <= t <= 70 or not 1 <= health <= 7:
        raise ValueError("invalid battery service readings")
    return t, fields["present"]=="true" and health==2, "true" in flags, level

def command(*args):
    p=subprocess.run(list(args),capture_output=True,text=True,errors="replace",timeout=4,check=True)
    return p.stdout, p.stderr

def fingerprint():
    value=command("/system/bin/getprop","ro.build.fingerprint")[0].strip()
    if not value or len(value)>512 or "\n" in value:
        raise ValueError("firmware fingerprint unavailable")
    return value

def read_battery(source):
    if source=="DUMPSYS_BATTERY":
        out,err=command("/system/bin/dumpsys","battery")
        return parse_battery_dump(out+"\n"+err)
    if source=="TERMUX_API":
        out,err=command("termux-battery-status")
        if re.search(r"Permission Denial|Permission denied|SecurityException",err,re.I):
            raise ValueError("battery permission denied")
        return parse_battery(out)
    raise ValueError("unknown battery source")

def read_sample(profile=None):
    # No automatic fallback while mining: stick to the selected source.
    source=profile["battery_source"] if profile else "TERMUX_API"
    bat,good,powered,level=read_battery(source)
    out,err=command("/system/bin/dumpsys","thermalservice")
    values,status=parse_hal(out+"\n"+err)
    if profile and sorted(values)!=profile["cpu_names"]:
        raise ValueError("CPU inventory changed; stop and recheck firmware")
    return Sample(max(v[0] for v in values.values()),status,max(v[1] for v in values.values()),
                  bat,None,values.get("CPU0",(None,None))[0],values.get("CPU1",(None,None))[0],
                  powered,good,level,tuple(sorted((k,v[0]) for k,v in values.items())),source)

def thermal_source(sample):
    return "HAL_CPU0_CPU1" if {k for k,_ in sample.cpu_sensors}=={"CPU0","CPU1"} else "HAL_CPU_TYPED"

def probe_profile():
    # Prefer native read-only battery service: its dump identifies simulation.
    # An inaccessible/missing native service permits testing Termux API; malformed
    # or explicitly simulated native telemetry does not allow a fallback.
    fp=fingerprint()
    try:
        out,err=command("/system/bin/dumpsys","battery")
    except subprocess.CalledProcessError as exc:
        out,err=exc.stdout or "",exc.stderr or ""
    except OSError:
        out,err="",""
    joined=out+"\n"+err
    if re.search(r"UPDATES STOPPED|USE_FAKE_BATTERY:\s*true|simulation|simulated",joined,re.I):
        raise ValueError("simulated battery telemetry")
    if "Current Battery Service state:" in joined and not re.search(r"Permission Denial|Permission denied|SecurityException",joined,re.I):
        parse_battery_dump(joined)
        source="DUMPSYS_BATTERY"
    else:
        source="TERMUX_API"
        read_battery(source)
    # First sample without expected sensor names, then two more with exact inventory.
    out,err=command("/system/bin/dumpsys","thermalservice")
    values,_=parse_hal(out+"\n"+err)
    profile={"schema":1,"firmware":fp,"battery_source":source,"cpu_names":sorted(values)}
    samples=[]
    for i in range(3):
        if i: time.sleep(2)
        samples.append(read_sample(profile))
    return profile,samples

def load_profile(path):
    p=json.loads(Path(path).read_text(encoding="utf-8"))
    if not isinstance(p,dict) or p.get("schema")!=1 or p.get("firmware")!=fingerprint():
        raise ValueError("firmware changed or profile invalid; run a new probe, do not arm")
    if p.get("battery_source") not in ("DUMPSYS_BATTERY","TERMUX_API"):
        raise ValueError("invalid battery source")
    names=p.get("cpu_names")
    if (not isinstance(names,list) or not 1<=len(names)<=64 or
        any(not isinstance(n,str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:/ -]{0,79}",n) for n in names)
        or names!=sorted(set(names))):
        raise ValueError("invalid CPU inventory")
    return p

def safe_to_start(sample):
    return bool(sample and sample.battery_good and sample.powered and sample.battery_level >= 30
                and sample.battery is not None and 10 <= sample.battery < 40
                and sample.temp < UP_BELOW and sample.status == 0)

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

    def update(self, sample, now, running=False, sensor_timeout=False, armed=True):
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
        if not sample.battery_good or not sample.powered or sample.battery_level < 30:
            return self._stop("POWER_NOT_READY")
        if sample.battery is None or sample.battery < 10 or sample.battery >= 42:
            return self._stop("BAT_LIMIT")
        if temp >= HARD_STOP or status >= 2:
            return self._stop("THERMAL_STOP")
        if not armed:
            self.threads = 0
            self.cooldown = False
            self.cool_since = self.good_since = self.below_since = None
            self.resume_target = 1
            return "OBSERVE_ONLY"
        if self.cooldown:
            if temp < RESUME_BELOW and status == 0 and sample.battery < 40:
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
            if temp < UP_BELOW and status == 0 and sample.battery < 40 and not rapid_rise:
                if self.good_since is None:
                    self.good_since = now
                if now - self.good_since >= START_SECONDS:
                    self.threads = min(self.initial, self.effective_maximum)
                    self.good_since = None
                    return "START"
            else:
                self.good_since = None
            return "WAIT_SAFE"
        if temp >= DOWN_ABOVE or status == 1 or sample.battery >= 40:
            self.below_since = None
            if now - self.last_reduce >= REDUCE_SECONDS:
                self.last_reduce = now
                if self.threads == 1:
                    return self._stop("MINIMUM_TOO_HOT")
                self.threads -= 1
                return "REDUCE"
            return "HOLD_HOT"
        if temp >= UP_BELOW or sample.battery >= 40:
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

def armed_for_session(path, session_id):
    """Old markers (including empty v0.6 markers) never arm a new process."""
    try:
        return path.read_text(encoding="ascii").strip() == session_id
    except (OSError, UnicodeError):
        return False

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
    good_samples = 0
    armed_file = path.parent / "armed"
    session_id = uuid.uuid4().hex
    profile_path = getattr(args,"profile",None)
    profile=None
    profile_error=None
    if profile_path is not None:
        try: profile=load_profile(profile_path)
        except (OSError,ValueError,TypeError,subprocess.SubprocessError) as exc: profile_error=str(exc)
    try:
        while not stopping:
            start = time.monotonic()
            miner.reap(start)
            sample = None
            error = None
            sensor_timeout = False
            try:
                if profile_error: raise ValueError(profile_error)
                sample = read_sample(profile)
            except subprocess.TimeoutExpired as exc:
                sensor_timeout = True
                error = str(exc)
            except (OSError, ValueError, subprocess.SubprocessError) as exc:
                error = str(exc)
            if stopping:
                break
            now = time.monotonic()
            good_samples = min(3, good_samples + 1) if safe_to_start(sample) else 0
            armed = armed_for_session(armed_file, session_id)
            if armed and (sample is None or not sample.battery_good or not sample.powered or sample.battery_level < 30):
                # Experimental ROM: require renewed consent after losing vital telemetry/power.
                armed_file.unlink(missing_ok=True)
                armed=False
            reason = policy.update(sample, now, running=miner.proc is not None,
                                   sensor_timeout=sensor_timeout, armed=armed)
            # If disarmed, error paths also cannot launch. Re-check marker just before launch.
            miner.apply(policy.threads if armed and armed_for_session(armed_file, session_id) else 0, now)
            # If controller dies, PR_SET_PDEATHSIG kills the miner as a second line of defense.
            state = {
                "release": RELEASE, "worker": args.worker, "controller_pid": os.getpid(),
                "updated_at": time.time(),
                "temperature_ap_c": None,
                "temperature_cpu_c": sample.temp if sample else None,
                "temperature_source": thermal_source(sample) if sample else None,
                "cpu_sensors": dict(sample.cpu_sensors) if sample else {},
                "battery_source": sample.battery_source if sample else (profile or {}).get("battery_source"),
                "installer_revision": "android13-r3",
                "temperature_cpu0_c": sample.cpu0 if sample else None,
                "temperature_cpu1_c": sample.cpu1 if sample else None,
                "temperature_bat_c": sample.battery if sample else None,
                "temperature_realbat_c": None,
                "powered": sample.powered if sample else None,
                "battery_good": sample.battery_good if sample else None,
                "battery_level": sample.battery_level if sample else None,
                "armed": armed, "session_id": session_id, "good_samples": good_samples,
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
            "armed": False, "session_id": session_id,
            "reason": "CONTROLLER_STOPPED", "miner_pid": None,
            "effective_max_threads": policy.effective_maximum,
            "sensor_timeouts": policy.timeout_count, "sensor_errors": policy.sensor_errors,
        })
        print("[Terra Android] Controller stopped; miner terminated.", flush=True)

def main():
    if sys.argv[1:] == ["--check"] or (len(sys.argv)==3 and sys.argv[1] in ("--probe","--check-profile")):
        try:
            if len(sys.argv)==3 and sys.argv[1]=="--check-profile":
                profile=load_profile(sys.argv[2]); samples=[read_sample(profile)]
            else:
                profile,samples=probe_profile()
            for sample in samples:
                print(json.dumps({"firmware":profile["firmware"],"cpu_sensors":dict(sample.cpu_sensors),
                    "cpu_max_c":sample.temp,"thermal_status":sample.status,"battery_c":sample.battery,
                    "battery_source":sample.battery_source,"powered":sample.powered,
                    "battery_good":sample.battery_good,"battery_level":sample.battery_level},ensure_ascii=False))
            if len(sys.argv)==3 and sys.argv[1]=="--probe":
                # create new only; never overwrite existing profile
                with open(sys.argv[2],"x",encoding="utf-8") as f: json.dump(profile,f,indent=2)
            return 0
        except (OSError,ValueError,TypeError,subprocess.SubprocessError) as exc:
            print(f"Sensor probe failed: {exc}",file=sys.stderr)
            return 1
    parser = argparse.ArgumentParser()
    parser.add_argument("--miner", required=True)
    parser.add_argument("--wallet", required=True)
    parser.add_argument("--pool", required=True)
    parser.add_argument("--worker", required=True)
    parser.add_argument("--maximum", type=int, required=True)
    parser.add_argument("--initial", type=int, required=True)
    parser.add_argument("--state", required=True)
    parser.add_argument("--profile", required=True)
    args=parser.parse_args()
    if not 1 <= args.initial <= args.maximum <= 2:
        parser.error("Android13-r2 pilot requires 1..2 threads")
    run(args)

if __name__ == "__main__":
    sys.exit(main())
