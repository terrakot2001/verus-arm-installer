import hashlib
import http.server
import importlib.util
import os
from pathlib import Path
import subprocess
import tempfile
import threading
import unittest

ROOT=Path(__file__).parent
spec=importlib.util.spec_from_file_location("transfer",ROOT/"transfer-v06.py")
transfer=importlib.util.module_from_spec(spec);spec.loader.exec_module(transfer)

class Transfer(unittest.TestCase):
    def test_bootstrap_success_and_bad_checksum(self):
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); stage=root/"stage";stage.mkdir()
            dummy=stage/"install-phone.sh"
            dummy.write_text('printf "OK" > "$HOME/installed-marker"\n')
            (stage/"SHA256SUMS").write_text(hashlib.sha256(dummy.read_bytes()).hexdigest()+"  install-phone.sh\n")
            data=transfer.archive(stage)
            visits=[]
            class Handler(http.server.BaseHTTPRequestHandler):
                def do_GET(self):
                    visits.append(self.path)
                    if self.path=="/token":
                        self.send_response(200);self.send_header("Content-Length",str(len(data)));self.end_headers();self.wfile.write(data)
                    elif self.path=="/token/ok":
                        self.send_response(204);self.end_headers()
                    else:self.send_error(404)
                def log_message(self,*_):pass
            with http.server.HTTPServer(("127.0.0.1",0),Handler) as server:
                thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
                try:
                    env=dict(os.environ,HOME=d)
                    port=server.server_address[1]
                    for digest,ok in (("0"*64,False),(hashlib.sha256(data).hexdigest(),True)):
                        p=subprocess.run(transfer.phone_command(port,"token",digest),shell=True,env=env,capture_output=True,text=True,timeout=10)
                        self.assertEqual(p.returncode==0,ok,p.stdout+p.stderr)
                        self.assertEqual((root/"installed-marker").exists(),ok)
                    self.assertEqual(visits,["/token","/token","/token/ok"])
                finally:
                    server.shutdown();thread.join()

if __name__=="__main__":unittest.main()
