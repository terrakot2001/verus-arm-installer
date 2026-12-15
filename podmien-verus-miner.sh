#!/usr/bin/env bash
# Terra Verus ARM test.6 – eksperymentalny instalator Primo ARM Miner 1.1.1.
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2026 PrimoLab (primolab.dev) – upstream GPL-3.0-or-later.
# Nie modyfikuje uslug verus.service ani openport-verus.service.
set -Eeuo pipefail
umask 077
export LC_ALL=C
SVC=verus-miner.service
BIN=''
STATE=/var/lib/terra-verus-test
TAG=v1.1.1
COMMIT=a099bea0461395fc5439b68a0e4bf234686e2a83
MODE=${1:-status}
NO_FEE=${NO_FEE:-0}
JOBS=${JOBS:-2}
BENCH_SECONDS=${BENCH_SECONDS:-45}
TEMP_LIMIT=${TEMP_LIMIT:-80}
MAX_LOSS_PCT=${MAX_LOSS_PCT:-0}
THREADS=${THREADS:-}
HEALTH_SECONDS=${HEALTH_SECONDS:-90}
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
log(){ printf '\n[Terra] %s\n' "$*"; }
if [[ $MODE == --help || $MODE == -h ]]; then
 cat <<'HELP'
 sudo bash podmien-verus-miner.sh bench     # build, tests, A/B; no replacement
 sudo bash podmien-verus-miner.sh install   # build, tests, A/B, replace
 sudo bash podmien-verus-miner.sh status    # current binary and service
 sudo bash podmien-verus-miner.sh rollback  # restore original binary
 Optional: NO_FEE=1 (Verus only), JOBS=2, THREADS=3, BENCH_SECONDS=45,
 TEMP_LIMIT=80, MAX_LOSS_PCT=0, HEALTH_SECONDS=90.
 Source: PrimoLab/primo-arm-miner v1.1.1; local modification only.
HELP
 exit 0
fi
[[ $EUID == 0 ]] || fail 'Uruchom przez sudo lub jako root.'
[[ $MODE =~ ^(install|bench|status|rollback)$ ]] || fail 'Uzyj bench, install, status lub rollback.'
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
# Atomic replacement within the destination filesystem. Preserve old metadata.
replace_binary(){
  local src=$1 tmp
  tmp=$(mktemp "${BIN}.terra.XXXXXXXX") || return 1
  if ! cat "$src" > "$tmp" || ! chown --reference="$BIN" "$tmp" || ! chmod --reference="$BIN" "$tmp" || ! mv -fT -- "$tmp" "$BIN"; then
    rm -f -- "$tmp"; return 1
  fi
}
verify_process(){
  local p
  systemctl is-active --quiet "$SVC" || return 1
  p=$(systemctl show -p MainPID --value "$SVC")
  [[ $p =~ ^[1-9][0-9]*$ ]] && [[ $(readlink -f "/proc/$p/exe" 2>/dev/null) == "$BIN" ]]
}
# Keep a permanent pristine backup and never overwrite it on later attempts.
if [[ $MODE == rollback ]]; then
  [[ -f $STATE/original && -f $STATE/original.sha256 ]] || fail 'Brak oryginalnej kopii.'
  (cd "$STATE" && sha256sum -c original.sha256) || fail 'Kopia uszkodzona.'
  cp -p "$BIN" "$STATE/before-manual-rollback"
  systemctl stop "$SVC"
  if ! replace_binary "$STATE/original"; then systemctl start "$SVC" || true; fail 'Nie udalo sie przywrocic pliku.'; fi
  systemctl reset-failed "$SVC" 2>/dev/null || true
  if ! systemctl start "$SVC" || ! verify_process; then
    systemctl stop "$SVC" || true
    replace_binary "$STATE/before-manual-rollback" || fail 'Odtworzenie binarki nieudane; kopie sa w katalogu stanu.'
    systemctl reset-failed "$SVC" 2>/dev/null || true
    systemctl start "$SVC" || true
    fail 'Oryginal nie wystartowal; przywrocono stan sprzed rollback.'
  fi
  log 'Przywrocono oryginalnego minera.'; show_status; exit 0
fi
[[ $NO_FEE =~ ^[01]$ ]] || fail 'NO_FEE=0 lub 1.'
[[ $JOBS =~ ^[1-4]$ ]] || fail 'JOBS=1..4.'
[[ $BENCH_SECONDS =~ ^[0-9]+$ && $HEALTH_SECONDS =~ ^[0-9]+$ && $TEMP_LIMIT =~ ^[0-9]+$ && $MAX_LOSS_PCT =~ ^[0-9]+$ ]] || fail 'Nieprawidlowe parametry.'
(( BENCH_SECONDS>=30 && BENCH_SECONDS<=300 && HEALTH_SECONDS>=45 && HEALTH_SECONDS<=600 && TEMP_LIMIT>=50 && TEMP_LIMIT<=85 && MAX_LOSS_PCT<=10 )) || fail 'Parametry poza zakresem.'
grep -qw aes /proc/cpuinfo && grep -qw pmull /proc/cpuinfo || fail 'Brak AES lub PMULL.'
verify_process || fail 'Miner musi aktualnie dzialac bezposrednio z oczekiwanej sciezki.'
[[ $MODE == bench || ( $SERVICE_USER != root && $(id -u "$SERVICE_USER") != 0 ) ]] || fail "Usluga pracuje jako root. Benchmark jest dozwolony, ale przed podmiana przenies usluge na nieuprzywilejowane konto."
[[ $("$BIN" -V 2>&1) =~ (^|[^0-9])1\.1\.1([^0-9]|$) ]] || fail "Wymagana baza 1.1.1; nie wykonuje downgrade."
# Avoid benchmarks competing with the full node: leave one logical CPU free.
CORES=$(nproc)
[[ -n $THREADS ]] || THREADS=$(( CORES>1 ? CORES-1 : 1 ))
[[ $THREADS =~ ^[1-9][0-9]*$ ]] && (( THREADS<=CORES )) || fail 'Nieprawidlowa liczba watkow.'
RUN=$(mktemp -d "$STATE/run-XXXXXXXX")
BUILD=$(mktemp -d /var/tmp/terra-verus-XXXXXXXX)
BUILDER=terra-verus-build
if ! id "$BUILDER" >/dev/null 2>&1; then
  useradd --system --user-group --no-create-home --shell /usr/sbin/nologin "$BUILDER"
fi
[[ $(id -u "$BUILDER") -ne 0 ]] || fail "Nieprawidlowy uzytkownik kompilacji."
chown "$BUILDER:$(id -gn "$BUILDER")" "$BUILD"
# Root never runs the downloaded build/test code. Build sandbox is a separate unprivileged account,
# not a full security sandbox. Network access is needed for git clone.
as_builder(){ runuser -u "$BUILDER" -- env -i PATH=/usr/local/bin:/usr/bin:/bin HOME="$BUILD" LC_ALL=C "$@"; }
STOPPED=0; REPLACED=0; SUCCESS=0
cleanup(){
  local rc=$?
  trap - EXIT INT TERM HUP
  if (( ! SUCCESS && STOPPED )); then
    log 'Test/przelaczenie nieudane – przywracam poprzedni stan.'
    if (( REPLACED )); then
      systemctl stop "$SVC" || true
      if ! replace_binary "$RUN/previous"; then
        printf 'UWAGA: odtworz recznie %s/previous do %s\n' "$RUN" "$BIN" >&2; exit 1
      fi
    fi
    systemctl reset-failed "$SVC" 2>/dev/null || true
    if ! systemctl start "$SVC"; then printf 'UWAGA: sprawdz journalctl -u %s\n' "$SVC" >&2; rc=1; fi
  fi
  printf '\nRaport i logi: %s\nKatalog zrodel: %s\n' "$RUN" "$BUILD"
  exit "$rc"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP
# Preserve current binary and original, plus unit definition for diagnosis (may contain credentials).
cp -p "$BIN" "$RUN/previous"
if [[ ! -e $STATE/original ]]; then
  cp -p "$BIN" "$STATE/original"
  (cd "$STATE" && sha256sum original > original.sha256)
else
  (cd "$STATE" && sha256sum -c original.sha256) || fail 'Kopia oryginalu uszkodzona.'
fi
systemctl cat "$SVC" > "$RUN/service-before.txt"
"$BIN" -V > "$RUN/version-before.txt" 2>&1
journalctl -u "$SVC" -n 100 --no-pager > "$RUN/miner-before.log" || true
# install build tools only if not all required items exist
need=0
for p in git make clang-16 lld-16 python3 libcurl4-openssl-dev libjansson-dev build-essential ca-certificates; do
  [[ $(dpkg-query -W -f='${db:Status-Status}' "$p" 2>/dev/null || true) == installed ]] || need=1
done
if (( need )); then
  log 'Instaluje brakujace zaleznosci kompilacji.'
  apt-get update
  DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends git make clang-16 lld-16 python3 libcurl4-openssl-dev libjansson-dev ca-certificates build-essential
fi
command -v clang-16 >/dev/null && command -v clang++-16 >/dev/null && command -v ld.lld-16 >/dev/null || fail 'Brak kompletnego toolchain LLVM 16.'
{ clang-16 --version; clang++-16 --version; ld.lld-16 --version; } > "$RUN/toolchain.txt"
log 'Pobieram przypiete wydanie v1.1.1 (nie master).'
as_builder git clone --depth 1 --branch "$TAG" https://github.com/PrimoLab/primo-arm-miner.git "$BUILD/source" > "$RUN/clone.log" 2>&1 || { tail -n 20 "$RUN/clone.log"; fail 'Nie udalo sie pobrac zrodel.'; }
as_builder git -C "$BUILD/source" rev-parse HEAD > "$RUN/upstream-commit.txt"
[[ $(cat "$RUN/upstream-commit.txt") == "$COMMIT" ]] || fail "Nieoczekiwany commit zrodlowy."
# Explicit version/attribution, and optional source-level Verus-only fee change.
as_builder python3 - "$BUILD/source" "$NO_FEE" <<'PY'
import pathlib, re, sys
p=pathlib.Path(sys.argv[1]); nofee=sys.argv[2]=='1'
h=p/'include/miner.h'; s=h.read_text()
s,n=re.subn(r'(#define PACKAGE_VERSION\s+)"1\.1\.1"',r'\1"1.1.1-terra-test.6"',s)
if n!=1: raise SystemExit('Unexpected upstream version definition')
# PRIMO_LEGAL_LINE is used in help/version/startup. Keep all existing attribution.
s,n=re.subn(r'(#define PRIMO_LEGAL_LINE\s+")',r'\1Local modified Terra test build (not endorsed by PrimoLab). ',s)
if n!=1: raise SystemExit('Unexpected upstream attribution definition')
h.write_text(s)
if nofee:
 f=p/'src/dev_fee.cpp'; s=f.read_text()
 s,n=re.subn(r'(dev_fee_target_for_algo\(algo_t algo\)\s*\{)',r'\1\n    /* Terra local modification: no dev fee for Verus only. */\n    if (algo == ALGO_VERUS) return NULL;\n',s)
 if n!=1: raise SystemExit('Unexpected upstream fee implementation')
 f.write_text(s)
PY
as_builder git -C "$BUILD/source" diff > "$RUN/local.patch"
# Preserve source + licensing in the unprivileged build directory and record its location.
printf 'Toolchain=clang-16/lld-16\nTune=cortex-a53\nRandomX=0\nSource=%s\nNO_FEE=%s\nTHREADS=%s\n' "$BUILD/source" "$NO_FEE" "$THREADS" > "$RUN/settings.txt"
mkdir -p "$BUILD/candidates" "$BUILD/bench"; chown "$BUILDER:$(id -gn "$BUILDER")" "$BUILD/candidates" "$BUILD/bench"
# Experiment 2: match the validated Clang 16 toolchain. Both builds retain
# upstream A53 tuning and disable RandomX, as in test.5. Vary only PROFILE
# between candidates; this measures the A53 erratum flag/code layout effect.
# Compare generic with the previous test.5 generic build to estimate compiler effect.
build(){
 local tune=$1 profile
 case "$tune" in clang16-generic) profile=generic;; clang16-rk3588) profile=rk3588;; *) return 1;; esac
 as_builder bash -c 'cd "$1" && nice -n 15 make clean && nice -n 15 make -j"$2" CC=clang-16 CXX=clang++-16 PRIMO_LINKER=lld-16 PROFILE="$3" PRIMO_RANDOMX=0 PRIMO_MTUNE=cortex-a53 && cp primo-arm-miner "$4"' _ "$BUILD/source" "$JOBS" "$profile" "$BUILD/candidates/$tune" > "$RUN/build-$tune.log" 2>&1
}
for tune in clang16-generic clang16-rk3588; do
 log "Kompilacja $tune (stary miner nadal dziala)."
 build "$tune" || { tail -n 30 "$RUN/build-$tune.log"; fail "Kompilacja $tune nieudana."; }
done
# Test installed binary copied to unprivileged scratch; no config or wallet passed to tests.
install -o "$BUILDER" -g "$(id -gn "$BUILDER")" -m 755 "$RUN/previous" "$BUILD/candidates/baseline"
log 'Zatrzymuje TYLKO verus-miner na czas testow.'
STOPPED=1; systemctl stop "$SVC"
# Use public test harness for each actual candidate, not just the upstream original.
for tune in clang16-generic clang16-rk3588; do
 log "Test poprawnosci $tune."
 as_builder timeout --kill-after=10s 240s bash "$BUILD/source/tests/run_tests.sh" "$BUILD/candidates/$tune" > "$RUN/test-$tune.log" 2>&1 || { tail -n 30 "$RUN/test-$tune.log"; fail "Test $tune nieudany."; }
done
# Independent controlled benchmark, two rounds reversed, same thread count and solver.
# Run benchmarks unprivileged, offline, stop on excessive temperature or missing sensors.
log 'Benchmark A/B: stary miner, Clang16 generic, Clang16 rk3588 (dwie rundy).'
python3 - "$BUILD" "$RUN" "$THREADS" "$BENCH_SECONDS" "$TEMP_LIMIT" "$MAX_LOSS_PCT" "$BUILDER" "$MODE" <<'PY'
import pathlib, subprocess, time, sys, os, re, signal, statistics, csv
b,r=map(pathlib.Path,sys.argv[1:3]); threads,secs,limit,loss=map(int,sys.argv[3:7])
names=['baseline','clang16-generic','clang16-rk3588']; rates={n:[] for n in names}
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
u=pwd.getpwnam(sys.argv[7])
def lower():
 os.setgroups([]); os.setgid(u.pw_gid); os.setuid(u.pw_uid)
with (r/'bench.tsv').open('w',newline='') as f:
 w=csv.writer(f,delimiter='\t'); w.writerow(['round','profile','H/s','start_C','peak_C'])
 for i in range(2):
  for n in (names if i==0 else names[::-1]):
   start=cool(); peak=start; path=r/f'bench-{i+1}-{n}.log'
   env={'PATH':'/usr/bin:/bin','HOME':str(b),'LC_ALL':'C','PRIMO_BENCH_VERUS_SOLVER':'9','PRIMO_DNS_FALLBACK':'0'}
   cmd=[str(b/'candidates'/n),'--benchmark','-a','verus','-t',str(threads),'-N','5']
   with path.open('w') as out:
    p=subprocess.Popen(cmd,cwd=b/'bench',env=env,stdout=out,stderr=subprocess.STDOUT,start_new_session=True,preexec_fn=lower)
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
med={n:statistics.median(v) for n,v in rates.items()}; winner=max(names[1:],key=med.get); delta=100*(med[winner]/med['baseline']-1)
report='Metric: median of two Benchmark Summary Average Hashrate results\n'+'\n'.join(f'{n}: {h/1e6:.4f} MH/s' for n,h in med.items())+f'\nWinner among candidates: {winner}; raw change: {delta:+.2f}%\n'
(r/'summary.txt').write_text(report); print(report,flush=True)
if delta < -loss:
 print(f'Candidate slower by more than {loss}%: keeping original',flush=True)
 if sys.argv[8]=='install': raise RuntimeError('Candidate below installation threshold')
(r/'winner.txt').write_text(winner+'\n')
PY
if [[ $MODE == bench ]]; then
  systemctl start "$SVC"
  verify_process || fail "Nie udalo sie wznowic starego minera."
  SUCCESS=1
  log "Benchmark skonczony. Nie podmieniono binarki."
  cat "$RUN/summary.txt"
  exit 0
fi
WIN=$(cat "$RUN/winner.txt")
[[ $WIN =~ ^clang16-(generic|rk3588)$ ]] || fail 'Nieprawidlowy zwyciezca.'
# Copy the tested candidate before switching. Version check as unprivileged account.
as_builder "$BUILD/candidates/$WIN" -V > "$RUN/version-after.txt" 2>&1
grep -Fq '1.1.1-terra-test.6' "$RUN/version-after.txt" || fail 'Niepoprawny znacznik wersji.'
cp "$BUILD/candidates/$WIN" "$RUN/candidate"
sha256sum "$RUN/candidate" > "$RUN/candidate.sha256"
# Abort if another installer changed the existing binary during the build.
cmp -s "$RUN/previous" "$BIN" || fail 'Dotychczasowa binarka zmienila sie podczas kompilacji.'
log "Podmieniam binarke na $WIN. Konfiguracja uslugi bez zmian."
REPLACED=1; replace_binary "$RUN/candidate" || fail 'Podmiana nieudana.'
systemctl reset-failed "$SVC" 2>/dev/null || true
systemctl start "$SVC"
verify_process || fail 'Nowy proces nie wystartowal.'
INVOCATION=$(systemctl show -p InvocationID --value "$SVC")
[[ $INVOCATION =~ ^[0-9a-f]{32}$ ]] || fail "Brak InvocationID."
PID=$(systemctl show -p MainPID --value "$SVC")
RESTARTS=$(systemctl show -p NRestarts --value "$SVC")
for ((i=0;i<HEALTH_SECONDS;i+=5)); do
 sleep 5
 verify_process || fail 'Miner przestal dzialac.'
 [[ $(systemctl show -p MainPID --value "$SVC") == "$PID" && $(systemctl show -p NRestarts --value "$SVC") == "$RESTARTS" ]] || fail 'Miner nieoczekiwanie sie zrestartowal.'
 python3 - "$TEMP_LIMIT" <<'PY'
import pathlib,sys
v=[]
for p in pathlib.Path('/sys/class/thermal').glob('thermal_zone*/temp'):
 try:
  x=float(p.read_text()); x=x/1000 if abs(x)>1000 else x
  if 0<x<150:v.append(x)
 except (OSError,ValueError):pass
sys.exit(0 if v and max(v)<int(sys.argv[1]) else 1)
PY
done
journalctl -u "$SVC" "_SYSTEMD_INVOCATION_ID=$INVOCATION" --no-pager > "$RUN/miner-after.log"
# A process alone does not prove mining. Require a positive hashrate or an accepted share.
if ! grep -Eiq '(Total|Hashrate):[[:space:]]*([1-9][0-9]*([.][0-9]+)?|0[.][0-9]*[1-9][0-9]*)[[:space:]]*([kKmMgG])?H/s|Accepted:[[:space:]]*[1-9][0-9]*|Accepted share' "$RUN/miner-after.log"; then
 fail 'Brak potwierdzenia dodatniego hashrate lub zaakceptowanego share w journalu.'
fi
printf '%s\n' "$RUN" > "$STATE/last-success"
SUCCESS=1
log 'Nowy miner dziala. Dalsza ocena wymaga pomiaru zaakceptowanych udzialow na poolu.'
cat "$RUN/summary.txt"
show_status
