#!/usr/bin/env bash
# Terra Verus ARM test.8 – benchmark-only CPU affinity experiment, Primo ARM Miner 1.1.1.
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PrimoLab (primolab.dev) – upstream GPL-3.0-or-later.
# Nie modyfikuje uslug verus.service ani openport-verus.service.
set -Eeuo pipefail
umask 077
export LC_ALL=C
SVC=verus-miner.service
BIN=''
STATE=/var/lib/terra-verus-test
MODE=${1:-status}
BENCH_SECONDS=${BENCH_SECONDS:-60}
TEMP_LIMIT=${TEMP_LIMIT:-80}
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
log(){ printf '\n[Terra] %s\n' "$*"; }
if [[ $MODE == --help || $MODE == -h ]]; then
 cat <<'HELP'
 sudo bash terra-verus-test8.sh bench     # CPU affinity comparison; no compilation or replacement
 sudo bash terra-verus-test8.sh status    # inspect current installation
 Optional: BENCH_SECONDS=60 (30..300), TEMP_LIMIT=80.
 This experiment never installs a binary. Use podmien-verus-miner.sh for test.6.
 Uses the current installed Primo binary; three mining threads.
HELP
 exit 0
fi
[[ $EUID == 0 ]] || fail 'Uruchom przez sudo lub jako root.'
[[ $MODE =~ ^(bench|status)$ ]] || fail 'test.8: tylko bench lub status; brak podmiany.'
[[ $(uname -m) == aarch64 ]] || fail 'Wymagany Linux ARM64 (aarch64).'
command -v systemctl >/dev/null || fail 'Brak systemd.'
[[ $(systemctl show -p LoadState --value "$SVC") == loaded ]] || fail "Brak $SVC"
# Discover the executable from the dedicated miner service, never from PATH.
# Only allow the two known managed install locations; reject wrapper or multi-command units.
EXEC_SPEC=$(systemctl show -p ExecStart --value "$SVC")
[[ $EXEC_SPEC =~ ^\{[[:space:]]path=([^[:space:];]+)[[:space:]]\; ]] || fail 'Nie rozpoznano ExecStart uslugi minera.'
BIN=${BASH_REMATCH[1]}
[[ $EXEC_SPEC != *'} {'* ]] || fail 'Wiele polecen ExecStart – odmowa podmiany.'
case "$BIN" in
  /opt/verus-arm/primo-arm-miner) ;;
  /usr/local/bin/primo-arm-miner) STATE=/var/lib/terra-verus-test-local ;;
  *) fail "Nieobslugiwana sciezka ExecStart: $BIN" ;;
esac
[[ -f $BIN && ! -L $BIN && -x $BIN && $(readlink -f -- "$BIN") == "$BIN" ]] || fail "Brak zwyklej wykonywalnej binarki: $BIN"
# Replacement as root must not trust a path writable by a non-root account.
for p in "$BIN" "$(dirname "$BIN")" "$(dirname "$(dirname "$BIN")")" /; do
  [[ $(stat -c %u -- "$p") == 0 ]] || fail "Sciezka nie nalezy do root: $p"
  perms=$(stat -c %a -- "$p")
  (( (8#$perms & 0022) == 0 )) || fail "Sciezka zapisywalna przez grupe/innych: $p"
done
SERVICE_USER=$(systemctl show -p User --value "$SVC")
SERVICE_USER=${SERVICE_USER:-root}
show_status(){
  printf 'Binarka: %s\nUzytkownik uslugi: %s\n' "$BIN" "$SERVICE_USER"
  if [[ $SERVICE_USER == root ]]; then
    "$BIN" -V || true
  else
    runuser -u "$SERVICE_USER" -- "$BIN" -V || true
  fi
  local p
  p=$(systemctl show -p MainPID --value "$SVC")
  if [[ $p =~ ^[1-9][0-9]*$ ]]; then
    printf 'PID: %s | exe: %s\n' "$p" "$(readlink "/proc/$p/exe" || true)"
  fi
  systemctl is-active "$SVC" || true
  systemctl is-enabled "$SVC" || true
  sha256sum "$BIN"
  for unit in verus.service openport-verus.service; do
    printf '%s: ' "$unit"; systemctl is-active "$unit" || true
  done
  printf 'Logi i kopie: %s\n' "$STATE"
}
[[ $MODE != status ]] || { show_status; exit 0; }
[[ ! -L $STATE ]] || fail "Katalog stanu jest dowiazaniem."
install -d -o root -g root -m 700 "$STATE"
[[ ! -L $STATE/lock ]] || fail 'Nieprawidlowy plik blokady.'
exec 9>"$STATE/lock"; flock -n 9 || fail 'Inna operacja Terra jest uruchomiona.'
verify_process(){
  local p
  systemctl is-active --quiet "$SVC" || return 1
  p=$(systemctl show -p MainPID --value "$SVC")
  [[ $p =~ ^[1-9][0-9]*$ ]] && [[ $(readlink -f "/proc/$p/exe" 2>/dev/null) == "$BIN" ]]
}
[[ $BENCH_SECONDS =~ ^[1-9][0-9]{0,2}$ && $TEMP_LIMIT =~ ^[1-9][0-9]$ ]] || fail 'Nieprawidlowe parametry.'
(( BENCH_SECONDS>=30 && BENCH_SECONDS<=300 && TEMP_LIMIT>=50 && TEMP_LIMIT<=85 )) || fail 'Parametry poza zakresem.'
command -v python3 >/dev/null || fail 'Brak python3.'
verify_process || fail 'Miner musi aktualnie dzialac.'
[[ $("$BIN" -V 2>&1) =~ (^|[^0-9])1\.1\.1([^0-9]|$) ]] || fail 'Wymagany Primo 1.1.1.'
awk '/^CPU part[[:space:]]*:/ { n++; if (tolower($NF)!="0xd0b") bad=1 } END { exit !(n==4 && !bad) }' /proc/cpuinfo || fail 'Wymagane cztery rdzenie Cortex-A76.'
python3 -c 'import os,sys; sys.exit(0 if os.sched_getaffinity(0)=={0,1,2,3} else 1)' || fail 'Wymagane dostepne CPU 0-3.'
RUN=$(mktemp -d "$STATE/run-XXXXXXXX")
BUILD=$(mktemp -d /var/tmp/terra-affinity-XXXXXXXX)
BUILDER=terra-verus-build
if ! id "$BUILDER" >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$BUILDER"
fi
[[ $(id -u "$BUILDER") -ne 0 ]] || fail "Nieprawidlowy uzytkownik kompilacji."
chown "$BUILDER:$(id -gn "$BUILDER")" "$BUILD"
# Run the copied benchmark with the unprivileged account from previous tests.
STOPPED=0; SUCCESS=0
cleanup(){
  local rc=$?
  trap - EXIT INT TERM HUP
  if (( ! SUCCESS && STOPPED )); then
    log 'Test/przelaczenie nieudane – przywracam poprzedni stan.'
    systemctl reset-failed "$SVC" 2>/dev/null || true
    if ! systemctl start "$SVC"; then printf 'UWAGA: sprawdz journalctl -u %s\n' "$SVC" >&2; rc=1; fi
  fi
  rm -rf -- "$BUILD"
  printf '\nRaport i logi: %s\n' "$RUN"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
# Do not clone, build, install or modify any source/binary. Use a copy
# of the currently installed miner, with no wallet or pool configuration.
install -o root -g root -m 755 "$BIN" "$BUILD/miner"
sha256sum "$BIN" > "$RUN/binary.sha256"
"$BIN" -V > "$RUN/version-before.txt" 2>&1
# Keep the node and tunnel running. Only the dedicated miner is paused.
log 'Zatrzymuje TYLKO verus-miner na czas testu affinity.'
STOPPED=1; systemctl stop "$SVC"
log 'Benchmark affinity: auto i wszystkie cztery zestawy trzech rdzeni (dwie rundy).'
python3 - "$BUILD" "$RUN" "$BENCH_SECONDS" "$TEMP_LIMIT" "$BUILDER" <<'PY'
import pathlib, subprocess, time, sys, os, re, signal, statistics, csv
b,r=map(pathlib.Path,sys.argv[1:3]); secs,limit=map(int,sys.argv[3:5])
variants={'auto':None,'leave0':'1-3','leave1':'0,2,3','leave2':'0,1,3','leave3':'0-2'}
names=list(variants); rates={n:[] for n in names}
def parse_bench(s, secs):
 s=re.sub(r'\x1b\[[0-9;]*m','',s)
 if 'VerusHash 2.3' not in s or 'FAILED' in s: raise ValueError('wrong algorithm or self-test failure')
 parts=s.rsplit('=== Benchmark Summary ===',1)
 if len(parts)!=2: raise ValueError('missing Benchmark Summary')
 runtime=re.search(r'\bRuntime:\s*([0-9]+(?:\.[0-9]+)?)\s+seconds\b',parts[1],re.I)
 m=re.search(r'\bAverage Hashrate:\s*([0-9]+(?:\.[0-9]+)?)\s*([kKmMgG]?)H/s\b',parts[1],re.I)
 if not runtime or not m: raise ValueError('incomplete benchmark summary')
 elapsed=float(runtime.group(1))
 if abs(elapsed-secs)>max(5,secs*.15): raise ValueError(f'unexpected benchmark runtime: {elapsed}s')
 v,unit=m.groups(); h=float(v)*{'':1,'k':1e3,'m':1e6,'g':1e9}[unit.lower()]
 if h<=0: raise ValueError('nonpositive average hashrate')
 samples=re.findall(r'(?<!Average )\bHashrate:\s*([0-9]+(?:\.[0-9]+)?)\s*([kKmMgG]?)H/s\s*\(([0-9]+(?:\.[0-9]+)?) seconds\)',parts[0],re.I)
 if len(samples)<3: raise ValueError('too few periodic benchmark samples')
 return h,elapsed,len(samples)
def temp():
 vals=[]
 for z in pathlib.Path('/sys/class/thermal').glob('thermal_zone*/temp'):
  try:
   v=float(z.read_text()); v=v/1000 if abs(v)>1000 else v
   if 0<v<150: vals.append(v)
  except (OSError,ValueError): pass
 return max(vals) if vals else None
def cool():
 until=time.monotonic()+120
 while True:
  t=temp()
  if t is None: raise RuntimeError('No readable thermal sensor')
  if t<limit-5: return t
  if time.monotonic()>=until: raise RuntimeError('Board did not cool sufficiently')
  time.sleep(3)
def stop(p):
 if p.poll() is not None: return
 try: os.killpg(p.pid,signal.SIGTERM)
 except ProcessLookupError: return
 try: p.wait(timeout=12)
 except subprocess.TimeoutExpired:
  os.killpg(p.pid,signal.SIGKILL); p.wait(); raise RuntimeError('Benchmark forced stop')
# Lower privileges directly without a runuser signal-forwarding process.
import pwd
def interrupted(signum, frame):
 raise KeyboardInterrupt(f'Signal {signum}')
signal.signal(signal.SIGTERM,interrupted)
signal.signal(signal.SIGHUP,interrupted)
u=pwd.getpwnam(sys.argv[5])
def lower():
 os.setgroups([]); os.setgid(u.pw_gid); os.setuid(u.pw_uid)
with (r/'bench.tsv').open('w',newline='') as f:
 w=csv.writer(f,delimiter='\t'); w.writerow(['round','profile','H/s','start_C','peak_C'])
 for i in range(2):
  for n in (names if i==0 else names[::-1]):
   start=cool(); peak=start; path=r/f'bench-{i+1}-{n}.log'
   env={'PATH':'/usr/bin:/bin','HOME':str(b),'LC_ALL':'C','PRIMO_BENCH_VERUS_SOLVER':'9','PRIMO_DNS_FALLBACK':'0'}
   cmd=[str(b/'miner'),'--benchmark','-a','verus','-t','3','-N','5']
   if variants[n] is not None: cmd+=['--cpu-list',variants[n]]
   with path.open('w') as out:
    p=subprocess.Popen(cmd,cwd=b,env=env,stdout=out,stderr=subprocess.STDOUT,start_new_session=True,preexec_fn=lower)
    t0=time.monotonic()
    try:
     while time.monotonic()-t0<secs:
      if p.poll() is not None: raise RuntimeError(f'{n}: exited early ({p.returncode})')
      t=temp()
      if t is None or t>=limit: raise RuntimeError(f'{n}: temperature limit or sensor failure')
      peak=max(peak,t); time.sleep(1)
    finally: stop(p)
   s=path.read_text(errors='replace')
   try:
    if p.returncode!=0: raise ValueError(f'nonzero exit code {p.returncode}')
    h,elapsed,count=parse_bench(s,secs)
   except ValueError as e:
    print(f'{n}: {e}. Last log lines:\n'+'\n'.join(s.splitlines()[-15:]),flush=True)
    raise RuntimeError(f'{n}: invalid benchmark; see {path}') from e
   print(f'{n}: runtime={elapsed:.0f}s, {count} periodic samples, metric=Average Hashrate',flush=True)
   rates[n].append(h); w.writerow([i+1,n,round(h),round(start,1),round(peak,1)]); f.flush()
   print(f'{n}: {h/1e6:.4f} MH/s, peak {peak:.1f} C',flush=True)
   time.sleep(5)
med={n:statistics.median(v) for n,v in rates.items()}
winner=max(names,key=med.get)
delta=100*(med[winner]/med['auto']-1)
report='Metric: median of two 3-thread Benchmark Summary Average Hashrate results\n'
report+='\n'.join(f'{n} (CPU {variants[n] or "auto"}): {v/1e6:.4f} MH/s' for n,v in med.items())
report+=f'\nBest measured: {winner}; vs auto: {delta:+.2f}%\n'
report+='No settings changed. Repeat any apparent win before applying it.\n'
(r/'summary.txt').write_text(report); print(report,flush=True)

PY
systemctl start "$SVC"
verify_process || fail "Nie udalo sie wznowic starego minera."
SUCCESS=1
log "Benchmark test.8 skonczony. Nie zmieniono binarki ani konfiguracji."
cat "$RUN/summary.txt"
