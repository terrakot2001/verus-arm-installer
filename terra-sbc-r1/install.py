#!/usr/bin/env python3
"""Fresh pilot installer. No full apt upgrade, no root miner, no remote activation."""
import os, pwd, re, shutil, subprocess, sys, tempfile
from pathlib import Path
from common import APP,NODE,VERSION,POOL,UNIT,atom,model,scope,sensor,userctl,valid_wallet,GuardError
from release import fetch
SRC=Path(__file__).resolve().parent
UNIT_DIR=Path.home()/'.config/systemd/user'
def check_bundle():
    names=set()
    for line in (SRC/'SHA256SUMS').read_text().splitlines():
        h,name=line.split('  ',1)
        if not re.fullmatch(r'[a-z_]+\.py',name) or name in names:raise GuardError('Nieznany plik instalatora.')
        names.add(name)
        from common import sha
        if sha(SRC/name)!=h:raise GuardError('Niezgodny plik: '+name)
    if names!={'common.py','release.py','controller.py','ctl.py','install.py'}:raise GuardError('Niekompletny instalator.')
def dependencies():
    def installed(p):
        return subprocess.run(['dpkg-query','-W','-f=${Status}',p],capture_output=True,text=True).stdout=='install ok installed'
    curl=next((x for x in ('libcurl4t64','libcurl4') if installed(x)),None)
    packages=['python3','ca-certificates','libjansson4']
    refreshed=False
    if not curl:
        for i in range(2):
            for name in ('libcurl4t64','libcurl4'):
                r=subprocess.run(['apt-cache','show',name],capture_output=True,text=True)
                if r.returncode==0 and 'Package: '+name in r.stdout:
                    curl=name;break
            if curl:break
            if not refreshed:
                subprocess.run(['sudo','apt-get','update'],check=True);refreshed=True
        if not curl:raise GuardError('Nie znaleziono biblioteki libcurl.')
    packages.append(curl)
    missing=[p for p in packages if not installed(p)]
    if missing:
        print('Instaluję wyłącznie wymagane pakiety:',', '.join(missing),flush=True)
        if not refreshed:subprocess.run(['sudo','apt-get','update'],check=True)
        subprocess.run(['sudo','apt-get','install','--no-install-recommends',*missing],check=True)
def main():
    scope();check_bundle()
    if not sys.stdin.isatty() or os.geteuid()==0:raise GuardError('Uruchom interaktywnie jako zwykły użytkownik.')
    osr=Path('/etc/os-release').read_text()
    if not re.search(r'^ID=(debian|raspbian)$',osr,re.M):raise GuardError('Wymagany Raspberry Pi OS (Debian).')
    if subprocess.check_output(['dpkg','--print-architecture'],text=True).strip()!='arm64':raise GuardError('System nie jest arm64.')
    if APP.exists() or APP.is_symlink() or (UNIT_DIR/UNIT).exists() or (UNIT_DIR/UNIT).is_symlink():raise GuardError('Istniejąca instalacja; nie nadpisuję.')
    if not shutil.which('vcgencmd'):raise GuardError('Brak vcgencmd; najpierw sprawdź system/zasilanie.')
    s=sensor()
    if s['throttled_current'] or s['cpu_temp_c']>=68:raise GuardError('Niebezpieczne warunki startowe.')
    for proc in ('primo-arm-miner','ccminer'):
        if subprocess.run(['pgrep','-u',str(os.getuid()),'-x',proc],stdout=subprocess.DEVNULL).returncode==0:
            raise GuardError('Działa już inny miner; nie instaluję.')
    print('Pilot:',NODE,model(),'CPU:',s['cpu_temp_c'],'°C; pool:',POOL,'; Primo:',VERSION)
    wallet=input('Publiczny adres portfela Verus (bez .worker): ').strip()
    if not valid_wallet(wallet):raise GuardError('Niepoprawny format adresu VRSC.')
    print('Instalacja prywatna, systemd user, linger, autostart kontrolera BEZ kopania. Nie modyfikuję systemu telefonu, kernela ani częstotliwości.')
    if input('Potwierdź INSTALUJ-rspi2: ')!='INSTALUJ-rspi2':raise GuardError('Anulowano.')
    dependencies()
    APP.parent.mkdir(parents=True,exist_ok=True)
    UNIT_DIR.mkdir(parents=True,exist_ok=True)
    if APP.parent.is_symlink() or UNIT_DIR.is_symlink():raise GuardError('Nieznane katalogi.')
    unit=UNIT_DIR/UNIT;app_created=False;unit_created=False
    try:
        with tempfile.TemporaryDirectory(prefix='.terra-sbc-stage-',dir=APP.parent) as tmp:
            work=Path(tmp)/'app';work.mkdir(mode=0o700)
            digest=fetch(work/'primo-arm-miner')
            for n in ('controller.py','common.py','ctl.py'):
                shutil.copyfile(SRC/n,work/n);(work/n).chmod(0o600)
            atom(work/'config.json',{'node':NODE,'wallet':wallet,'pool':POOL,'threads':4,'version':VERSION,'binary_sha256':digest})
            if APP.exists() or APP.is_symlink():raise GuardError('Konflikt katalogu.')
            os.rename(work,APP);app_created=True
        # Absolute path, no shell. A user service without any privilege escalation.
        if any(c.isspace() for c in str(APP)) or any(c in str(APP) for c in ('\n','\r','"','%','\\')):raise GuardError('Nietypowa ścieżka.')
        service=f'''[Unit]
Description=Terra SBC R1 adaptive Verus miner (rspi2)
[Service]
Type=simple
ExecStart=/usr/bin/python3 "{APP}/controller.py"
WorkingDirectory={APP}
Restart=on-failure
RestartSec=10
KillMode=control-group
TimeoutStopSec=15
NoNewPrivileges=yes
UMask=0077
[Install]
WantedBy=default.target
'''
        with unit.open('x') as f:f.write(service)
        unit_created=True
        subprocess.run(['sudo','loginctl','enable-linger',pwd.getpwuid(os.getuid()).pw_name],check=True)
        userctl('daemon-reload');userctl('enable','--now',UNIT)
        # Verify a current running controller and observation-only report.
        import time,json
        for _ in range(25):
            try:
                p=subprocess.run([sys.executable,str(APP/'ctl.py'),'status'],capture_output=True,text=True,timeout=10,check=True)
                r=json.loads(p.stdout)
                if r.get('service_active') and r.get('reason')=='OBSERVE_ONLY' and r.get('active_threads')==0:
                    print(json.dumps(r,indent=2));print('OK. Kontroler uruchomiony, miner rozbrojony.');return
            except (OSError,ValueError,subprocess.SubprocessError):pass
            time.sleep(1)
        raise GuardError('Brak potwierdzonego trybu obserwacji.')
    except BaseException:
        if unit_created:
            try:userctl('disable','--now',UNIT,check=False)
            except Exception:pass
            unit.unlink(missing_ok=True)
            try:userctl('daemon-reload',check=False)
            except Exception:pass
        if app_created:shutil.rmtree(APP,ignore_errors=True)
        raise
if __name__=='__main__':
    try:main()
    except (OSError,ValueError,subprocess.SubprocessError,KeyboardInterrupt) as e:
        print('BLAD:',e,file=sys.stderr)
        if isinstance(e,subprocess.CalledProcessError):
            for output in (e.stdout,e.stderr):
                if output:print(output.decode(errors='replace') if isinstance(output,bytes) else output,file=sys.stderr)
        sys.exit(1)
