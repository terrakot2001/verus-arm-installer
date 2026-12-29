#!/usr/bin/env python3
"""Terra Farm Panel v0.5 — read-only viewer for Terra Android v0.4 and v0.6."""
import argparse
import concurrent.futures
import copy
import http.server
import ipaddress
import json
import math
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import threading
import time
import webbrowser

VERSION = "0.5"
ROOT = Path(__file__).resolve().parent
STALE_SECONDS = 90
FUTURE_SECONDS = 60
MAX_CONNECTIONS = 5
MAX_OUTPUT = 128 * 1024
STATUS_FIELDS = (
    "release", "worker", "controller_pid", "updated_at", "temperature_ap_c",
    "temperature_cpu_c", "temperature_cpu0_c", "temperature_cpu1_c", "temperature_source",
    "temperature_bat_c", "temperature_realbat_c", "thermal_status", "desired_threads",
    "active_threads", "max_threads", "effective_max_threads", "cap_reason", "reason",
    "sensor_timeouts", "sensor_errors", "miner_starts", "unexpected_miner_exits",
    "miner_pid", "sensor_error",
)
TEMP_FIELDS = {"temperature_ap_c", "temperature_cpu_c", "temperature_cpu0_c", "temperature_cpu1_c", "temperature_bat_c", "temperature_realbat_c"}
NUM_FIELDS = {"controller_pid", "thermal_status", "desired_threads", "active_threads",
              "max_threads", "effective_max_threads", "sensor_timeouts", "sensor_errors",
              "miner_starts", "unexpected_miner_exits", "miner_pid"}
# These are attention markers for viewing, not new thermal-control thresholds.
AP_ATTENTION = 73
BAT_ATTENTION = 42

def finite(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)

def safe_text(value, limit=500):
    return str(value or "")[:limit]

def blank(worker):
    return dict(worker=worker, label=f"A20E-{worker:02d}", tier=(worker-1)//7+1,
                registered=False, ip=None, status="empty", message="Niezarejestrowany",
                connected=False, checked_at=None, fresh=False, state=None, autostart=None,
                service=None, uptime=None, report=None, history=[])

def read_targets(directory):
    """Same target registry as farm-access v0.1. No discovery, no writes."""
    result = {}
    for worker in range(1, 21):
        path = directory / str(worker)
        if not path.exists():
            continue
        try:
            if path.stat().st_size > 4096:
                raise ValueError("za duży plik")
            ip, login = path.read_text(encoding="utf-8").split()
            addr = ipaddress.IPv4Address(ip)
            if addr not in ipaddress.IPv4Network("192.168.0.0/24") or int(addr) & 255 in (0,255):
                raise ValueError("adres poza siecią farmy 192.168.0.0/24")
            if not re.fullmatch(r"[a-zA-Z0-9_][a-zA-Z0-9_.-]*", login):
                raise ValueError("nieprawidłowy login")
            result[worker] = {"ip": ip, "login": login}
        except (OSError, UnicodeError, ValueError) as exc:
            result[worker] = {"ip": None, "error": safe_text(exc)}
    return result

def run_script(script, action, worker, timeout=40):
    """Call only the already-installed CLI; never accept arbitrary remote commands."""
    if action not in ("status", "report") or type(worker) is not int or not 1 <= worker <= 20:
        raise ValueError("Unsupported action")
    try:
        # Own process group, so a hung bash/ssh does not leave a child behind.
        proc = subprocess.Popen(["bash", str(script), action, str(worker)],
                                cwd=script.parent, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                start_new_session=True)
    except OSError as exc:
        return 126, safe_text(exc)
    try:
        data, _ = proc.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        proc.communicate()
        return 124, "Lokalny limit czasu połączenia."
    return proc.returncode, data[:MAX_OUTPUT].decode("utf-8", errors="replace")

def parse_status(worker, code, output, now=None):
    now = time.time() if now is None else now
    record = dict(checked_at=now, connected=False, fresh=False, state=None,
                  autostart=None, service=None, uptime=None)
    def finish(status, message):
        return dict(record, status=status, message=message)
    if code != 0:
        msg = safe_text(output.strip(), 700) or f"Kod zakończenia {code}"
        if code == 75:
            return finish("error", "Niezgodny numer telefonu (SSH).")
        if "HOST IDENTIFICATION HAS CHANGED" in output or "Host key verification failed" in output:
            return finish("error", "Weryfikacja klucza hosta nie powiodła się. Sprawdź rejestrację, nie omijaj zabezpieczeń.")
        if code == 124 or "timed out" in output.lower():
            return finish("offline", "Przekroczony czas odpowiedzi – stan kopania nieznany.")
        return finish("offline", msg)
    # First line identifies configured worker even if controller JSON is absent.
    head = re.search(r"(?m)^Terra Android v([^ |]+)\s*\|\s*Worker:\s*(\d+)\b", output)
    if not head:
        return finish("error", "Nie rozpoznano formatu odpowiedzi Terra Android.")
    if int(head[2]) != worker:
        return finish("error", "Odpowiedź dotyczy innego workera.")
    record["connected"] = True
    if head[1] not in ("0.4", "0.6"):
        return finish("unknown", "Wykryto inną wersję Terra Android: " + safe_text(head[1], 40))
    boot = re.search(r"(?m)^Autostart:\s*(ON|OFF)\s*$", output)
    record["autostart"] = boot[1] if boot else None
    svc = re.search(r"(?m)^(run|down|fail):[^\n]*?/verus-android:", output)
    record["service"] = svc[1] if svc else None
    if svc and svc[1] == "down":
        return finish("stopped", "Usługa kontrolera zatrzymana.")
    if not svc or svc[1] != "run":
        return finish("unknown", "Nie potwierdzono działającej usługi kontrolera.")
    proc_match = re.search(r"(?m)^run:[^\n]*?/verus-android:\s*\(pid (\d+)\)\s*(\d+)s", output)
    if proc_match:
        record["uptime"] = int(proc_match[2])
    raw = None
    for m in re.finditer(r"(?m)^\s*\{", output):
        try:
            value, _ = json.JSONDecoder().raw_decode(output[m.start():].lstrip())
            if isinstance(value, dict) and "worker" in value:
                raw = value
                break
        except ValueError:
            continue
    if raw is None:
        return finish("unknown", "Brak raportu kontrolera.")
    if str(raw.get("worker")) != str(worker):
        return finish("error", "Niezgodny worker w JSON.")
    if raw.get("release") != head[1]:
        return finish("unknown", "Nieobsługiwana wersja raportu JSON.")
    clean = {}
    for field in STATUS_FIELDS:
        value = raw.get(field)
        if field in TEMP_FIELDS:
            clean[field] = value if finite(value) and -40 <= value <= 150 else None
        elif field == "updated_at":
            clean[field] = value if finite(value) else None
        elif field in NUM_FIELDS:
            clean[field] = value if type(value) is int and value >= 0 else None
        else:
            clean[field] = safe_text(value) if value is not None else None
    if head[1] == "0.6":
        # Old v0.6 CPU0/CPU1 and new inventory-based HAL reports.
        source=clean.get("temperature_source")
        if source not in ("HAL_CPU0_CPU1","HAL_CPU_TYPED",None):
            return finish("unknown", "Nieznane zrodlo temperatury v0.6.")
        clean["temperature_control_c"] = clean["temperature_cpu_c"]
        clean["temperature_label"] = "CPU"
        readings=raw.get("cpu_sensors")
        if source=="HAL_CPU_TYPED" or readings is not None:
            if (not isinstance(readings,dict) or not 1<=len(readings)<=64 or
                any(not isinstance(k,str) or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.:/ -]{0,79}",k)
                    or not finite(v) or not 5<=v<=120 for k,v in readings.items())):
                if not (source is None and readings=={} and clean["temperature_cpu_c"] is None):
                    return finish("unknown","Nieprawidlowa lista czujnikow CPU.")
            elif (clean["temperature_cpu_c"] is None or
                  abs(clean["temperature_cpu_c"]-max(readings.values()))>0.1):
                return finish("unknown","Niespojny maksymalny odczyt CPU.")
            clean["cpu_sensors"]=readings
        elif clean["temperature_cpu_c"] is not None and (
            source != "HAL_CPU0_CPU1" or clean["temperature_cpu0_c"] is None or
            clean["temperature_cpu1_c"] is None or
            abs(clean["temperature_cpu_c"]-max(clean["temperature_cpu0_c"],clean["temperature_cpu1_c"]))>0.1):
            return finish("unknown","Niespojny raport CPU0/CPU1.")
        clean["battery_source"]=raw.get("battery_source") if raw.get("battery_source") in ("DUMPSYS_BATTERY","TERMUX_API") else None
        clean["installer_revision"]=safe_text(raw.get("installer_revision"),40) if raw.get("installer_revision") else None
        clean["armed"] = raw.get("armed") if type(raw.get("armed")) is bool else None
        clean["auto_mining"]=raw.get("auto_mining") if type(raw.get("auto_mining")) is bool else None
        for field in ("frequency_limit_khz","frequency_max_khz"):
            v=raw.get(field)
            clean[field]=v if type(v) is int and 0<v<=10000000 else None
        for field in ("safety_lockout","frequency_error"):
            clean[field]=safe_text(raw[field],200) if isinstance(raw.get(field),str) else None
        for field in ("powered", "battery_good"):
            clean[field] = raw.get(field) if type(raw.get(field)) is bool else None
        for field, lo, hi in (("battery_level", 0, 100), ("good_samples", 0, 3)):
            v = raw.get(field)
            clean[field] = v if type(v) is int and lo <= v <= hi else None
        # CPU HAL is not AP/REALBAT. Never surface synthetic placeholders.
        clean["temperature_ap_c"] = clean["temperature_realbat_c"] = None
    else:
        clean["temperature_control_c"] = clean["temperature_ap_c"]
        clean["temperature_label"] = "AP"
        clean["armed"] = None
    record["state"] = clean
    stamp = clean["updated_at"]
    if stamp is None or now - stamp > STALE_SECONDS or stamp - now > FUTURE_SECONDS:
        return finish("stale", "Stary odczyt lub rozbieżność zegarów telefonu i PC.")
    if not proc_match or clean["controller_pid"] != int(proc_match[1]):
        return finish("stale", "PID raportu nie odpowiada obecnemu kontrolerowi.")
    active, cap, configured = (clean[k] for k in ("active_threads", "effective_max_threads", "max_threads"))
    if not all(type(v) is int for v in (active, cap, configured)) or not 0 <= active <= configured <= 8 or not 1 <= cap <= configured:
        return finish("unknown", "Nieprawidłowe dane liczby wątków.")
    if head[1] == "0.6" and active > 0:
        cpu, bat = clean["temperature_control_c"], clean["temperature_bat_c"]
        thermal = clean["thermal_status"]
        if (clean["armed"] is not True or clean["powered"] is not True
                or clean["battery_good"] is not True or clean["battery_level"] is None
                or clean["battery_level"] < 30 or cpu is None or not 5 <= cpu < 75
                or bat is None or not 10 <= bat < 42 or thermal not in (0, 1)
                or active > cap or clean["sensor_error"] or clean["safety_lockout"] or clean["frequency_error"]
                or (clean["frequency_limit_khz"] is not None and (clean["frequency_max_khz"] is None or clean["frequency_max_khz"]>clean["frequency_limit_khz"])) or clean["reason"] in
                ("OBSERVE_ONLY", "POWER_NOT_READY", "BAT_LIMIT", "THERMAL_STOP", "SENSOR_TIMEOUT", "SENSOR_LOST", "SAFETY_LOCKOUT", "FREQ_LIMIT_UNVERIFIED", "AUTO_CONFIG_INVALID", "AUTO_WAIT_STABLE")):
            return finish("unknown", "Niespojny stan pracy v0.6: zasilanie, czujniki, uzbrojenie lub limit.")
    record["fresh"] = True
    why = clean["reason"]
    if active == 0:
        if why == "OBSERVE_ONLY" and head[1] == "0.6" and clean["armed"] is False:
            return finish("waiting", "Tryb obserwacji v0.6, miner rozbrojony.")
        if why == "SAFETY_LOCKOUT":
            return finish("waiting", "Blokada bezpieczeństwa; sprawdź chłodzenie i czujniki.")
        if why == "FREQ_LIMIT_UNVERIFIED":
            return finish("waiting", "Brak potwierdzenia limitu CPU.")
        if why == "AUTO_WAIT_STABLE":
            return finish("waiting", "Autostart: oczekiwanie na stabilne odczyty.")
        if why in ("POWER_NOT_READY","BAT_LIMIT"):
            return finish("waiting", "Ochrona baterii/zasilania.")
        if why in ("THERMAL_STOP", "COOLING", "MINIMUM_TOO_HOT", "HOLD_HOT"):
            return finish("waiting", "Chłodzenie / przerwa termiczna.")
        if why in ("SENSOR_TIMEOUT", "SENSOR_LOST"):
            return finish("waiting", "Ochrona: błąd czujnika.")
        return finish("waiting", "Kontroler działa, miner nie kopie.")
    if not clean["miner_pid"]:
        record["fresh"] = False
        return finish("unknown", "Raport deklaruje wątki, lecz brak PID minera.")
    if (clean["temperature_control_c"] is not None and clean["temperature_control_c"] >= (72 if head[1] == "0.6" else AP_ATTENTION) or
        clean["temperature_bat_c"] is not None and clean["temperature_bat_c"] >= (40 if head[1] == "0.6" else BAT_ATTENTION) or
        clean["thermal_status"] is not None and clean["thermal_status"] >= 1 or
        why in ("REDUCE", "HOLD_HOT")):
        return finish("warm", "Podwyższona temperatura / ograniczanie obciążenia.")
    if cap < configured:
        return finish("limited", f"Limit kontrolera: {cap}/{configured}.")
    if active < cap:
        return finish("ramp", "Praca poniżej limitu / stopniowe zwiększanie obciążenia.")
    return finish("running", "Kontroler raportuje pracujący miner.")

def parse_report(code, output, now=None):
    record = dict(status="error", checked_at=time.time() if now is None else now)
    if code != 0:
        return dict(record, message=safe_text(output.strip(), 700) or f"Kod {code}")
    if "Brak zapisanych raportow" in output:
        return dict(record, status="empty", message="Brak zachowanych logów.")
    header = re.search(r"zachowane logi:\s*(\d+(?:\.\d+)?)\s*h", output)
    if not header:
        return dict(record, message="Nie rozpoznano raportu.")
    def integer(pattern):
        m = re.search(pattern, output)
        return int(m[1]) if m else None
    result = dict(record, status="ok", hours=float(header[1]),
                  accepted=integer(r"Udzialy zaakceptowane:\s*(\d+)"),
                  rejected=integer(r"odrzucone \(zdarzenia\):\s*(\d+)"),
                  dev_fee=integer(r"dev-fee:\s*(\d+)"),
                  starts=integer(r"Starty minera:\s*(\d+)"),
                  timeouts=integer(r"timeouty czujnika:\s*(\d+)"))
    m = re.search(r"Hashrate \(srednia z (\d+) odczytow\):\s*(\d+(?:\.\d+)?) MH/s; max:\s*(\d+(?:\.\d+)?) MH/s", output)
    result.update(hash_samples=int(m[1]) if m else None,
                  hash_avg=float(m[2]) if m else None,
                  hash_max=float(m[3]) if m else None)
    for name in ("AP", "CPU", "BAT", "REALBAT"):
        m = re.search(r"(?m)^"+name+r": srednia z zapisow ([\d.]+) C; min/max ([\d.]+)/([\d.]+) C", output)
        if m:
            result[name.lower()] = dict(avg=float(m[1]), min=float(m[2]), max=float(m[3]))
    result["thread_times"] = [
        dict(threads=int(m[1]), minutes=float(m[2]), percent=float(m[3]))
        for m in re.finditer(r"(?m)^\s*(\d+) watkow:\s*([\d.]+) min \(([\d.]+)%\)", output)
    ]
    return result

def demo_status(worker, now):
    if worker == 7:
        return parse_status(worker, 255, "ssh: connect to host: Connection refused", now)
    if worker == 11:
        s = dict(release="0.6", worker="11", controller_pid=20011,
                 updated_at=now-2, temperature_ap_c=None, temperature_cpu_c=39.8,
                 temperature_cpu0_c=39.0, temperature_cpu1_c=39.8,
                 temperature_source="HAL_CPU0_CPU1", temperature_bat_c=28.0,
                 temperature_realbat_c=None, thermal_status=0, desired_threads=0, active_threads=0,
                 max_threads=2, effective_max_threads=2, armed=False, powered=True,
                 battery_good=True, battery_level=100, good_samples=3, miner_pid=None,
                 reason="OBSERVE_ONLY", cap_reason="CONFIGURED", sensor_errors=0, sensor_timeouts=0, miner_starts=0)
        return parse_status(11, 0, "Terra Android v0.6 | Worker: 11 | Maks. watki: 2 | Pool: demo\nAutostart: ON\nrun: /data/data/com.termux/files/usr/var/service/verus-android: (pid 20011) 120s; run: log: (pid 17199) 120s\n"+json.dumps(s), now)
    active = {2:7,3:7,4:7,5:5,6:6,11:4}.get(worker,8)
    ap = {1:69.1,2:67.2,3:68.1,4:70.3,5:73.7,6:72.4,8:68.0,9:69.4,10:65.9,11:58.3}.get(worker,65)
    bat = {2:39.6,3:38.8,5:43.1,6:41.5,10:26.0,11:32.0}.get(worker,34.4)
    state = dict(release="0.4", worker=str(worker), controller_pid=20000+worker,
                 updated_at=now-2, temperature_ap_c=ap, temperature_bat_c=bat,
                 temperature_realbat_c=bat, thermal_status=0, desired_threads=active,
                 active_threads=active,max_threads=8,effective_max_threads=7 if worker in (2,3,4,5) else 8,
                 cap_reason="REPEATED_TIMEOUT_AT_8" if worker in (2,3,4,5) else "CONFIGURED",
                 reason="RAMP_WAIT" if worker==11 else ("HOLD" if worker in (5,6) else "MAX_THREADS"),
                 sensor_timeouts=3 if worker in (2,3,5) else 0,sensor_errors=3 if worker in (2,3,5) else 0,
                 miner_starts=7+worker, unexpected_miner_exits=0, miner_pid=23000+worker,sensor_error=None)
    text = f"Terra Android v0.4 | Worker: {worker} | Maks. watki: 8 | Pool: stratum+tcp://verus.farm:9999\nAutostart: ON\nrun: /data/data/com.termux/files/usr/var/service/verus-android: (pid {20000+worker}) 187553s; run: log: (pid 17199) 187553s\n"+json.dumps(state)
    return parse_status(worker,0,text,now)

class Monitor:
    def __init__(self, script, targets, interval=60, demo=False):
        self.script, self.targets, self.interval, self.demo = script, targets, interval, demo
        self.lock = threading.RLock()
        self.pool = concurrent.futures.ThreadPoolExecutor(max_workers=MAX_CONNECTIONS)
        self.wake, self.stop = threading.Event(), threading.Event()
        self.rows = {i: blank(i) for i in range(1,21)}
        self.registry = {}
        self.refreshing = False
        self.last_cycle = None
        self.next_cycle = None
        self.progress = 0
        self.total = 0
        self.thread = None

    def start(self):
        self.thread = threading.Thread(target=self.loop, name="terra-poll", daemon=True)
        self.thread.start()

    def loop(self):
        while not self.stop.is_set():
            self.wake.clear()
            self.cycle()
            with self.lock:
                self.next_cycle = time.time()+self.interval
            self.wake.wait(self.interval)

    def cycle(self):
        registry = ({i: {"ip": f"192.168.0.{100+i}", "login":"demo"} for i in range(1,12)}
                    if self.demo else read_targets(self.targets))
        with self.lock:
            self.refreshing, self.progress, self.total = True, 0, len(registry)
            self.next_cycle = None
            for i in range(1,21):
                target = registry.get(i)
                if self.registry.get(i) != target:
                    self.rows[i] = blank(i)
                if target is not None:
                    self.rows[i].update(registered=True, ip=target.get("ip"))
                    if self.rows[i]["status"] == "empty":
                        self.rows[i].update(status="pending", message="Czekam na odczyt SSH…")
            self.registry = registry
        jobs = {}
        for i,t in registry.items():
            if self.stop.is_set():
                break
            try:
                jobs[self.pool.submit(self.get_status,i,t)] = (i,t)
            except RuntimeError:
                # The application is shutting down.
                break
        for future in concurrent.futures.as_completed(jobs):
            i, target = jobs[future]
            try:
                result = future.result()
            except Exception:
                result = parse_status(i, 1, "Wewnętrzny błąd odczytu.")
            with self.lock:
                if self.registry.get(i) != target:
                    continue
                row = self.rows[i]
                current = result.get("state") or {}
                last_source = next((h["source"] for h in reversed(row["history"]) if h.get("source")), None)
                if last_source and current.get("temperature_label") and last_source != current["temperature_label"]:
                    row["history"] = []
                    row["report"] = None
                row.update(result)
                state = row["state"] if row["fresh"] else None
                row["history"] = (row["history"] + [
                    {"at":row["checked_at"], "ap":state["temperature_control_c"] if state else None, "source":state["temperature_label"] if state else None}
                ])[-60:]
                self.progress += 1
        with self.lock:
            self.refreshing = False
            self.last_cycle = time.time()

    def get_status(self, i, target):
        if target.get("error"):
            now=time.time()
            return dict(checked_at=now,connected=False,fresh=False,state=None,autostart=None,
                        service=None,uptime=None,status="error",message="Nieprawidłowa rejestracja: "+target["error"])
        if self.demo:
            time.sleep(.035)
            return demo_status(i, time.time())
        return parse_status(i, *run_script(self.script, "status", i))

    def refresh(self):
        with self.lock:
            if self.refreshing:
                return False
            self.wake.set()
            return True

    def reports(self, worker):
        with self.lock:
            ids = sorted(self.registry) if worker == "all" else [worker]
            targets = [(i,self.registry[i]) for i in ids if i in self.registry and
                       not self.registry[i].get("error") and
                       (self.rows[i].get("report") or {}).get("status") != "loading"]
            for i,t in targets:
                self.rows[i]["report"] = {"status":"loading"}
                self.pool.submit(self.get_report,i,t)
            return len(targets)

    def get_report(self,i,target):
        try:
            if self.demo:
                time.sleep(.2)
                if i == 7:
                    result = parse_report(255,"Przykład: brak połączenia.")
                elif i == 11:
                    result = parse_report(0,"Terra Android v0.6 | zachowane logi: 0.10 h\nUdzialy zaakceptowane: 0; odrzucone (zdarzenia): 0; dev-fee: 0\nCPU: srednia z zapisow 39.8 C; min/max 38.5/42.0 C\nBAT: srednia z zapisow 28.0 C; min/max 27.5/29.0 C")
                else:
                    result = parse_report(0,f"Terra Android v0.4 | zachowane logi: 45.25 h\nUdzialy zaakceptowane: {6200+i*17}; odrzucone (zdarzenia): 9; dev-fee: 2\nStarty minera: 15; timeouty czujnika: 1\nHashrate (srednia z 5432 odczytow): {2.35+i*.035:.3f} MH/s; max: 2.940 MH/s\nAP: srednia z zapisow 69.5 C; min/max 45.8/72.5 C\n  7 watkow: 200.0 min (7.4%)\n  8 watkow: 2500.0 min (92.6%)")
            else:
                result = parse_report(*run_script(self.script,"report",i,45))
        except Exception:
            result = {"status":"error","message":"Wewnętrzny błąd raportu.","checked_at":time.time()}
        with self.lock:
            if self.registry.get(i)==target:
                self.rows[i]["report"]=result

    def snapshot(self):
        with self.lock:
            now=time.time()
            rows=copy.deepcopy(list(self.rows.values()))
            # Avoid displaying previously confirmed data as current during slow scans.
            for row in rows:
                if row["fresh"] and (now-(row["checked_at"] or 0)>max(120,self.interval*2.5) or
                    now-(row["state"]["updated_at"] or 0)>max(120,self.interval*2.5)):
                    row.update(fresh=False,status="stale",message="Ostatni odczyt przestał być aktualny.")
            return dict(version=VERSION,demo=self.demo,interval=self.interval,now=now,
                        refreshing=self.refreshing,last_cycle=self.last_cycle,next_cycle=self.next_cycle,
                        progress=self.progress,total=self.total,rows=rows)
    
    def close(self):
        self.stop.set()
        self.wake.set()
        # Running SSH queries have bounded timeouts. Cancel work not yet started.
        self.pool.shutdown(wait=True,cancel_futures=True)
        if self.thread:
            self.thread.join(timeout=3)

class LocalServer(http.server.ThreadingHTTPServer):
    daemon_threads=True
    allow_reuse_address=True

class Handler(http.server.BaseHTTPRequestHandler):
    def log_message(self, fmt, *args):
        return
    def allowed(self):
        if self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}":
            self.send_error(403)
            return False
        return True
    def send_data(self, code, data, mime):
        self.send_response(code)
        self.send_header("Content-Type",mime)
        self.send_header("Content-Length",str(len(data)))
        self.send_header("Cache-Control","no-store")
        self.send_header("X-Content-Type-Options","nosniff")
        self.send_header("Referrer-Policy","no-referrer")
        self.send_header("Content-Security-Policy","default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'")
        self.end_headers()
        self.wfile.write(data)
    def js(self,obj,code=200):
        self.send_data(code,json.dumps(obj,ensure_ascii=False,allow_nan=False).encode(), "application/json; charset=utf-8")
    def do_GET(self):
        if not self.allowed(): return
        if self.path=="/api/state":
            self.js(self.server.monitor.snapshot())
            return
        files={"/":("index.html","text/html; charset=utf-8"),"/app.js":("app.js","text/javascript; charset=utf-8"),
               "/style.css":("style.css","text/css; charset=utf-8"),"/favicon.svg":("favicon.svg","image/svg+xml")}
        item=files.get(self.path)
        if item is None:
            self.send_error(404); return
        self.send_data(200,(ROOT/"web"/item[0]).read_bytes(),item[1])
    def do_POST(self):
        if not self.allowed(): return
        if self.headers.get("Origin") != f"http://127.0.0.1:{self.server.server_port}" or self.headers.get("X-Terra-Panel") != "1":
            self.send_error(403); return
        try:
            size=int(self.headers.get("Content-Length", "0"))
            if not 0<=size<=1024: raise ValueError()
            obj=json.loads(self.rfile.read(size) or b"{}")
            if not isinstance(obj,dict): raise ValueError()
        except (ValueError,TypeError):
            self.js({"error":"Nieprawidłowe żądanie."},400); return
        if self.path=="/api/refresh":
            self.js({"queued":self.server.monitor.refresh()})
        elif self.path=="/api/report":
            worker=obj.get("worker")
            if worker!="all" and not (type(worker) is int and 1<=worker<=20):
                self.js({"error":"Nieprawidłowy numer."},400); return
            self.js({"queued":self.server.monitor.reports(worker)})
        else:
            self.send_error(404)

def main():
    parser=argparse.ArgumentParser(description="Lokalny panel Terra Farm. Nie steruje minerami.")
    parser.add_argument("--script",type=Path,default=Path.home()/"farma-a20e"/"farm-access.sh")
    parser.add_argument("--interval",type=int,default=60,help="odstęp po zakończonym odczycie (30–600 s)")
    parser.add_argument("--port",type=int,default=8765)
    parser.add_argument("--demo",action="store_true",help="fikcyjne dane, bez SSH")
    parser.add_argument("--no-browser",action="store_true")
    args=parser.parse_args()
    if not 30<=args.interval<=600 or not 0<=args.port<=65535:
        parser.error("Nieprawidłowy interwał lub port.")
    if os.geteuid()==0 and not args.demo:
        parser.error("Uruchom jako swojego użytkownika, nie sudo.")
    script=args.script.expanduser().resolve()
    if not args.demo and (not script.is_file() or not shutil.which("bash") or not shutil.which("ssh")):
        parser.error(f"Brak farm-access.sh lub bash/ssh. Użyj --script /ścieżka/farm-access.sh. Domyślna: {script}")
    targets=Path.home()/".config"/"verus-farm"/"targets"
    monitor=Monitor(script,targets,args.interval,args.demo)
    try:
        server=LocalServer(("127.0.0.1",args.port),Handler)
    except OSError as exc:
        print(f"Nie można użyć portu {args.port}: {exc}. Uruchom z --port 0.")
        return 1
    server.monitor=monitor
    url=f"http://127.0.0.1:{server.server_port}/"
    print(f"Terra Farm Panel v{VERSION} — {'DEMO' if args.demo else 'tylko odczyt'}",flush=True)
    print(url+"  •  Ctrl+C kończy panel (nie zatrzymuje telefonów).",flush=True)
    monitor.start()
    if not args.no_browser:
        threading.Thread(target=lambda: webbrowser.open(url),daemon=True).start()
    try:
        server.serve_forever(poll_interval=.3)
    except KeyboardInterrupt:
        print("\nZamykam panel; oczekiwanie na zakończenie odczytów…",flush=True)
    finally:
        server.server_close()
        monitor.close()
    return 0

if __name__=="__main__":
    raise SystemExit(main())
