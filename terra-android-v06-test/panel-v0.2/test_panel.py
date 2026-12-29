import concurrent.futures
import json
import os
from pathlib import Path
import tempfile
import time
import unittest
import threading
import urllib.request
import urllib.error
from panel import blank, demo_status, Monitor, parse_status, parse_report, read_targets, run_script, LocalServer, Handler

NOW=1798393453
def fixture(worker=1, **overrides):
    record = dict(release="0.4", worker=str(worker), controller_pid=1234, updated_at=NOW-3,
                  temperature_ap_c=67.1, temperature_bat_c=34.0, temperature_realbat_c=34.0,
                  thermal_status=0, desired_threads=8, active_threads=8, max_threads=8,
                  effective_max_threads=8,cap_reason="CONFIGURED",reason="MAX_THREADS",
                  sensor_timeouts=0,sensor_errors=0,miner_starts=7,unexpected_miner_exits=0,
                  miner_pid=4321,sensor_error=None)
    record.update(overrides)
    return (f"Terra Android v0.4 | Worker: {worker} | Maks. watki: 8 | Pool: stratum+tcp://verus.farm:9999\n"
            "Autostart: ON\nrun: /data/data/com.termux/files/usr/var/service/verus-android: (pid 1234) 187553s; run: log: (pid 1233) 187553s\n"
            +json.dumps(record,indent=4)+"\n")

class ParserTest(unittest.TestCase):
    def status(self,**kw): return parse_status(1,0,fixture(**kw),NOW)
    def test_running(self):
        r=self.status()
        self.assertEqual(r["status"],"running");self.assertTrue(r["fresh"])
        self.assertEqual(r["state"]["active_threads"],8);self.assertEqual(r["uptime"],187553)
    def test_limited(self):
        self.assertEqual(self.status(active_threads=7,desired_threads=7,effective_max_threads=7)["status"],"limited")
    def test_ramp(self):
        self.assertEqual(self.status(active_threads=3,desired_threads=3,reason="RAMP_WAIT")["status"],"ramp")
    def test_warm(self):
        self.assertEqual(self.status(temperature_bat_c=43.3)["status"],"warm")
    def test_stop(self):
        r=self.status(active_threads=0,desired_threads=0,miner_pid=None,reason="THERMAL_STOP")
        self.assertEqual(r["status"],"waiting");self.assertTrue(r["connected"])
    def test_service_down(self):
        raw=fixture().replace("run: /data","down: /data",1)
        r=parse_status(1,0,raw,NOW)
        self.assertEqual(r["status"],"stopped");self.assertFalse(r["fresh"])
    def test_offline_not_stopped(self):
        r=parse_status(1,255,"Connection refused",NOW)
        self.assertEqual(r["status"],"offline");self.assertFalse(r["connected"]);self.assertIsNone(r["state"])
    def test_hostkey(self):
        self.assertEqual(parse_status(1,255,"Host key verification failed.",NOW)["status"],"error")
    def test_stale(self):
        for stamp in (NOW-91,NOW+61,None):
            self.assertEqual(self.status(updated_at=stamp)["status"],"stale")
        self.assertEqual(self.status(controller_pid=99)["status"],"stale")
    def test_worker_mismatch(self):
        raw=fixture().replace('"worker": "1"','"worker": "9"')
        self.assertEqual(parse_status(1,0,raw,NOW)["status"],"error")
        self.assertEqual(parse_status(1,75,"",NOW)["status"],"error")
    def test_unknown(self):
        self.assertEqual(self.status(active_threads=9)["status"],"unknown")
        self.assertEqual(self.status(miner_pid=None)["status"],"unknown")
        self.assertEqual(parse_status(1,0,"garbage",NOW)["status"],"error")
    def test_bad_values(self):
        self.assertIsNone(self.status(temperature_ap_c=float("nan"))["state"]["temperature_ap_c"])
    def test_report(self):
        report="""Terra Android v0.4 | zachowane logi: 45.25 h
Udzialy zaakceptowane: 6881; odrzucone (zdarzenia): 9; dev-fee: 2
Starty minera: 7; timeouty czujnika: 0
Hashrate (srednia z 5432 odczytow): 2.888 MH/s; max: 2.940 MH/s
AP: srednia z zapisow 69.5 C; min/max 45.8/72.5 C
  8 watkow: 2701.4 min (99.5%)
"""
        r=parse_report(0,report,NOW)
        self.assertEqual(r["status"],"ok");self.assertEqual(r["hash_avg"],2.888)
        self.assertEqual(r["accepted"],6881);self.assertEqual(r["thread_times"][0]["threads"],8)
        self.assertEqual(parse_report(0,"Brak zapisanych raportow v0.4.")["status"],"empty")
        self.assertEqual(parse_report(255,"No route to host")["status"],"error")

class IntegrationTest(unittest.TestCase):
    def test_registry(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)
            (p/"1").write_text("192.168.0.127 u0_a392\n")
            (p/"2").write_text("192.168.0.0 root\n")
            (p/"3").write_text("192.168.1.1 user\n")
            (p/"4").write_text("192.168.0.251 foo;bad\n")
            (p/"21").write_text("192.168.0.11 user\n")
            r=read_targets(p)
            self.assertEqual(sorted(r),[1,2,3,4]);self.assertEqual(r[1]["ip"],"192.168.0.127")
            self.assertTrue(all("error" in r[i] for i in [2,3,4]))
    def test_timeout_and_allowlist(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d)/"access.sh";p.write_text("sleep 30\n")
            start=time.monotonic();self.assertEqual(run_script(p,"status",1,.1)[0],124)
            self.assertLess(time.monotonic()-start,2)
            with self.assertRaises(ValueError):run_script(p,"stop",1)
    def test_fake_script_real_mode(self):
        with tempfile.TemporaryDirectory() as d:
            p=Path(d);targets=p/"targets";targets.mkdir()
            (targets/"1").write_text("192.168.0.127 u0_a392\n")
            (targets/"7").write_text("192.168.0.179 u0_a80\n")
            script=p/"farm-access.sh"
            output=fixture(updated_at=time.time()-1)
            script.write_text('case "$1:$2" in\nstatus:1) cat <<\'EOF\'\n'+output+
                              "EOF\n;;\nstatus:7) echo 'Connection refused'; exit 255;;\nreport:1) echo 'Terra Android v0.4 | zachowane logi: 1.77 h';;\n*) exit 12;;\nesac\n")
            m=Monitor(script,targets)
            try:
                m.cycle()
                rows=m.snapshot()["rows"]
                self.assertEqual(rows[0]["status"],"running")
                self.assertEqual(rows[6]["status"],"offline")
                self.assertFalse(rows[19]["registered"])
                self.assertEqual(m.reports(1),1)
                for _ in range(50):
                    if m.snapshot()["rows"][0]["report"]["status"]!="loading": break
                    time.sleep(.02)
                self.assertEqual(m.snapshot()["rows"][0]["report"]["status"],"ok")
                (targets/"1").unlink();m.cycle()
                self.assertEqual(m.snapshot()["rows"][0]["status"],"empty")
            finally:m.close()
    def test_demo(self):
        m=Monitor(Path("/nonexistent"),Path("/nonexistent"),demo=True)
        try:
            m.cycle()
            s=m.snapshot();self.assertTrue(s["demo"]);self.assertEqual(len(s["rows"]),20)
            self.assertEqual(s["rows"][6]["status"],"offline")
            self.assertEqual(sum(r["registered"] for r in s["rows"]),11)
        finally:m.close()

class HTTPTest(unittest.TestCase):
    def test_api(self):
        monitor=Monitor(Path("/invalid"),Path("/invalid"),demo=True)
        monitor.cycle()
        server=LocalServer(("127.0.0.1",0),Handler)
        server.monitor=monitor
        thread=threading.Thread(target=server.serve_forever,daemon=True);thread.start()
        base=f"http://127.0.0.1:{server.server_port}"
        try:
            with urllib.request.urlopen(base+"/api/state",timeout=3) as r:
                self.assertEqual(len(json.load(r)["rows"]),20)
            with urllib.request.urlopen(base+"/",timeout=3) as r:
                self.assertIn(b"Terra",r.read());self.assertIn("frame-ancestors",r.headers["Content-Security-Policy"])
            with self.assertRaises(urllib.error.HTTPError) as err:
                urllib.request.urlopen(urllib.request.Request(base+"/api/state",headers={"Host":"example.com"}),timeout=3)
            self.assertEqual(err.exception.code,403)
            with self.assertRaises(urllib.error.HTTPError) as err:
                urllib.request.urlopen(urllib.request.Request(base+"/api/report",data=b'{"worker":1}',method="POST"),timeout=3)
            self.assertEqual(err.exception.code,403)
            request=urllib.request.Request(base+"/api/report",data=b'{"worker":1}',headers={"Origin":base,"X-Terra-Panel":"1","Content-Type":"application/json"})
            with urllib.request.urlopen(request,timeout=3) as r:
                self.assertEqual(json.load(r)["queued"],1)
            for _ in range(50):
                if monitor.snapshot()["rows"][0]["report"]["status"]!="loading": break
                time.sleep(.02)
            self.assertEqual(monitor.snapshot()["rows"][0]["report"]["status"],"ok")
        finally:
            server.shutdown();server.server_close();monitor.close();thread.join()

if __name__=="__main__":unittest.main(verbosity=2)
