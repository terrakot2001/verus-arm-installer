"""Terra SBC R1: local files and read-only hardware measurements."""
import hashlib, json, os, pwd, re, socket, subprocess, tempfile, time
from pathlib import Path
APP=Path.home()/'.local/share/terra-sbc'
NODE='rspi2'
VERSION='1.1.1'
POOL='stratum+tcp://verus.farm:9999'
UNIT='terra-sbc.service'
RUNTIME=Path('/run/user')/str(os.getuid())/'terra-sbc'
STATUS=RUNTIME/'status.json'
class GuardError(ValueError):pass

def model():
    return Path('/proc/device-tree/model').read_bytes().rstrip(b'\0').decode()
def scope():
    if os.geteuid()==0 or pwd.getpwuid(os.getuid()).pw_name!='terrakot' or socket.gethostname()!=NODE or 'Raspberry Pi 5 Model B' not in model() or os.uname().machine!='aarch64':
        raise GuardError('Pilot wyłącznie zwykły użytkownik, rspi2, Raspberry Pi 5 Model B, aarch64.')
def runtime():
    p=RUNTIME.parent
    if p.is_symlink() or not p.is_dir() or p.stat().st_uid!=os.getuid():raise GuardError('Brak prywatnego katalogu runtime systemd.')
    RUNTIME.mkdir(mode=0o700,exist_ok=True)
    if RUNTIME.is_symlink() or RUNTIME.stat().st_uid!=os.getuid() or RUNTIME.stat().st_mode & 0o077:raise GuardError('Nieprywatny runtime SBC.')
def atom(path,data):
    fd,name=tempfile.mkstemp(prefix='.terra-',dir=path.parent)
    try:
        with os.fdopen(fd,'w') as f:os.fchmod(f.fileno(),0o600);json.dump(data,f);f.write('\n');f.flush();os.fsync(f.fileno())
        os.replace(name,path)
    finally:Path(name).unlink(missing_ok=True)
def regular(path):
    if path.is_symlink() or not path.is_file():raise GuardError('Nieznany plik: '+str(path))
    return path
def sha(path):
    h=hashlib.sha256()
    with regular(path).open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''):h.update(b)
    return h.hexdigest()
def load(path):return json.loads(regular(path).read_text())
def valid_wallet(value):
    return bool(re.fullmatch(r'R[1-9A-HJ-NP-Za-km-z]{33}',value or ''))
def cfg():
    scope();c=load(APP/'config.json')
    if c.get('node')!=NODE or not valid_wallet(c.get('wallet')) or c.get('pool')!=POOL or type(c.get('threads')) is not int or not 1<=c['threads']<=4 or c.get('version')!=VERSION or not re.fullmatch('[a-f0-9]{64}',c.get('binary_sha256','')):
        raise GuardError('Nieznana konfiguracja pilota.')
    return c
def sensor():
    zones=Path('/sys/class/thermal').glob('thermal_zone*')
    temps=[]
    for z in zones:
        if (z/'type').read_text().strip()=='cpu-thermal':
            temps.append(int((z/'temp').read_text())/1000)
    if len(temps)!=1 or not 0<temps[0]<120:raise GuardError('Niepotwierdzony czujnik CPU.')
    res=subprocess.run(['vcgencmd','get_throttled'],capture_output=True,check=True,text=True,timeout=3)
    m=re.fullmatch(r'throttled=0x([0-9a-fA-F]+)',res.stdout.strip())
    if not m:raise GuardError('Niepotwierdzony stan zasilania.')
    raw=int(m[1],16)
    if raw & ~0xF000F:raise GuardError('Nieznane flagi throttlingu.')
    policy=Path('/sys/devices/system/cpu/cpufreq/policy0')
    try:
        cur=int((policy/'scaling_cur_freq').read_text());maximum=int((policy/'scaling_max_freq').read_text())
    except (ValueError,OSError):cur=maximum=None
    return {'cpu_temp_c':temps[0],'throttled':raw,'throttled_current':raw&0xF,'throttled_history':(raw>>16)&0xF,'cpu_cur_khz':cur,'cpu_max_khz':maximum}
def userctl(*args,check=True):
    return subprocess.run(['systemctl','--user',*args],capture_output=True,text=True,check=check,timeout=15)
