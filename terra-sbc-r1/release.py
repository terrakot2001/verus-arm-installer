"""Pinned official Linux AArch64 artifact, checksum + safe extraction."""
import hashlib, io, os, re, struct, subprocess, tarfile, urllib.request
from pathlib import Path
from common import VERSION,GuardError
BASE='https://primolab.dev/dl/'
ASSET=f'primo-arm-miner-{VERSION}-linux-arm64.tar.gz'
MAX=128*1024*1024
class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self,*a,**kw):raise GuardError('Nieoczekiwane przekierowanie wydawcy.')
def get(name,limit):
    if name not in (ASSET,ASSET+'.sha256'):raise GuardError('Nieznany artefakt.')
    req=urllib.request.Request(BASE+name,headers={'User-Agent':'Terra-SBC/1'})
    with urllib.request.build_opener(NoRedirect()).open(req,timeout=40) as r:
        if r.geturl()!=BASE+name:raise GuardError('Nieznane źródło.')
        data=r.read(limit+1)
    if len(data)>limit:raise GuardError('Przekroczony limit pobrania.')
    return data
def parse_checksum(text):
    matches=[]
    for line in text.decode('ascii').splitlines():
        bits=line.strip().split()
        if len(bits)==2 and bits[1].lstrip('*')==ASSET and re.fullmatch('[0-9a-fA-F]{64}',bits[0]):
            matches.append(bits[0].lower())
    if len(matches)!=1:raise GuardError('Brak jednoznacznej sumy wydawcy.')
    return matches[0]
def extract(archive):
    found=[];total=0
    with tarfile.open(fileobj=io.BytesIO(archive),mode='r:gz') as t:
        for i,m in enumerate(t):
            p=Path(m.name)
            if i>=1024 or p.is_absolute() or '..' in p.parts or not(m.isfile() or m.isdir()):raise GuardError('Niebezpieczne archiwum.')
            total+=m.size
            if total>MAX:raise GuardError('Za duże archiwum.')
            if m.isfile() and p.name=='primo-arm-miner':
                if not 64<=m.size<=64*1024*1024:raise GuardError('Zły rozmiar binarki.')
                found.append(t.extractfile(m).read())
    if len(found)!=1:raise GuardError('Brak jednoznacznej binarki.')
    data=found[0]
    if data[:6]!=b'\x7fELF\x02\x01' or struct.unpack_from('<H',data,18)[0]!=183 or struct.unpack_from('<H',data,16)[0] not in(2,3):raise GuardError('Nie ELF64 AArch64.')
    return data
def parse_version(text):
    versions=set()
    for line in text.splitlines():
        m=re.match(r'\s*(?:Primo\s+ARM\s+Miner(?:\s+by\s+PrimoLab(?:\s+\(primolab\.dev\))?)?|primo-arm-miner)(?:\s+version)?\s+v?(\d+\.\d+\.\d+)(?=\s|\.|$)',line,re.I)
        if m:versions.add(m[1])
    if len(versions)!=1:raise GuardError('Niepotwierdzona wersja Primo.')
    return versions.pop()
def verify_version(binary):
    r=subprocess.run([str(binary),'-V'],capture_output=True,text=True,timeout=10,check=True)
    if parse_version(r.stdout+'\n'+r.stderr)!=VERSION:raise GuardError('Inna wersja binarki.')
def fetch(dest):
    checksum=parse_checksum(get(ASSET+'.sha256',4096))
    archive=get(ASSET,MAX)
    if hashlib.sha256(archive).hexdigest()!=checksum:raise GuardError('Niezgodna suma wydawcy.')
    data=extract(archive);dest.write_bytes(data);dest.chmod(0o700);verify_version(dest)
    (dest.parent/ASSET).write_bytes(archive)
    return hashlib.sha256(data).hexdigest()
