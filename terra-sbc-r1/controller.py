"""Independent, conservative Pi-5 miner supervisor; no root / clock changes."""
import collections, json, os, re, signal, subprocess, sys, threading, time
from common import APP,NODE,VERSION,STATUS,runtime,atom,cfg,load,regular,sensor,sha,scope,model,GuardError
UP=68.0;DOWN=72.0;STOP=75.0;RESUME=60.0
SAMPLE=5;RAMP=120;REDUCE=10;COOLDOWN=120
class Policy:
    def __init__(self,max_threads):
        self.max=max_threads;self.n=0;self.cool_until=0;self.since=None;self.last_reduce=-1000000;self.heat=collections.deque();self.latch=None
    def tick(self,t,armed,s):
        if not armed:self.n=0;self.since=None;return 'OBSERVE_ONLY'
        if self.latch:self.n=0;return 'SAFETY_LOCKOUT'
        if s is None:self.n=0;self.latch='SENSOR_FAILURE';return 'SENSOR_FAILURE'
        if s['throttled_current']:
            self.n=0;self.latch='POWER_OR_THROTTLE';return 'POWER_OR_THROTTLE'
        v=s['cpu_temp_c']
        if v>=STOP:
            if self.n:
                self.heat.append(t)
                while self.heat and t-self.heat[0]>1800:self.heat.popleft()
                if len(self.heat)>=3:self.latch='REPEATED_THERMAL_STOP'
            self.n=0;self.cool_until=max(self.cool_until,t+COOLDOWN);self.since=None
            return 'THERMAL_STOP'
        if self.n==0:
            limit=RESUME if self.cool_until else UP
            if t<self.cool_until or v>=limit:self.since=None;return 'COOLING' if self.cool_until else 'WAIT_SAFE'
            if self.since is None:self.since=t
            if t-self.since>=30:
                self.n=1;self.since=None;self.cool_until=0;return 'START'
            return 'WAIT_STABLE'
        if v>=DOWN:
            self.since=None
            if t-self.last_reduce>=REDUCE:
                self.last_reduce=t
                if self.n>1:self.n-=1;return 'REDUCE'
                self.n=0;self.cool_until=t+COOLDOWN;return 'MINIMUM_TOO_HOT'
            return 'HOLD_HOT'
        if v>=UP:self.since=None;return 'HOLD'
        if self.n>=self.max:return 'MAX_THREADS'
        if self.since is None:self.since=t
        if t-self.since>=RAMP:self.n+=1;self.since=None;return 'INCREASE'
        return 'RAMP_WAIT'
class Child:
    def __init__(self):
        self.p=None;self.threads=0;self.reader=None;self.lock=threading.Lock();self.hash=None;self.hash_at=None
    def collect(self,p):
        for line in p.stdout:
            print(line.rstrip(),flush=True)
            m=re.search(r'\bTotal:\s*([0-9]+(?:\.[0-9]+)?)\s*(kH|MH|H)/s\b',line,re.I)
            if m:
                v=float(m[1])*{'h':1e-6,'kh':1e-3,'mh':1}[m[2].lower()]
                with self.lock:
                    if self.p is p:self.hash=v;self.hash_at=time.time()
    def stop(self):
        p=self.p
        if p:
            if p.poll() is None:
                p.terminate()
                try:p.wait(5)
                except subprocess.TimeoutExpired:p.kill();p.wait()
            if self.reader:self.reader.join(timeout=2)
            if p.stdout:p.stdout.close()
        self.p=None;self.reader=None;self.threads=0
        with self.lock:self.hash=None;self.hash_at=None
    def change(self,n,c):
        if self.p is not None and self.threads==n and self.p.poll() is None:return
        self.stop()
        if not n:return
        binary=APP/'primo-arm-miner'
        if sha(binary)!=c['binary_sha256']:raise GuardError('Niezgodna binarka.')
        self.p=subprocess.Popen([str(binary),'-a','verus','-o',c['pool'],'-u',c['wallet']+'.'+NODE,'-p','x','-t',str(n)],cwd=APP,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,errors='replace',bufsize=1)
        self.threads=n
        self.reader=threading.Thread(target=self.collect,args=(self.p,),daemon=True);self.reader.start()
def main():
    c=cfg();runtime();policy=Policy(c['threads']);child=Child();starts=0
    done=threading.Event()
    for sig in (signal.SIGTERM,signal.SIGINT):signal.signal(sig,lambda *_:done.set())
    try:
        while not done.is_set():
            t=time.monotonic();now=time.time();error=None
            armed=(APP/'armed').is_file() and not (APP/'armed').is_symlink()
            if (APP/'safety-lock.json').exists():
                policy.latch=load(APP/'safety-lock.json')['reason']
            elif policy.latch:
                policy.latch=None;policy.since=None
            try:s=sensor()
            except (OSError,ValueError,subprocess.SubprocessError) as e:s=None;error=str(e)[:160]
            if child.p and child.p.poll() is not None and child.threads:
                policy.latch='MINER_EXIT'
            reason=policy.tick(t,armed,s)
            if policy.latch:
                if not (APP/'safety-lock.json').exists():atom(APP/'safety-lock.json',{'reason':policy.latch,'at':now})
                (APP/'armed').unlink(missing_ok=True);armed=False;policy.n=0;reason='SAFETY_LOCKOUT'
            old=child.p
            try:child.change(policy.n,c)
            except (OSError,ValueError,subprocess.SubprocessError) as e:
                child.stop();policy.n=0;policy.latch='MINER_START_FAILURE'
                atom(APP/'safety-lock.json',{'reason':policy.latch,'at':now});(APP/'armed').unlink(missing_ok=True)
                armed=False;reason='SAFETY_LOCKOUT';error=str(e)[:160]
            if child.p is not None and child.p is not old:starts+=1
            with child.lock:
                h=child.hash if child.hash_at and 0<=time.time()-child.hash_at<=90 else None
            atom(STATUS,dict(node=NODE,model=model(),release='sbc-r1',miner_version=VERSION,updated_at=time.time(),controller_pid=os.getpid(),armed=armed,reason=reason,active_threads=child.threads if child.p and child.p.poll() is None else 0,max_threads=c['threads'],miner_pid=child.p.pid if child.p and child.p.poll() is None else None,hashrate_mhs=h,miner_starts=starts,lockout=policy.latch,error=error,**(s or {})))
            done.wait(max(0,SAMPLE-(time.monotonic()-t)))
    finally:
        child.stop()
if __name__=='__main__':main()
