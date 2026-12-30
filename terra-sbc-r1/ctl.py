"""Local and narrowly scoped SSH commands, no sudo or arbitrary execution."""
import argparse, json, os, subprocess, sys, time
from common import APP,NODE,UNIT,VERSION,STATUS,atom,cfg,load,model,sensor,userctl,GuardError
def report():
    state={}
    try:state=load(STATUS)
    except (OSError,ValueError):pass
    active=userctl('is-active',UNIT,check=False).stdout.strip()=='active'
    if not active or not 0<=time.time()-state.get('updated_at',0)<=20:
        state={'node':NODE,'model':model(),'release':'sbc-r1','miner_version':VERSION,'reason':'STALE_OR_STOPPED','active_threads':None,'armed':None}
    return dict(state,service_active=active,enabled=userctl('is-enabled',UNIT,check=False).stdout.strip()=='enabled')
def main():
    a=argparse.ArgumentParser();a.add_argument('action',choices=['status','start','stop','restart','unlock-local']);args=a.parse_args();cfg()
    if args.action=='status':print(json.dumps(report()));return
    if args.action=='stop':
        (APP/'armed').unlink(missing_ok=True)
        for _ in range(20):
            r=report()
            if r.get('service_active') and r.get('reason')!='STALE_OR_STOPPED' and not r.get('armed') and r.get('active_threads')==0:
                print(json.dumps({'message':'Miner rozbrojony i zatrzymany.'}));return
            time.sleep(.5)
        raise GuardError('Niepotwierdzony stop; sprawdź status usługi.')
    if args.action=='unlock-local':
        if not sys.stdin.isatty() or os.environ.get('SSH_CONNECTION'):raise GuardError('Wyłącznie lokalny terminal, po usunięciu przyczyny.')
        s=sensor()
        if s['cpu_temp_c']>=60 or s['throttled_current'] or report().get('active_threads'):raise GuardError('Niebezpieczne warunki.')
        if input('Po fizycznym sprawdzeniu wpisz ODBLOKUJ-rspi2: ')!='ODBLOKUJ-rspi2':raise GuardError('Anulowano.')
        (APP/'armed').unlink(missing_ok=True);(APP/'safety-lock.json').unlink(missing_ok=True)
        print(json.dumps({'message':'Odblokowano; pozostaje rozbrojony.'}));return
    if (APP/'safety-lock.json').exists():raise GuardError('Aktywna blokada; wymagana lokalna kontrola.')
    s=sensor()
    if s['cpu_temp_c']>=68 or s['throttled_current']:raise GuardError('Niepotwierdzone warunki bezpiecznego startu.')
    if args.action=='start':
        userctl('start',UNIT)
        if userctl('is-active',UNIT,check=False).stdout.strip()!='active':raise GuardError('Kontroler nie działa.')
        atom(APP/'armed',{'at':time.time()})
    elif args.action=='restart':
        userctl('restart',UNIT)
    print(json.dumps({'message':'Kontroler uruchomiony; kopanie tylko po stabilnych próbkach i zgodzie.'}))
if __name__=='__main__':
    try:main()
    except (OSError,ValueError,subprocess.SubprocessError) as e:print('BLAD:',e,file=sys.stderr);sys.exit(1)
