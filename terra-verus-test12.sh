#!/usr/bin/env bash
# Terra Verus ARM test.12 – benchmark-only confirmation of existing test.11 binaries, Primo ARM Miner 1.1.1.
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
BENCH_SECONDS=${BENCH_SECONDS:-120}
TEMP_LIMIT=${TEMP_LIMIT:-80}
THREADS=3
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
log(){ printf '\n[Terra] %s\n' "$*"; }
if [[ $MODE == --help || $MODE == -h ]]; then
 cat <<'HELP'
 sudo bash terra-verus-test12.sh bench /var/lib/terra-verus-test-local/run-XXXXXXXX
 sudo bash terra-verus-test12.sh status
 Optional: BENCH_SECONDS=120 (60..300), TEMP_LIMIT=80.
 Reuses existing test.11 binaries, no build or installation.
 Three rounds, CPU 0,1,3; optional disassembly comparison.
HELP
 exit 0
fi
[[ $EUID == 0 ]] || fail 'Uruchom przez sudo lub jako root.'
[[ $MODE =~ ^(bench|status)$ ]] || fail 'test.12: tylko bench lub status; brak podmiany.'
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
[[ $# == 2 ]] || fail 'Podaj katalog raportu test.11 jako drugi argument.'
[[ $BENCH_SECONDS =~ ^[1-9][0-9]{1,2}$ && $TEMP_LIMIT =~ ^[1-9][0-9]$ ]] || fail 'Nieprawidlowe parametry.'
(( BENCH_SECONDS>=60 && BENCH_SECONDS<=300 && TEMP_LIMIT>=50 && TEMP_LIMIT<=85 )) || fail 'Parametry poza zakresem.'
OLD=$(realpath -e -- "$2") || fail 'Brak raportu test.11.'
[[ $(dirname -- "$OLD") == "$STATE" && $(basename -- "$OLD") =~ ^run-[A-Za-z0-9]+$ ]] || fail 'Nieprawidlowy katalog raportu.'
[[ $(stat -c %u "$OLD") == 0 && -f $OLD/settings.txt && -f $OLD/summary.txt ]] || fail 'Brak raportu test.11.'
grep -Fq 'pair-tables:' "$OLD/summary.txt" || fail 'To nie jest raport test.11.'
OLD_SRC=$(sed -n 's/^Source=//p' "$OLD/settings.txt")
[[ $OLD_SRC =~ ^/var/tmp/terra-verus-[A-Za-z0-9]+/source$ ]] || fail 'Nieprawidlowa sciezka zrodel.'
OLD_BUILD=$(dirname -- "$OLD_SRC")
[[ -d $OLD_BUILD/candidates ]] || fail 'Brak zachowanych binarek test.11.'
cmp -s "$BIN" "$OLD/previous" || fail 'Zainstalowany miner zmienil sie od test.11.'
grep -qw aes /proc/cpuinfo && grep -qw pmull /proc/cpuinfo || fail 'Brak AES lub PMULL.'
awk '/^CPU part[[:space:]]*:/ { n++; if (tolower($NF)!="0xd0b") bad=1 } END { exit !(n && !bad) }' /proc/cpuinfo || fail 'test.12 przeznaczony jest dla jednorodnych rdzeni Cortex-A76.'
verify_process || fail 'Miner musi aktualnie dzialac bezposrednio z oczekiwanej sciezki.'
[[ $MODE == bench || ( $SERVICE_USER != root && $(id -u "$SERVICE_USER") != 0 ) ]] || fail "Usluga pracuje jako root. Benchmark jest dozwolony, ale przed podmiana przenies usluge na nieuprzywilejowane konto."
[[ $("$BIN" -V 2>&1) =~ (^|[^0-9])1\.1\.1([^0-9]|$) ]] || fail "Wymagana baza 1.1.1; nie wykonuje downgrade."
# Avoid benchmarks competing with the full node: leave one logical CPU free.
CORES=$(nproc)
[[ -n $THREADS ]] || THREADS=$(( CORES>1 ? CORES-1 : 1 ))
[[ $THREADS == 3 && $CORES == 4 ]] || fail 'test.12 wymaga 4 rdzeni i THREADS=3.'
python3 -c 'import os,sys; sys.exit(0 if os.sched_getaffinity(0)=={0,1,2,3} else 1)' || fail 'Wymagane CPU 0-3.'
RUN=$(mktemp -d "$STATE/run-XXXXXXXX")
BUILD=$(mktemp -d /var/tmp/terra-confirm-XXXXXXXX)
BUILDER=terra-verus-build
if ! id "$BUILDER" >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$BUILDER"
fi
[[ $(id -u "$BUILDER") -ne 0 ]] || fail "Nieprawidlowy uzytkownik kompilacji."
chown "$BUILDER:$(id -gn "$BUILDER")" "$BUILD"
# Run candidate binaries and disassembly under the unprivileged build account.
as_builder(){ runuser -u "$BUILDER" -- env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$BUILD" LC_ALL=C "$@"; }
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
# Copy candidates as the unprivileged build account, not root.
# Recheck version; no installed binary or source tree changes.
as_builder mkdir -p "$BUILD/candidates" "$BUILD/bench"
for n in reference pair-tables; do
 as_builder cp -- "$OLD_BUILD/candidates/$n" "$BUILD/candidates/$n"
 as_builder test -f "$BUILD/candidates/$n"
 as_builder "$BUILD/candidates/$n" -V > "$RUN/version-$n.txt" 2>&1
 grep -Fq '1.1.1-terra-test.11' "$RUN/version-$n.txt" || fail "Nieoczekiwana wersja $n."
done
install -o "$BUILDER" -g "$(id -gn "$BUILDER")" -m 755 "$BIN" "$BUILD/candidates/baseline"
as_builder sha256sum "$BUILD/candidates/baseline" "$BUILD/candidates/reference" "$BUILD/candidates/pair-tables" > "$RUN/binaries.sha256"
printf 'Previous report: %s\n' "$OLD" > "$RUN/settings.txt"
if command -v objdump >/dev/null; then
 for n in reference pair-tables; do
  as_builder objdump -d --disassemble=verusclhash_port2_2_x2f_native_v23_js "$BUILD/candidates/$n" > "$RUN/disasm-$n.txt" 2> "$RUN/disasm-$n.err" || true
 done
 python3 - "$RUN" <<'PY'
import collections,pathlib,re,sys
r=pathlib.Path(sys.argv[1])
result=[]
for name in ('reference','pair-tables'):
 s=(r/f'disasm-{name}.txt').read_text(errors='replace')
 ins=re.findall(r'^\s*[0-9a-f]+:\s+[0-9a-f]{8}\s+([a-z][a-z0-9.]*)\b',s,re.M|re.I)
 c=collections.Counter(ins)
 result.append(f'{name}: static instructions={len(ins)}; '+', '.join(f'{k}={c[k]}' for k in ('ldr','ldp','ldur','add','lsl','br','nop')))
result.append('Static counts are not dynamic instruction counts or a speed measurement.')
(r/'disasm-summary.txt').write_text('\n'.join(result)+'\n')
print('\n'.join(result))
PY
fi
log 'Zatrzymuje TYLKO verus-miner na czas testu potwierdzajacego.'
STOPPED=1; systemctl stop "$SVC"
# Independent controlled benchmark, two rounds reversed, same thread count and solver.
# Run benchmarks unprivileged, offline, stop on excessive temperature or missing sensors.
log 'Benchmark potwierdzajacy: baseline, reference, pair-tables (trzy rundy).'
python3 - "$BUILD" "$RUN" "$THREADS" "$BENCH_SECONDS" "$TEMP_LIMIT" "$BUILDER" <<'PY'
import pathlib, subprocess, time, sys, os, re, signal, statistics, csv
b,r=map(pathlib.Path,sys.argv[1:3]); threads,secs,limit=map(int,sys.argv[3:6])
names=['baseline','reference','pair-tables']; rates={n:[] for n in names}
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
u=pwd.getpwnam(sys.argv[6])
def lower():
 os.setgroups([]); os.setgid(u.pw_gid); os.setuid(u.pw_uid)
with (r/'bench.tsv').open('w',newline='') as f:
 w=csv.writer(f,delimiter='\t'); w.writerow(['round','profile','H/s','start_C','peak_C'])
 # Recheck the reused candidate, then rotate order to balance position.
 for i in (-1,0,1,2):
  for n in (['pair-tables'] if i==-1 else names[i:]+names[:i]):
   checking=i==-1
   duration=120 if checking else secs
   start=cool(); peak=start; path=r/(f'selfcheck-{n}.log' if checking else f'bench-{i+1}-{n}.log')
   env={'PATH':'/usr/bin:/bin','HOME':str(b),'LC_ALL':'C','PRIMO_BENCH_VERUS_SOLVER':'9','PRIMO_DNS_FALLBACK':'0'}
   if checking: env.update(VERUS_X2='1',VERUS_FUSE='1',VERUS_X2_SELFTEST='1')
   cmd=[str(b/'candidates'/n),'--benchmark','-a','verus','-t',str(threads),'-N','5','--cpu-list','0,1,3']
   with path.open('w') as out:
    p=subprocess.Popen(cmd,cwd=b/'bench',env=env,stdout=out,stderr=subprocess.STDOUT,start_new_session=True,preexec_fn=lower)
    t0=time.monotonic()
    try:
     while time.monotonic()-t0<duration:
      if p.poll() is not None: raise RuntimeError(f'{n}: exited early ({p.returncode})')
      t=temp()
      if t is None or t>=limit: raise RuntimeError(f'{n}: temperature limit or sensor failure')
      peak=max(peak,t); time.sleep(1)
    finally: stop(p)
   s=path.read_text(errors='replace')
   try:
    if p.returncode!=0: raise ValueError(f'nonzero exit code {p.returncode}')
    h,elapsed,count=parse_bench(s,duration)
    if checking and 'VERUS_X2 selftest: comparing the x2 loop (fused,' not in s: raise ValueError('fused selftest not activated')
   except ValueError as e:
    print(f'{n}: {e}. Last log lines:\n'+'\n'.join(s.splitlines()[-15:]),flush=True)
    raise RuntimeError(f'{n}: invalid benchmark; see {path}') from e
   if checking:
    print(f'{n}: fused V2.3 vs x1 selfcheck OK, {elapsed:.0f}s, peak {peak:.1f} C',flush=True)
    continue
   print(f'{n}: runtime={elapsed:.0f}s, {count} periodic samples, metric=Average Hashrate',flush=True)
   rates[n].append(h); w.writerow([i+1,n,round(h),round(start,1),round(peak,1)]); f.flush()
   print(f'{n}: {h/1e6:.4f} MH/s, peak {peak:.1f} C',flush=True)
   time.sleep(5)
med={n:statistics.median(v) for n,v in rates.items()}
delta=100*(med['pair-tables']/med['baseline']-1)
improvement=100*(med['pair-tables']/med['reference']-1)
paired=[100*(a/b-1) for a,b in zip(rates['pair-tables'],rates['reference'])]
report='Metric: median of three benchmark summaries (rotating order)\n'
report+='\n'.join(f'{n}: {h/1e6:.4f} MH/s (runs: '+', '.join(f'{v/1e6:.3f}' for v in rates[n])+')' for n,h in med.items())
report+=f'\nPair-tables vs installed: {delta:+.2f}%; vs reference: {improvement:+.2f}%\n'
report+='Paired per-round changes vs reference: '+', '.join(f'{v:+.2f}%' for v in paired)+'\n'
report+='No installation. Pool share validation still required.\n'
(r/'summary.txt').write_text(report); print(report,flush=True)

PY
systemctl start "$SVC"
verify_process || fail "Nie udalo sie wznowic starego minera."
SUCCESS=1
log "Benchmark test.12 skonczony. Nie podmieniono binarki."
cat "$RUN/summary.txt"
