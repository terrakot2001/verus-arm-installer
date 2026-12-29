import importlib.util
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch
from dataclasses import replace
from test_v06 import c, GOOD

ROOT=Path(__file__).parent
spec=importlib.util.spec_from_file_location("upgrade_full",ROOT/"upgrade-full-v06.py")
u=importlib.util.module_from_spec(spec);spec.loader.exec_module(u)

class Full(unittest.TestCase):
    def test_ramp_to_eight_and_protections(self):
        p=c.Policy(8,1)
        p.update(GOOD,0,armed=False)
        self.assertEqual(p.threads,0)
        p.update(GOOD,5,armed=True);p.update(GOOD,10,armed=True)
        self.assertEqual(p.threads,1)
        now=10
        for expected in range(2,9):
            now+=5;p.update(GOOD,now,running=True)
            now+=120;p.update(GOOD,now,running=True)
            self.assertEqual(p.threads,expected)
        self.assertEqual(p.update(replace(GOOD,temp=75),now+5,running=True),"THERMAL_STOP")
        self.assertEqual(p.threads,0)
        p=c.Policy(8,1);p.threads=8
        self.assertEqual(p.update(replace(GOOD,battery=42),10,running=True),"BAT_LIMIT")
        self.assertEqual(p.threads,0)
        p=c.Policy(8,1);p.threads=8
        self.assertEqual(p.update(None,10,running=True,sensor_timeout=True),"SENSOR_TIMEOUT")
        self.assertEqual(p.threads,0)
    def test_cli_limits(self):
        base=["controller.py","--miner","/fake","--wallet","test","--pool","test","--worker","12","--state","/fake","--profile","/fake","--initial","1"]
        for n in (1,2,8,9):
            with patch.object(c.sys,"argv",base+["--maximum",str(n)]),patch.object(c,"run") as run:
                if n==9:
                    with self.assertRaises(SystemExit):c.main()
                    self.assertFalse(run.called)
                else:
                    c.main();self.assertEqual(run.call_args.args[0].maximum,n)
    def test_patch_exact_r2_and_r3(self):
        code=(ROOT/"telefon/controller.py").read_bytes()
        ctl=(ROOT/"telefon/ctl").read_bytes()
        for rev in ("android13-r2","android13-r3"):
            with tempfile.TemporaryDirectory() as d:
                base=Path(d)
                old=code.replace(b"args.maximum <= 8:",b"args.maximum <= 2:").replace(b"Android13-r4 requires 1..8 threads",b"Android13-r2 pilot requires 1..2 threads").replace(b'"android13-r4"',('"'+rev+'"').encode())
                oldctl=ctl.replace(b"^[1-8]$",b"^[12]$").replace(b"Profil Android 13: ctl limit 1..8",b"Profil Android 13 TEST: ctl limit 1..2")
                (base/"controller.py").write_bytes(old);(base/"ctl").write_bytes(oldctl)
                (base/"config").write_text("WORKER=12\nWALLET=wallet\nPOOL=pool\nTHREADS=2\nINITIAL=1\n")
                (base/".managed-v06").touch();(base/(".managed-"+rev)).touch()
                before,after,origin=u.plan(base,"12")
                self.assertEqual(origin,rev)
                self.assertEqual(after["controller.py"],code)
                self.assertEqual(after["ctl"],ctl)
                self.assertEqual(after["config"],before["config"].replace(b"THREADS=2",b"THREADS=8"))
                with self.assertRaises(ValueError):u.plan(base,"11")
                (base/"ctl").write_bytes(oldctl+b"\n# customized")
                with self.assertRaises(ValueError):u.plan(base,"12")

    def test_update_backup_and_rollback(self):
        import os
        code=(ROOT/"telefon/controller.py").read_bytes()
        ctl=(ROOT/"telefon/ctl").read_bytes()
        for successful in (True,False):
            with tempfile.TemporaryDirectory() as d:
                base=Path(d)/"app";base.mkdir()
                prefix=Path(d)/"usr";service=prefix/"var/service/verus-android";service.mkdir(parents=True)
                old=code.replace(b"args.maximum <= 8:",b"args.maximum <= 2:").replace(b"Android13-r4 requires 1..8 threads",b"Android13-r2 pilot requires 1..2 threads").replace(b'"android13-r4"',b'"android13-r2"')
                oldctl=ctl.replace(b"^[1-8]$",b"^[12]$").replace(b"Profil Android 13: ctl limit 1..8",b"Profil Android 13 TEST: ctl limit 1..2")
                original={"controller.py":old,"ctl":oldctl,"config":b"WORKER=12\nTHREADS=2\nINITIAL=1\n"}
                for k,v in original.items():(base/k).write_bytes(v)
                (base/".managed-v06").touch();(base/".managed-android13-r2").touch()
                actions=[]
                def mockctl(_,action):
                    actions.append(action)
                    if action=="stop":(service/"down").touch()
                    elif action=="start":(service/"down").unlink()
                with patch.dict(os.environ,{"PREFIX":str(prefix)}),patch.object(u,"ctl",side_effect=mockctl),patch("builtins.input",return_value="TAK"),patch.object(u,"verify_status",side_effect=None if successful else ValueError("unhealthy")):
                    if successful:self.assertEqual(u.upgrade(base,"12"),0)
                    else:
                        with self.assertRaises(ValueError):u.upgrade(base,"12")
                backups=list(base.glob(".backup-before-r4-*"));self.assertEqual(len(backups),1)
                for k,v in original.items():self.assertEqual((backups[0]/k).read_bytes(),v)
                self.assertEqual((base/"controller.py").read_bytes(),code if successful else old)
                self.assertEqual((base/".managed-android13-r4").exists(),successful)
                self.assertFalse((base/"armed").exists())
                self.assertNotIn("arm",actions)
                self.assertEqual((service/"down").exists(),not successful)
