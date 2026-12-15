#!/usr/bin/env bash
# Upgrade an existing root-owned Verus ARM64 node; never touch chain data.
set -Eeuo pipefail
umask 077
tag=v1.3.0-1
dir=/root/verus-cli
node=verus.service
tunnel=openport-verus.service
die(){ echo "ERROR: $*" >&2; exit 1; }
[[ $EUID == 0 && $(uname -m) == aarch64 ]] || die "Run as root on ARM64"
for cmd in curl python3 tar sha256sum systemctl flock readelf timeout; do command -v "$cmd" >/dev/null || die "Missing $cmd"; done
exec 9>/run/lock/verus-node-upgrade.lock
flock -n 9 || die "Another upgrade is running"
[[ -d $dir && ! -L $dir ]] || die "Unexpected installation directory"
for bin in verusd verus; do [[ -f $dir/$bin && ! -L $dir/$bin && -x $dir/$bin ]] || die "Missing regular binary $bin"; done
systemctl cat "$node" >/dev/null
systemctl cat "$tunnel" >/dev/null
systemctl show -p ExecStart --value "$node" | grep -F "$dir/verusd" >/dev/null || die "Unexpected node ExecStart"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl -fLSs --retry 3 --proto '=https' "https://api.github.com/repos/VerusCoin/VerusCoin/releases/tags/$tag" -o "$work/release.json"
python3 - "$work/release.json" "$tag" > "$work/asset" <<'PY'
import json,re,sys
j=json.load(open(sys.argv[1]))
assert j['tag_name']==sys.argv[2] and not j['draft'] and not j['prerelease']
a=[x for x in j['assets'] if re.search(r'(aarch64|arm64)',x['name'],re.I) and re.search(r'\.tar\.(gz|xz)$|\.tgz$',x['name'],re.I) and not re.search(r'(mac|darwin|windows|win64|android|debug|source)',x['name'],re.I)]
if len(a)!=1: sys.exit("No unique ARM64 archive; inspect official release manually")
x=a[0]
url=x['browser_download_url']
assert url.startswith('https://github.com/VerusCoin/VerusCoin/releases/download/'+sys.argv[2]+'/')
print(url)
print(x.get('digest') or '')
PY
mapfile -t asset < "$work/asset"
digest=${asset[1]#sha256:}
[[ $digest =~ ^[0-9a-fA-F]{64}$ ]] || die "Official GitHub SHA256 digest missing; aborting without changes"
curl -fLSs --retry 3 --proto '=https' "${asset[0]}" -o "$work/archive"
printf '%s  %s\n' "$digest" "$work/archive" | sha256sum -c -
# Extract only the two regular files, never archive paths or symlinks.
python3 - "$work" <<'PY'
import sys,tarfile,pathlib,shutil,re
p=pathlib.Path(sys.argv[1])
def extract(t):
    members=t.getmembers()
    found={name:[m for m in members if pathlib.PurePosixPath(m.name).name==name and m.isfile()] for name in ('verusd','verus')}
    if not all(len(v)==1 for v in found.values()):
        return False
    for name, entries in found.items():
        with t.extractfile(entries[0]) as src, open(p/name,'wb') as dst: shutil.copyfileobj(src,dst)
        (p/name).chmod(0o755)
    return True
with tarfile.open(p/'archive','r:*') as t:
    if not extract(t):
        # Official releases may wrap the binary archive with a signature text file.
        nested=[m for m in t.getmembers() if m.isfile() and re.search(r'\.tar\.(gz|xz)$|\.tgz$|\.tar$',m.name,re.I)]
        if len(nested)!=1:
            sys.exit('Unexpected outer archive contents: '+repr(t.getnames()[:60]))
        print('Nested archive:',nested[0].name)
        with t.extractfile(nested[0]) as src, open(p/'inner.tar','wb') as dst: shutil.copyfileobj(src,dst)
        with tarfile.open(p/'inner.tar','r:*') as inner:
            if not extract(inner):
                sys.exit('Unexpected inner archive contents: '+repr(inner.getnames()[:60]))
PY
for bin in verusd verus; do LC_ALL=C readelf -h "$work/$bin" | grep -q 'AArch64' || die "Wrong architecture: $bin"; done
timeout 15 "$work/verusd" --version
echo "Current version:"
timeout 15 "$dir/verusd" --version
echo "Review version output. Never downgrade a node."
read -r -p "Upgrade to $tag? Type YES: " answer
[[ $answer == YES ]] || exit 0
backup=$(mktemp -d "$dir/backup-node.XXXXXXXX")
cp -a "$dir/verusd" "$dir/verus" "$backup/"
systemctl cat "$node" > "$backup/node-unit.txt"
systemctl cat "$tunnel" > "$backup/tunnel-unit.txt"
for unit in "$node" "$tunnel"; do
  d="/etc/systemd/system/$unit.d"
  if [[ -d $d ]]; then cp -a "$d" "$backup/$unit.d"; fi
  [[ ! -e $d/90-verus-node-recovery.conf ]] || die "Existing recovery override: review manually"
done
echo "Backup: $backup"
# Preserve OpenPort credentials, endpoint, user and ExecStart. Only add restart policy.
for unit in "$node" "$tunnel"; do
  d="/etc/systemd/system/$unit.d"
  install -d -m 755 "$d"
  if [[ $unit == "$node" ]]; then
    printf '[Unit]\nWants=network-online.target openport-verus.service\nAfter=network-online.target openport-verus.service\n[Service]\nRestart=on-failure\nRestartSec=10s\n' > "$d/90-verus-node-recovery.conf"
  else
    printf '[Unit]\nWants=network-online.target\nAfter=network-online.target\n[Service]\nRestart=always\nRestartSec=10s\n' > "$d/90-verus-node-recovery.conf"
  fi
done
systemctl daemon-reload
systemctl enable "$tunnel" "$node"
systemctl start "$tunnel"
systemctl is-active --quiet "$tunnel" || die "Tunnel not active"
# Clean shutdown via existing unit. Do not kill or remove chain files.
systemctl stop "$node"
if pgrep -x verusd >/dev/null; then die "verusd still running; investigate before replacing binaries"; fi
for bin in verusd verus; do install -m 755 "$work/$bin" "$dir/.$bin.new"; done
for bin in verusd verus; do mv -f "$dir/.$bin.new" "$dir/$bin"; done
systemctl start "$node"
for ((i=0;i<60;i++)); do
  if systemctl is-active --quiet "$node" && timeout 10 "$dir/verus" getinfo > "$work/info" 2>/dev/null; then
    python3 - "$work/info" <<'PY'
import json,sys
j=json.load(open(sys.argv[1]))
print({k:j.get(k) for k in ('version','blocks','longestchain','connections','errors')})
PY
    systemctl is-active "$tunnel" "$node"
    systemctl is-enabled "$tunnel" "$node"
    echo "RPC available. Check inbound peers and sync separately. Backup: $backup"
    exit 0
  fi
  sleep 5
done
echo "RPC not ready; inspect journalctl -u verus.service -n 100. No automatic downgrade." >&2
exit 1
