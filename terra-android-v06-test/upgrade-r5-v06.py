#!/usr/bin/env python3
"""Transactional Android13-r4 -> r5 upgrade; no privilege escalation by default."""
import argparse, fcntl, hashlib, json, os, re, shutil, stat, subprocess, sys, tempfile, time
from pathlib import Path
ORIGIN={
    "controller.py":"7575cc49bc22b8196b8c38d075e572438dbf3ccd0fb23cfdbf29f403c859a417",
    "ctl":"4156b1a8c19032d47423c38e3733fff781c60dd001ad84c0b96c83dc2648f17e",
}
NEW={
    "controller.py":"f6e631416472ef462f082d2adff2279b3ed70819320abcae83a8978bc57e43b6",
    "ctl":"2ba77f9d8c05b8e42f702a8d9337620eaa50a8d90eb29f366bf882d76476d2c0",
}
URL="https://raw.githubusercontent.com/terrakot2001/verus-arm-installer/terra-android13-r5/terra-android-v06-test/telefon/"
FILES=("controller.py","ctl","config")
def digest(b):return hashlib.sha256(b).hexdigest()
def download():
    new={}
    with tempfile.TemporaryDirectory() as d:
        for name,expected in NEW.items():
            dest=Path(d)/name
            subprocess.run(["curl","-fsSL","--proto","=https","--max-time","60",URL+name,"-o",str(dest)],check=True,timeout=70)
            data=dest.read_bytes()
            if digest(data)!=expected:raise ValueError("Niezgodna suma: "+name)
            new[name]=data
    return new
def plan(base,worker,new):
    old={}
    for name in FILES:
        path=base/name
        if not path.is_file() or path.is_symlink():raise ValueError("Nieznany plik: "+name)
        old[name]=path.read_bytes()
    if any(digest(old[k])!=v for k,v in ORIGIN.items()):raise ValueError("Wymagana niezmodyfikowana wersja r4.")
    if any(not (base/k).is_file() or (base/k).is_symlink() for k in (".managed-v06",".managed-android13-r4")):raise ValueError("Brak znacznikow r4.")
    for name in (".managed-android13-r5","auto-enabled.json","frequency-limit.json","safety-trip.json","heat-events.json"):
        if (base/name).exists() or (base/name).is_symlink():raise ValueError("Konflikt pliku: "+name)
    if any(digest(new[k])!=v for k,v in NEW.items()):raise ValueError("Niepoprawna suma nowych plikow.")
    cfg=old["config"]
    for field,value in ((b"WORKER",worker.encode()),(b"INITIAL",b"1")):
        if re.findall(rb"^"+field+rb"=(.*)$",cfg,re.M)!=[value]:raise ValueError("Niepoprawne "+field.decode())
    if not re.fullmatch(rb"[1-8]",(re.findall(rb"^THREADS=(.*)$",cfg,re.M)+[b""])[0]) or len(re.findall(rb"^THREADS=(.*)$",cfg,re.M))!=1:raise ValueError("Niepoprawny limit.")
    transformed=dict(new,config=re.sub(rb"^THREADS=[1-8]$",b"THREADS=8",cfg,flags=re.M))
    compile(new["controller.py"],"<r5>","exec")
    subprocess.run(["bash","-n"],input=new["ctl"],check=True)
    return old,transformed
def atomic_write(path,data,mode):
    fd,tmp=tempfile.mkstemp(prefix=".r5-",dir=path.parent)
    try:
        with os.fdopen(fd,"wb") as f:
            os.fchmod(f.fileno(),mode);f.write(data);f.flush();os.fsync(f.fileno())
        os.replace(tmp,path)
    finally:
        if os.path.exists(tmp):os.unlink(tmp)
def ctl(base,action):
    subprocess.run([str(base/"ctl"),action],check=True,timeout=90)
def verify_status(base):
    state=json.loads((base/"status.json").read_text())
    if not (0<=time.time()-state.get("updated_at",0)<=15 and state.get("installer_revision")=="android13-r5" and state.get("max_threads")==8 and state.get("active_threads")==0 and state.get("armed") is False and state.get("miner_pid") is None):
        raise ValueError("Brak potwierdzenia uruchomienia kontrolera r5 bez kopania.")
    return state
def upgrade(base,worker,cap,auto,root=False):
    if base.is_symlink():raise ValueError("Nieznany katalog instalacji")
    with (base/"upgrade-r5.lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        old,new=plan(base,worker,download())
        print(f"Worker {worker}: r4 -> r5. Max 8, start 1, limit CPU6/7 {cap or 'bez zmiany'} kHz.")
        print("Zachowuje portfel, pool, SSH, profil i logi. Autostart po schlodzeniu:",auto)
        print("Kopanie tylko po potwierdzeniu czujnikow i wymaganego limitu; testuj chlodzenie pod nadzorem.")
        if input("Potwierdz aktualizacje TYLKO tego telefonu (TAK): ")!="TAK":return 1
        ctl(base,"probe")
        ctl(base,"stop")
        down=Path(os.environ["PREFIX"])/"var/service/verus-android/down"
        if not down.is_file() or (base/"armed").exists():raise ValueError("Niepotwierdzone zatrzymanie.")
        if any((base/k).read_bytes()!=v for k,v in old.items()):raise ValueError("Pliki zmienily sie w trakcie.")
        backup=Path(tempfile.mkdtemp(prefix=".backup-before-r5-",dir=base))
        for name in FILES:shutil.copy2(base/name,backup/name)
        marker=base/".managed-android13-r5"
        freq=base/"frequency-limit.json"
        changed=[];created=[]
        try:
            for name in FILES:
                atomic_write(base/name,new[name],stat.S_IMODE((backup/name).stat().st_mode));changed.append(name)
            with marker.open("x"):pass
            created.append(marker)
            if cap:
                with freq.open("x") as f:json.dump({"khz":cap,"allow_existing_root":root},f)
                created.append(freq)
            ctl(base,"probe")
            ctl(base,"start")
            state=verify_status(base)
        except BaseException:
            try:ctl(base,"stop")
            except (OSError,subprocess.SubprocessError):print("UWAGA: sprawdz zatrzymanie uslugi.",file=sys.stderr)
            down.touch()
            (base/"armed").unlink(missing_ok=True)
            (base/"auto-enabled.json").unlink(missing_ok=True)
            for name in reversed(changed):atomic_write(base/name,old[name],stat.S_IMODE((backup/name).stat().st_mode))
            for path in created:path.unlink(missing_ok=True)
            print("Przywrocono r4; autostart OFF. Kopia:",backup,file=sys.stderr)
            raise
        print("R5 zainstalowany; kopia:",backup)
        if auto:
            try:
                subprocess.run([sys.executable,str(base/"controller.py"),"--enable-auto",str(base/"sensor-profile.json"),worker,"8"],check=True,timeout=45)
            except (OSError,subprocess.SubprocessError):
                print("R5 zainstalowany, ale brak bezpiecznego potwierdzenia autostartu. Po schlodzeniu: ~/verus-android/ctl auto-on")
                return 2
        if state.get("frequency_error"):
            print("UWAGA: wymagany limit CPU aktualnie niepotwierdzony; miner czeka bez kopania.")
        print("Sprawdz: ~/verus-android/ctl status")
        return 0
def main():
    p=argparse.ArgumentParser()
    p.add_argument("worker",choices=[str(i) for i in range(1,21)])
    p.add_argument("--cap",type=int,choices=(1768000,1872000))
    p.add_argument("--auto",action="store_true")
    p.add_argument("--existing-root",action="store_true")
    a=p.parse_args()
    if a.existing_root and not a.cap:p.error("--existing-root wymaga --cap")
    if os.environ.get("PREFIX")!="/data/data/com.termux/files/usr" or os.environ.get("HOME")!="/data/data/com.termux/files/home" or os.geteuid()==0 or not sys.stdin.isatty():
        raise SystemExit("Uruchom interaktywnie lokalnie w Termux bez roota.")
    try:return upgrade(Path.home()/"verus-android",a.worker,a.cap,a.auto,a.existing_root)
    except (OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as exc:
        print("BLAD:",exc,file=sys.stderr);return 1
if __name__=="__main__":sys.exit(main())
