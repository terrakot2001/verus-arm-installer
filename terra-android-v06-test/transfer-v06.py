#!/usr/bin/env python3
"""One temporary ADB reverse transfer. Never uses shared storage or a LAN listener."""
import hashlib
import http.server
import io
import os
from pathlib import Path
import secrets
import shlex
import signal
import subprocess
import sys
import tarfile
import time

def archive(stage):
    out = io.BytesIO()
    with tarfile.open(fileobj=out, mode="w:gz") as tar:
        for path in sorted(stage.iterdir()):
            if path.is_symlink() or not path.is_file():
                raise ValueError(f"Unexpected staged entry: {path.name}")
            tar.add(path, arcname=path.name, recursive=False)
    return out.getvalue()

def phone_command(port, token, digest):
    url = f"http://127.0.0.1:{port}/{token}"
    script = (
        'set -e; command -v curl >/dev/null || pkg install -y curl; '
        'command -v tar >/dev/null || pkg install -y tar; '
        'd=$(mktemp -d "$HOME/.terra06-download.XXXXXXXX"); '
        'cd "$d"; '
        f"curl --noproxy '*' -fS --connect-timeout 10 --max-time 120 {shlex.quote(url)} -o terra.tgz; "
        f"printf '%s  %s\\n' {digest} terra.tgz | sha256sum -c -; "
        'tar -xzf terra.tgz; sha256sum -c SHA256SUMS; '
        f"curl --noproxy '*' -fS --connect-timeout 5 --max-time 10 {shlex.quote(url)}/ok -o /dev/null; "
        'bash install-phone.sh'
    )
    return "bash -c " + shlex.quote(script)

def serve(dev, stage, lifetime=900):
    data = archive(stage)
    digest = hashlib.sha256(data).hexdigest()
    token = secrets.token_urlsafe(24)
    delivered = False
    confirmed = False
    class Handler(http.server.BaseHTTPRequestHandler):
        def setup(self):
            super().setup()
            self.connection.settimeout(10)
        def do_GET(self):
            nonlocal delivered, confirmed
            if self.path == "/" + token + "/ok" and delivered:
                self.send_response(204)
                self.end_headers()
                self.wfile.flush()
                confirmed = True
                return
            if self.path != "/" + token:
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header("Content-Type", "application/gzip")
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", "no-store")
            self.end_headers()
            try:
                self.wfile.write(data)
                self.wfile.flush()
                delivered = True
            except OSError:
                pass
        def log_message(self, *_):
            pass
    with http.server.HTTPServer(("127.0.0.1", 0), Handler) as server:
        port = server.server_address[1]
        # --no-rebind: never replace an existing mapping on selected Android.
        adb = ["adb", "-s", dev, "reverse"]
        mapped = False
        try:
            subprocess.run(adb+["--no-rebind", f"tcp:{port}", f"tcp:{port}"], check=True, timeout=15)
            mapped = True
            print("\nOtworz Termux:Boot raz, nastepnie Termux. NIE potrzebujesz termux-setup-storage.", flush=True)
            print("Wklej CALA komende do Termuksa (PC czeka maksymalnie 15 min):\n", flush=True)
            print(phone_command(port, token, digest), flush=True)
            print("\nNie zamykaj terminala na PC do zakonczenia transferu.", flush=True)
            server.timeout = 1
            deadline = time.monotonic() + lifetime
            while not confirmed and time.monotonic() < deadline:
                server.handle_request()
            if not confirmed:
                raise TimeoutError("Brak transferu; ponow prepare z tym samym workerem.")
            print("Termux potwierdzil pobranie i sumy. Czekaj na wynik instalacji.", flush=True)
            time.sleep(1)
        finally:
            if mapped:
                try:
                    subprocess.run(adb+["--remove",f"tcp:{port}"], check=True, timeout=10)
                except (subprocess.SubprocessError, OSError):
                    print(f"UWAGA: nie usunieto mapowania. Po polaczeniu: adb -s {dev} reverse --remove tcp:{port}", file=sys.stderr)

def main():
    if len(sys.argv) != 3:
        raise SystemExit("Uzyj wewnatrz prepare-v06.sh")
    def interrupted(*_):
        raise KeyboardInterrupt
    signal.signal(signal.SIGTERM, interrupted)
    try:
        serve(sys.argv[1], Path(sys.argv[2]))
    except (OSError, ValueError, subprocess.SubprocessError, KeyboardInterrupt) as exc:
        print(f"BLAD transferu: {exc}; rezerwacja numeru pozostaje. Ponow prepare.", file=sys.stderr)
        return 1
    return 0

if __name__ == "__main__":
    sys.exit(main())
