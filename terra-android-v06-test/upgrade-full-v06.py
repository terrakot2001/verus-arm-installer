#!/usr/bin/env python3
"""Upgrade a single verified Android13-r2/r3 installation, never arm the miner."""
import argparse
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time

CONTROLLER_ORIGINS = {
    "74c75bc20b811cabfc44c942f0db0ae358eaddc05592c6f257d26ef75763f5d5": "android13-r2",
    "5c92e8a7576c393f31db19f1b679f58e042cf174f5946aeb960ecadf7ce9c975": "android13-r3",
}
CTL_ORIGINAL = "5b08b9bd67ada6e16a6f0ed5e258f2a9f1e845b98d9995f92688954b142a2eb0"
CONTROLLER_NEW = "7575cc49bc22b8196b8c38d075e572438dbf3ccd0fb23cfdbf29f403c859a417"
CTL_NEW = "4156b1a8c19032d47423c38e3733fff781c60dd001ad84c0b96c83dc2648f17e"
FILES = ("controller.py", "ctl", "config")

def digest(data):
    return hashlib.sha256(data).hexdigest()

def one_replace(data, before, after):
    if data.count(before) != 1:
        raise ValueError(f"Nieoczekiwany wzorzec: {before!r}")
    return data.replace(before, after)

def plan(base, worker):
    old = {}
    for name in FILES:
        path = base / name
        if not path.is_file() or path.is_symlink():
            raise ValueError(f"Nieznany plik {path}.")
        old[name] = path.read_bytes()
    origin = CONTROLLER_ORIGINS.get(digest(old["controller.py"]))
    if not origin or digest(old["ctl"]) != CTL_ORIGINAL:
        raise ValueError("Nieznana lub juz zmieniona wersja plikow. Nie nadpisuje.")
    if not (base / ".managed-v06").is_file() or not (base / (".managed-" + origin)).is_file():
        raise ValueError("Brak zgodnych znacznikow zarzadzanej instalacji.")
    cfg = old["config"]
    for field, value in ((b"WORKER", worker.encode()), (b"INITIAL", b"1")):
        if re.findall(rb"^" + field + rb"=(.*)$", cfg, re.M) != [value]:
            raise ValueError(f"Niepoprawne {field.decode()} w config.")
    limits = re.findall(rb"^THREADS=(.*)$", cfg, re.M)
    if limits not in ([b"1"], [b"2"]):
        raise ValueError("Nieznany dotychczasowy limit.")
    transformed = dict(old)
    code = old["controller.py"]
    code = one_replace(code, b"args.maximum <= 2:", b"args.maximum <= 8:")
    code = one_replace(code, b"Android13-r2 pilot requires 1..2 threads", b"Android13-r4 requires 1..8 threads")
    code = one_replace(code, ('"' + origin + '"').encode(), b'"android13-r4"')
    ctl = one_replace(old["ctl"], b"^[12]$", b"^[1-8]$")
    ctl = one_replace(ctl, b"Profil Android 13 TEST: ctl limit 1..2", b"Profil Android 13: ctl limit 1..8")
    if digest(code) != CONTROLLER_NEW or digest(ctl) != CTL_NEW:
        raise ValueError("Niezgodna suma poprawionych plikow.")
    transformed["controller.py"], transformed["ctl"] = code, ctl
    transformed["config"] = one_replace(cfg, b"THREADS="+limits[0]+b"\n", b"THREADS=8\n")
    compile(code, "<controller-r4>", "exec")
    subprocess.run(["bash","-n"],input=ctl,check=True)
    return old, transformed, origin

def atomic_write(path, data, mode):
    fd, temp = tempfile.mkstemp(prefix=".terra-r4-", dir=path.parent)
    try:
        with os.fdopen(fd,"wb") as file:
            os.fchmod(file.fileno(),mode)
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
        os.replace(temp,path)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)

def ctl(base, action, timeout=90):
    subprocess.run([str(base/"ctl"), action], check=True, timeout=timeout)

def verify_status(base):
    state = json.loads((base/"status.json").read_text())
    if not (0 <= time.time()-state.get("updated_at",0) <= 15
            and state.get("installer_revision")=="android13-r4"
            and state.get("max_threads")==8 and state.get("active_threads")==0
            and state.get("armed") is False and state.get("miner_pid") is None
            and state.get("reason")=="OBSERVE_ONLY"):
        raise ValueError("Niepotwierdzony nowy kontroler w trybie OBSERVE_ONLY.")

def upgrade(base, worker):
    if base.is_symlink():
        raise ValueError("Nieznany katalog instalacji.")
    lock = base / "upgrade-r4.lock"
    with lock.open("a") as f:
        fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
        old, new, origin = plan(base,worker)
        print(f"Worker {worker}: {origin} -> android13-r4; maks. 8, start 1, STOP i zabezpieczenia bez zmian.")
        print("Zachowuje portfel, pool, SSH, czujniki, logi i konfiguracje. Nie uzbraja minera.")
        if input("Potwierdz aktualizacje TYLKO tego telefonu (TAK): ")!="TAK":
            return 1
        ctl(base,"probe")
        ctl(base,"stop")
        if (base/"armed").exists():
            raise ValueError("Znacznik uzbrojenia nadal istnieje.")
        prefix = Path(os.environ["PREFIX"])
        if not (prefix/"var/service/verus-android/down").is_file():
            raise ValueError("Brak potwierdzenia zatrzymania autostartu.")
        if any((base/name).read_bytes()!=data for name,data in old.items()):
            raise ValueError("Pliki zmienily sie podczas przygotowania.")
        backup = Path(tempfile.mkdtemp(prefix=".backup-before-r4-",dir=base))
        for name in FILES:
            shutil.copy2(base/name,backup/name)
        marker = base/".managed-android13-r4"
        if marker.exists() or marker.is_symlink():
            raise ValueError("Konflikt znacznika r4.")
        changed = []
        made_marker = False
        try:
            for name in FILES:
                atomic_write(base/name,new[name],stat.S_IMODE((backup/name).stat().st_mode))
                changed.append(name)
            with marker.open("x"):
                made_marker=True
            ctl(base,"probe")
            ctl(base,"start")
            verify_status(base)
        except BaseException:
            # Remain stopped/disarmed on failed upgrade; do not auto-arm or auto-start rollback.
            try:
                ctl(base,"stop")
            except (OSError,subprocess.SubprocessError):
                print("UWAGA: sprawdz czy stara usluga jest zatrzymana.",file=sys.stderr)
            # If controller stop failed, the service down flag still prevents boot/start.
            (base/"armed").unlink(missing_ok=True)
            (prefix/"var/service/verus-android/down").touch()
            for name in reversed(changed):
                atomic_write(base/name,(backup/name).read_bytes(),stat.S_IMODE((backup/name).stat().st_mode))
            if made_marker:
                marker.unlink(missing_ok=True)
            print(f"Przywrocono oryginalne pliki; usluga pozostaje wylaczona. Kopia: {backup}",file=sys.stderr)
            raise
        print(f"AKTUALIZACJA OK: maks. 8, 0 aktywnych; kopia zapasowa: {backup}")
        print("Uzbrojenie osobno tylko pod nadzorem: ~/verus-android/ctl arm")
        return 0

def main():
    p=argparse.ArgumentParser()
    p.add_argument("worker",choices=[str(i) for i in range(1,21)])
    args=p.parse_args()
    if (os.environ.get("PREFIX")!="/data/data/com.termux/files/usr"
        or os.environ.get("HOME")!="/data/data/com.termux/files/home" or os.geteuid()==0 or not sys.stdin.isatty()):
        raise SystemExit("Uruchom interaktywnie lokalnie w Termux bez roota.")
    try:
        return upgrade(Path.home()/"verus-android",args.worker)
    except (OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as exc:
        print(f"BLAD: {exc}",file=sys.stderr)
        return 1

if __name__=="__main__":
    sys.exit(main())
