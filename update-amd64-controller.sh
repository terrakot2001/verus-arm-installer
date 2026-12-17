#!/usr/bin/env bash
set -Eeuo pipefail
base="$HOME/.local/share/terra-verus-amd64"
[[ -f "$base/controller.py" && $(id -u) != 0 ]]
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
cat > "$tmp" <<'PY'
import os,time,subprocess,json,signal
from pathlib import Path
BASE=Path(__file__).parent
child=None
mode=()
last=None
def stop():
 global child,mode
 if child is not None:
  child.terminate()
  try: child.wait(timeout=2)
  except subprocess.TimeoutExpired: child.kill(); child.wait()
 child=None; mode=()
def shutdown(*args):
 stop(); raise SystemExit(0)
signal.signal(signal.SIGTERM,shutdown)
signal.signal(signal.SIGINT,shutdown)
def read():
 data={}
 for chip in ('k10temp-*','corsairpsu-*'):
  data.update(json.loads(subprocess.check_output(['sensors','-j',chip],timeout=3)))
 cpu=next(v for k,v in data.items() if k.startswith('k10temp-'))
 psu=next(v for k,v in data.items() if k.startswith('corsairpsu-'))
 temp=float(cpu['Tctl']['temp1_input'])
 vrm=float(psu['vrm temp']['temp1_input'])
 stats={}
 for line in Path('/proc/stat').read_text().splitlines():
  f=line.split()
  if f[0].startswith('cpu') and f[0][3:].isdigit():
   a=list(map(int,f[1:9])); stats[int(f[0][3:])]=(sum(a),a[3]+a[4])
 return temp,vrm,stats,psu['power total']['power1_input'],psu['psu fan']['fan1_input']
def start(cpus):
 global child,mode
 child=subprocess.Popen(['taskset','-c',','.join(map(str,cpus)),str(BASE/'ccminer'),'-a','verus','-o','stratum+tcp://verus.farm:9999','-u','RDhezf1xGKWWG8dxMKRcUhF6E5JZe2Erox.Ryzen5950X','-p','x','-t',str(len(cpus))])
 mode=cpus
 print('Mining CPUs:',cpus,flush=True)
def topology():
 for i in range(16):
  s=Path(f'/sys/devices/system/cpu/cpu{i}/topology/thread_siblings_list').read_text().strip()
  if s!=f'{i},{i+16}': raise RuntimeError('Unexpected CPU topology: '+s)
topology()
candidate=(); since=time.monotonic(); hot=False; report=0; next_adjust=0; initial=True; count_candidate=None; count_since=0
try:
 while True:
  try:
   t,v,stats,watts,rpm=read()
   if t>=85 or v>=65: hot=True
   if t<70 and v<60: hot=False
   if child and child.poll() is not None: stop(); last=None; next_adjust=time.monotonic()+10
   if last is None: last=stats; time.sleep(2); continue
   loads={}
   for i in range(32):
    total=stats[i][0]-last[i][0]; idle=stats[i][1]-last[i][1]
    loads[i]=100*(1-idle/total) if total>0 else 100
   last=stats
   # Idle scheduling yields to ordinary tasks; on occupied mining cores
   # inspect SMT sibling as additional contention signal.
   game=False
   for p in Path('/proc').glob('[0-9]*/cmdline'):
    try:
     cmd=p.read_bytes().lower()
     if any(x in cmd for x in (b'pathofexile',b'pressure-vessel',b'gamescope',b'proton waitforexitandrun')): game=True; break
    except OSError: pass
   limit=2 if game else 8
   if t>=75 or v>=62: limit=min(limit,2)
   # Subtract miner CPU time globally to estimate foreground demand.
   busy=sum(loads.values())/100
   # Conservative: count miner cores as busy too, preserving extra headroom.
   limit=min(limit,max(0,int(16-busy-3)))
   eligible=[i for i in range(8,16) if loads[i+16]<10 and (i in mode or loads[i]<15)]
   target=tuple(sorted(sorted(eligible,key=lambda i:(i not in mode,loads[i+16],-i))[:limit])) if not hot else ()
   if target!=candidate: candidate=target; since=time.monotonic()
   if time.monotonic()-report>=30:
    reason='thermal stop' if hot else 'no free cores' if not target else 'waiting for next adjustment' if target!=mode else 'mining'
    print(f'Status: CPU={t:.1f}C PSU={v:.1f}C DC={watts:.0f}W fan={rpm:.0f}RPM game={game} active={mode} target={target} reason={reason}',flush=True)
    report=time.monotonic()
   now=time.monotonic()
   if hot or not target:
    if mode: stop()
    next_adjust=now+10
   elif mode and len(target)==len(mode) and target!=mode:
    # Change affinity of all miner threads without reconnecting.
    subprocess.run(['taskset','-apc',','.join(map(str,target)),str(child.pid)],check=True,stdout=subprocess.DEVNULL,timeout=3)
    mode=target
   elif not mode and now>=next_adjust:
    start(target[:2])
    initial=False
    next_adjust=now+10
    count_candidate=None
   elif mode and len(target)!=len(mode):
    count=len(target)
    if count!=count_candidate:
     count_candidate=count; count_since=now
    # Thermal and gaming caps take precedence over restart hysteresis.
    urgent=len(mode)>limit
    if urgent or (now>=next_adjust and now-count_since>=(20 if count<len(mode) else 60)):
     stop(); start(target); next_adjust=now+10; count_candidate=None
   else:
    count_candidate=None
  except (OSError,ValueError,KeyError,StopIteration,subprocess.SubprocessError) as e:
   stop(); last=None; candidate=(); next_adjust=time.monotonic()+10; print('Sensor fail-safe:',e,flush=True)
  time.sleep(2)
finally: stop()
PY
python3 -m py_compile "$tmp"
systemctl --user stop terra-verus-amd64
cp "$base/controller.py" "$base/controller.py.bak.$(date +%s)"
install -m 644 "$tmp" "$base/controller.py"
systemctl --user start terra-verus-amd64
