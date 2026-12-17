#!/usr/bin/env bash
set -Eeuo pipefail
[[ $(id -u) != 0 && $(uname -m) == x86_64 ]] || { echo 'Run as desktop user on x86_64, not root'; exit 1; }
for c in python3 curl systemctl taskset sensors nvidia-smi; do command -v "$c" >/dev/null || { echo "Missing: $c"; exit 1; }; done
grep -qw avx2 /proc/cpuinfo
base="$HOME/.local/share/terra-verus-amd64"
unit="$HOME/.config/systemd/user/terra-verus-amd64.service"
mkdir -p "$base" "$(dirname "$unit")"
[[ ! -e "$unit" ]] || { echo 'Existing installation: review/remove unit first'; exit 1; }
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
curl -fsSL https://api.github.com/repos/Oink70/ccminer-verus/releases/tags/v3.8.4-vh2.3-oink -o "$tmp/release.json"
python3 - "$tmp/release.json" "$tmp" "${ASSET:-}" <<'PY'
import json,sys,pathlib,re
r=json.load(open(sys.argv[1])); p=pathlib.Path(sys.argv[2])
a=[x for x in r['assets'] if re.search('avx2',x['name'],re.I) and not re.search('win|exe|arm|sha|sig|zip|tar',x['name'],re.I)]
if sys.argv[3]: a=[x for x in a if x['name']==sys.argv[3]]
if len(a)!=1:
 print('Choose exact Linux AVX2 binary with ASSET=... from:',*[x['name'] for x in r['assets']],sep='\n'); sys.exit(1)
x=a[0]; d=x.get('digest') or ''
if not re.fullmatch('sha256:[0-9a-f]{64}',d): sys.exit('No upstream SHA256 digest; refusing download')
p.joinpath('url').write_text(x['browser_download_url'])
p.joinpath('digest').write_text(d[7:]+'  miner\n')
PY
curl -fsSL "$(cat "$tmp/url")" -o "$tmp/miner"
(cd "$tmp"; sha256sum -c digest)
chmod 755 "$tmp/miner"
"$tmp/miner" --version
install -m 755 "$tmp/miner" "$base/ccminer"
cat > "$base/controller.py" <<'PY'
import os,time,subprocess,json,signal
from pathlib import Path
BASE=Path(__file__).parent
child=None
mode=0
last=None
def stop():
 global child,mode
 if child is not None:
  child.terminate()
  try: child.wait(timeout=2)
  except subprocess.TimeoutExpired: child.kill(); child.wait()
 child=None; mode=0
def shutdown(*args):
 stop(); raise SystemExit(0)
signal.signal(signal.SIGTERM,shutdown)
signal.signal(signal.SIGINT,shutdown)
def read():
 data=json.loads(subprocess.check_output(['sensors','-j'],timeout=3))
 cpu=next(v for k,v in data.items() if k.startswith('k10temp-'))
 psu=next(v for k,v in data.items() if k.startswith('corsairpsu-'))
 temp=float(cpu['Tctl']['temp1_input'])
 vrm=float(psu['vrm temp']['temp1_input'])
 gpu=int(subprocess.check_output(['nvidia-smi','--query-gpu=utilization.gpu','--format=csv,noheader,nounits'],timeout=3).decode().splitlines()[0])
 game=False
 for p in Path('/proc').glob('[0-9]*/cmdline'):
  try:
   cmd=p.read_bytes().lower()
   if b'pathofexile' in cmd or b'pressure-vessel' in cmd or b'gamescope' in cmd or b'proton waitforexitandrun' in cmd: game=True; break
  except OSError: pass
 fields=list(map(int,Path('/proc/stat').read_text().splitlines()[0].split()[1:9]))
 total=sum(fields); idle=fields[3]+fields[4]
 ticks=0
 if child and child.poll() is None:
  try:
   f=Path(f'/proc/{child.pid}/stat').read_text().rsplit(')',1)[1].split()
   ticks=int(f[11])+int(f[12])
  except OSError: pass
 return temp,vrm,gpu,game,total,idle,ticks
def start(n):
 global child,mode
 cpus={4:'12-15',8:'8-15'}[n]
 child=subprocess.Popen(['taskset','-c',cpus,str(BASE/'ccminer'),'-a','verus','-o','stratum+tcp://verus.farm:9999','-u','RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox.Ryzen5950X','-p','x','-t',str(n)])
 mode=n
 print('Mining threads:',n,flush=True)
candidate=0; since=time.monotonic(); hot=False
try:
 while True:
  try:
   t,v,g,game,total,idle,ticks=read()
   busy=100
   if last and total>last[0] and ticks>=last[2]:
    busy=max(0,100*(total-last[0]-(idle-last[1])-(ticks-last[2]))/(total-last[0]))
   last=(total,idle,ticks)
   if t>=85 or v>=65: hot=True
   if t<70 and v<60: hot=False
   target=0 if hot or game or g>=30 or busy>=35 else 4 if t>=75 or g>=10 or busy>=12 else 8
   if child and child.poll() is not None: stop(); last=None; since=time.monotonic()
   if target!=candidate: candidate=target; since=time.monotonic()
   if target<mode or (target>mode and time.monotonic()-since>=60):
    stop(); last=None
    if target: start(target)
  except (OSError,ValueError,KeyError,StopIteration,subprocess.SubprocessError) as e:
   stop(); last=None; candidate=0; since=time.monotonic(); print('Sensor fail-safe:',e,flush=True)
  time.sleep(2)
finally: stop()
PY
python3 -m py_compile "$base/controller.py"
cat > "$unit" <<'UNIT'
[Unit]
Description=Terra Verus AMD64 adaptive CPU miner
[Service]
ExecStart=/usr/bin/python3 %h/.local/share/terra-verus-amd64/controller.py
Nice=19
CPUWeight=idle
CPUSchedulingPolicy=idle
NoNewPrivileges=yes
Restart=on-failure
RestartSec=10
[Install]
WantedBy=default.target
UNIT
systemctl --user daemon-reload
echo 'Installed, not started. Review controller and run: systemctl --user enable --now terra-verus-amd64.service'
