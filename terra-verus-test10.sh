#!/usr/bin/env bash
# Terra Verus ARM test.10 — instruction-level annotation of an existing test.9 recording.
# SPDX-License-Identifier: GPL-3.0-or-later
set -Eeuo pipefail
umask 077
export LC_ALL=C
STATE=/var/lib/terra-verus-profile
SYMBOL=verusclhash_port2_2_x2f_native_v23_js
fail(){ printf 'BLAD: %s\n' "$*" >&2; exit 1; }
[[ $EUID == 0 ]] || fail 'Uruchom jako root.'
[[ $# == 1 ]] || fail 'Uzycie: bash terra-verus-test10.sh /var/lib/terra-verus-profile/run-XXXXXXXX'
RUN=$(realpath -e -- "$1") || fail 'Brak katalogu pomiaru.'
[[ $(dirname -- "$RUN") == "$STATE" && $(basename -- "$RUN") =~ ^run-[A-Za-z0-9]+$ ]] || fail 'Nieprawidlowy katalog test.9.'
[[ -f $RUN/perf.data && -f $RUN/system.txt && -f $RUN/event.txt ]] || fail 'Brak plikow test.9.'
command -v perf >/dev/null || fail 'Brak perf.'
command -v objdump >/dev/null || fail 'Brak objdump (binutils).'
command -v python3 >/dev/null || fail 'Brak python3.'
BIN=$(sed -n 's/^Binary: //p' "$RUN/system.txt")
case "$BIN" in
 /opt/verus-arm/primo-arm-miner|/usr/local/bin/primo-arm-miner) ;;
 *) fail 'Nieoczekiwana sciezka binarki.' ;;
esac
[[ -f $BIN && ! -L $BIN ]] || fail 'Brak oryginalnej binarki.'
EXPECTED=$(awk -v b="$BIN" 'NF==2 && $2==b && length($1)==64 {print $1}' "$RUN/system.txt")
[[ $EXPECTED =~ ^[0-9a-f]{64}$ ]] || fail 'Brak sumy kontrolnej z pomiaru.'
ACTUAL=$(sha256sum -- "$BIN" | awk '{print $1}')
[[ $ACTUAL == "$EXPECTED" ]] || fail 'Binarka zmienila sie od test.9; wymagany nowy pomiar.'
OUT=$(mktemp -d "$RUN/annotate-XXXXXXXX")
trap 'printf "\nRaporty: %s\n" "$OUT"' EXIT
printf 'Event: %s\nSymbol: %s\nSHA256: %s\n' "$(cat "$RUN/event.txt")" "$SYMBOL" "$ACTUAL" > "$OUT/info.txt"
cat "$OUT/info.txt"
# Do not sample again, start/stop services, or change the executable.
perf buildid-list -i "$RUN/perf.data" > "$OUT/buildids.txt" 2> "$OUT/buildids.err" || true
echo '[Terra] Adnotacja istniejacego pomiaru (local period).'
if ! perf annotate --stdio --stdio-color=never --no-source --percent-type local-period \
  -i "$RUN/perf.data" -s "$SYMBOL" > "$OUT/annotate.txt" 2> "$OUT/annotate.err"; then
 cat "$OUT/annotate.err" >&2
 fail 'perf annotate nie udalo sie.'
fi
[[ $(sha256sum -- "$BIN" | awk '{print $1}') == "$EXPECTED" ]] || fail 'Binarka zmienila sie podczas analizy.'
# Keep all annotated instructions locally. Extract top sampled locations with
# surrounding context; sampled PC is not necessarily the instruction causing a stall.
python3 - "$OUT" <<'PY'
import collections,pathlib,re,sys
out=pathlib.Path(sys.argv[1])
lines=(out/'annotate.txt').read_text(errors='replace').splitlines()
rows=[]
for i,line in enumerate(lines):
 m=re.match(r'^\s*(\d+(?:\.\d+)?)\s*%?\s*:\s*([0-9a-fA-F]+):\s+(.+)$',line)
 if m:
  pct=float(m.group(1))
  rows.append((pct,i,m.group(2),m.group(3).strip()))
if not rows or not any(p>0 for p,_,_,_ in rows):
 print('\n'.join(lines[:40]))
 raise SystemExit('Nie rozpoznano wierszy instrukcji w perf annotate; przeslij poczatek annotate.txt.')
top=sorted(rows,key=lambda x:x[0],reverse=True)[:30]
result=['=== TOP 30 sampled instruction locations (local %) ===']
for pct,i,addr,ins in top:
 if pct<=0: continue
 result.append(f'{pct:7.2f}%  {addr}: {ins}')
result.append('\n=== Context: top 10 sampled locations ===')
for pct,i,addr,ins in top[:10]:
 if pct<=0: continue
 result.append(f'\n--- {pct:.2f}% at {addr} ---')
 result.extend(lines[max(0,i-3):i+4])
(out/'hotspots.txt').write_text('\n'.join(result)+'\n')
print('\n'.join(result))
PY
echo 'Miner, node i OpenPort pozostaja bez zmian. Nie publikuj surowego perf.data.'
