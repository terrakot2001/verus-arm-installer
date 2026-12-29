from test_v06 import c, GOOD, panel, status06
from dataclasses import replace
from pathlib import Path
from unittest.mock import patch
import tempfile, json, unittest, importlib.util, os, time
ROOT=Path(__file__).parent
spec=importlib.util.spec_from_file_location("upgrade_r5",ROOT/"upgrade-r5-v06.py")
u=importlib.util.module_from_spec(spec);spec.loader.exec_module(u)
class R5(unittest.TestCase):
    def test_auto_stable_and_reboot(self):
        for gate in (c.AutoGate(),c.AutoGate()):
            self.assertFalse(gate.update(True,GOOD,0))
            self.assertFalse(gate.update(True,GOOD,29))
            self.assertTrue(gate.update(True,GOOD,30))
            self.assertTrue(gate.update(True,replace(GOOD,temp=80),35))
            self.assertFalse(gate.update(True,replace(GOOD,powered=False),40))
            self.assertFalse(gate.update(True,GOOD,45))
            self.assertTrue(gate.update(True,GOOD,75))
    def test_hard_cooldown(self):
        p=c.Policy(8,1);p.threads=8
        self.assertEqual(p.update(replace(GOOD,temp=88),10,running=True),"THERMAL_STOP")
        for t in (15,45,90,129):
            self.assertEqual(p.update(GOOD,t),"COOLING");self.assertEqual(p.threads,0)
        self.assertEqual(p.update(GOOD,130),"RESUME");self.assertEqual(p.threads,1)
    def test_persistent_consent_and_lockouts(self):
        with tempfile.TemporaryDirectory() as d:
            base=Path(d);profile=base/"sensor-profile.json";profile.write_text('{"profile":1}')
            self.assertEqual(c.consent_state(base,profile,"12",8),"OFF")
            c.atomic_json(base/"auto-enabled.json",c.expected_consent(profile,"12",8))
            self.assertEqual(c.consent_state(base,profile,"12",8),"ON")
            self.assertEqual(c.consent_state(base,profile,"11",8),"INVALID")
            self.assertEqual(c.consent_state(base,profile,"12",7),"INVALID")
            freq=base/"frequency-limit.json";freq.write_text('{"khz":1872000,"allow_existing_root":false}')
            self.assertEqual(c.consent_state(base,profile,"12",8),"INVALID")
            c.atomic_json(base/"auto-enabled.json",c.expected_consent(profile,"12",8))
            self.assertFalse(c.record_heat(base,"THERMAL_STOP",1000))
            self.assertFalse(c.heat_ready(base,1119));self.assertTrue(c.heat_ready(base,1120))
            self.assertTrue(c.record_heat(base,"THERMAL_STOP",1200))
            self.assertEqual(c.latch_reason(base),"REPEATED_THERMAL_STOP")
            self.assertEqual(c.consent_state(base,profile,"12",8),"OFF")
    def test_auto_controller_loop_restart_and_repeated_heat(self):
        from types import SimpleNamespace
        with tempfile.TemporaryDirectory() as d:
            base=Path(d);profile=base/"sensor-profile.json";profile.write_text("{}")
            status=base/"status.json"
            args=SimpleNamespace(maximum=8,initial=1,state=str(status),worker="12",profile=str(profile))
            c.atomic_json(base/"auto-enabled.json",c.expected_consent(profile,"12",8))
            class SimMiner:
                proc=None;threads=0;starts=0;unexpected_exits=0
                def __init__(self,args):pass
                def reap(self,now):pass
                def apply(self,target,now):
                    self.threads=target;self.proc=SimpleNamespace(pid=99) if target else None
                def stop(self):self.threads=0;self.proc=None
            def simulate(samples,offset):
                clock=[0.];observed=[]
                def tick(_):
                    observed.append(json.loads(status.read_text()));clock[0]+=5
                    if len(observed)==len(samples):raise KeyboardInterrupt
                with patch.object(c,"Miner",SimMiner),patch.object(c,"load_profile",return_value={}),patch.object(c,"read_sample",side_effect=samples),patch.object(c.time,"monotonic",side_effect=lambda:clock[0]),patch.object(c.time,"time",side_effect=lambda:10000+offset+clock[0]),patch.object(c.time,"sleep",side_effect=tick):
                    with self.assertRaises(KeyboardInterrupt):c.run(args)
                return observed
            a=simulate([GOOD]*10,0)
            self.assertEqual(a[-1]["active_threads"],1)
            b=simulate([GOOD]*10+[replace(GOOD,temp=88)]+[GOOD]*27+[replace(GOOD,temp=88)]+[GOOD]*10,100)
            self.assertEqual(b[9]["active_threads"],1)
            self.assertEqual(b[10]["active_threads"],0)
            self.assertEqual(b[10]["reason"],"THERMAL_STOP")
            self.assertTrue(all(x["active_threads"]==0 for x in b[10:34]))
            self.assertEqual(b[37]["active_threads"],1)
            self.assertEqual(b[38]["reason"],"SAFETY_LOCKOUT")
            self.assertTrue(all(x["active_threads"]==0 for x in b[38:]))
            self.assertEqual(c.latch_reason(base),"REPEATED_THERMAL_STOP")
            z=simulate([GOOD]*10,400)
            self.assertTrue(all(x["active_threads"]==0 for x in z))
    def test_frequency_lower_only(self):
        with tempfile.TemporaryDirectory() as d:
            base=Path(d);freq=base/"frequency-limit.json"
            freq.write_text('{"khz":1872000,"allow_existing_root":false}')
            sysfs=base/"policy6";sysfs.mkdir()
            (sysfs/"related_cpus").write_text("6 7")
            (sysfs/"scaling_available_frequencies").write_text("2080000 1872000 1768000")
            target=sysfs/"scaling_max_freq";target.write_text("2080000")
            with patch.object(c,"FREQ_PATH",sysfs):
                guard=c.FrequencyGuard(base)
                self.assertFalse(guard.check(allow_attempt=False)[0]);self.assertEqual(target.read_text(),"2080000")
                self.assertTrue(guard.check()[0]);self.assertEqual(int(target.read_text()),1872000)
                target.write_text("1768000")
                self.assertTrue(guard.check()[0]);self.assertEqual(int(target.read_text()),1768000)
                target.write_text("2080000")
                self.assertFalse(guard.check()[0])
                with patch.object(c.os,"access",return_value=False):
                    self.assertFalse(c.FrequencyGuard(base).check()[0]);self.assertEqual(target.read_text(),"2080000")
                (sysfs/"related_cpus").write_text("0 1")
                self.assertFalse(c.FrequencyGuard(base).check()[0])
    def test_panel_lockout_and_frequency(self):
        r=panel.parse_status(3,0,status06(reason="FREQ_LIMIT_UNVERIFIED",auto_mining=True,frequency_limit_khz=1872000,frequency_max_khz=2080000,frequency_error="denied"),now=101)
        self.assertTrue(r["fresh"]);self.assertEqual(r["status"],"waiting")
        self.assertEqual(r["state"]["frequency_limit_khz"],1872000)
        r=panel.parse_status(3,0,status06(active_threads=1,desired_threads=1,armed=True,miner_pid=55,reason="MAX_THREADS",frequency_limit_khz=1872000,frequency_max_khz=2080000),now=101)
        self.assertFalse(r["fresh"])
    def test_upgrade_exact_and_rollback(self):
        # The published r4 source is verified by its pinned digests. For portable
        # tests, mock its content but still verify the hash gate and new files.
        new={k:(ROOT/"telefon"/k).read_bytes() for k in u.NEW}
        self.assertTrue(all(u.digest(new[k])==v for k,v in u.NEW.items()))
        original={"controller.py":b"old controller", "ctl":b"old ctl","config":b"WORKER=12\nWALLET=wallet\nPOOL=pool\nTHREADS=2\nINITIAL=1\n"}
        for success in (True,False):
            with tempfile.TemporaryDirectory() as d:
                base=Path(d)/"app";base.mkdir()
                prefix=Path(d)/"usr";service=prefix/"var/service/verus-android";service.mkdir(parents=True)
                for k,v in original.items():(base/k).write_bytes(v)
                (base/".managed-v06").touch();(base/".managed-android13-r4").touch()
                def mockctl(_,action):
                    if action=="stop":(service/"down").touch()
                    elif action=="start":(service/"down").unlink()
                with patch.dict(u.ORIGIN,{k:u.digest(original[k]) for k in u.ORIGIN}),patch.dict(os.environ,{"PREFIX":str(prefix)}),patch.object(u,"download",return_value=new),patch.object(u,"ctl",side_effect=mockctl),patch("builtins.input",return_value="TAK"),patch.object(u,"verify_status",return_value={},side_effect=None if success else ValueError("unhealthy")):
                    with self.assertRaises(ValueError):u.plan(base,"11",new)
                    with self.assertRaises(ValueError):u.plan(base,"12",dict(new,ctl=b"tamper"))
                    if success:self.assertEqual(u.upgrade(base,"12",1872000,False),0)
                    else:
                        with self.assertRaises(ValueError):u.upgrade(base,"12",1872000,False)
                backups=list(base.glob(".backup-before-r5-*"));self.assertEqual(len(backups),1)
                for k,v in original.items():self.assertEqual((backups[0]/k).read_bytes(),v)
                self.assertEqual((base/"controller.py").read_bytes(),new["controller.py"] if success else original["controller.py"])
                self.assertEqual((base/"frequency-limit.json").exists(),success)
                self.assertEqual((base/".managed-android13-r5").exists(),success)
                self.assertEqual((service/"down").exists(),not success)
if __name__=="__main__":unittest.main()
