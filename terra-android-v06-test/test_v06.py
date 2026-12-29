import importlib.util
import json
from pathlib import Path
import sys
import tempfile
import time
import unittest
from dataclasses import replace
from types import SimpleNamespace
from unittest.mock import patch
ROOT=Path(__file__).parent
def load_file(name,path):
    spec=importlib.util.spec_from_file_location(name,path)
    module=importlib.util.module_from_spec(spec);sys.modules[name]=module;spec.loader.exec_module(module);return module
c=load_file("terra06_controller",ROOT/"telefon/controller.py")
panel=load_file("terra06_panel",ROOT/"panel-v0.2/panel.py")
HAL="""IsStatusOverride: false
Thermal Status: 0
Cached temperatures:
   Temperature{mValue=57.000004, mType=0, mName=CPU0, mStatus=0}
   Temperature{mValue=57.000004, mType=0, mName=CPU1, mStatus=0}
HAL Ready: true
Current temperatures from HAL:
   Temperature{mValue=39.0, mType=0, mName=CPU0, mStatus=0}
   Temperature{mValue=40.0, mType=0, mName=CPU1, mStatus=0}
Current cooling devices from HAL:
Temperature static thresholds from HAL:
"""
BAT={"present":True,"technology":"Li-ion","health":"GOOD","plugged":"PLUGGED_USB","status":"FULL","temperature":28.0,"voltage":4343,"current":50000,"current_average":177,"percentage":100,"level":100,"scale":100,"charge_counter":3000000}
GOOD=c.Sample(40,0,0,28,None,39,40,True,True,100)
def status06(**changes):
    p=dict(release="0.6",worker="3",controller_pid=1234,updated_at=100,
           temperature_ap_c=None,temperature_cpu_c=40,temperature_cpu0_c=39,temperature_cpu1_c=40,
           temperature_source="HAL_CPU0_CPU1",temperature_bat_c=28,temperature_realbat_c=None,
           thermal_status=0,desired_threads=0,active_threads=0,max_threads=2,effective_max_threads=2,
           armed=False,powered=True,battery_good=True,battery_level=100,good_samples=3,reason="OBSERVE_ONLY",miner_pid=None)
    p.update(changes)
    return "Terra Android v0.6 | Worker: 3 | Maks. watki: 2 | Pool: test\nAutostart: ON\nrun: /data/data/com.termux/files/usr/var/service/verus-android: (pid 1234) 45s; run: log: (pid 456) 45s\n"+json.dumps(p)
class Sensor(unittest.TestCase):
    def test_hal(self):
        self.assertEqual(c.parse_thermal(HAL),(40,0,0,39,40))
    def test_hal_invalid(self):
        for text in (HAL.replace("false","true"),HAL.replace("HAL Ready: true","HAL Ready: false"),
                     HAL.replace("mName=CPU1, mStatus=0}","mName=CPU0, mStatus=0}"),
                     HAL.split("Current temperatures from HAL:")[0],
                     HAL.replace("mValue=39.0","mValue=NaN"),HAL.replace("mType=0", "mType=2")):
            with self.assertRaises(ValueError):c.parse_thermal(text)
    def test_battery(self):
        self.assertEqual(c.parse_battery(json.dumps(BAT)),(28,True,True,100))
        self.assertEqual(c.parse_battery(json.dumps(dict(BAT,plugged="UNPLUGGED")))[2],False)
        self.assertEqual(c.parse_battery(json.dumps(dict(BAT,health="OVERHEAT")))[1],False)
    def test_bad_bat(self):
        for p in (dict(BAT,present=None),dict(BAT,temperature=None),dict(BAT,percentage=101),dict(BAT,temperature=float("nan"))):
            with self.assertRaises(ValueError):c.parse_battery(json.dumps(p))
    def test_sample(self):
        with patch.object(c.subprocess,"run",side_effect=[SimpleNamespace(stdout=json.dumps(BAT),stderr=""),SimpleNamespace(stdout=HAL,stderr="")]):
            self.assertEqual(c.read_sample(),replace(GOOD,cpu_sensors=(("CPU0",39.0),("CPU1",40.0))))
class Policy(unittest.TestCase):
    def start_policy(self):
        p=c.Policy(2,1);p.update(GOOD,0,armed=True);p.update(GOOD,5,armed=True);self.assertEqual(p.threads,1);return p
    def test_disarmed(self):
        p=c.Policy(2,1)
        for t in (0,5,10,120):self.assertEqual(p.update(GOOD,t,armed=False),"OBSERVE_ONLY");self.assertEqual(p.threads,0)
    def test_start_ramp(self):
        p=self.start_policy();p.update(GOOD,10,running=True);p.update(GOOD,130,running=True)
        self.assertEqual(p.threads,2)
    def test_disarm_running(self):
        p=self.start_policy();self.assertEqual(p.update(GOOD,10,running=True,armed=False),"OBSERVE_ONLY");self.assertEqual(p.threads,0)
    def test_thermal(self):
        p=self.start_policy();self.assertEqual(p.update(replace(GOOD,temp=75),10,running=True),"THERMAL_STOP");self.assertEqual(p.threads,0)
        p=self.start_policy();self.assertEqual(p.update(replace(GOOD,global_status=2),10),"THERMAL_STOP")
        p=self.start_policy();self.assertEqual(p.update(replace(GOOD,temp=72),10,running=True),"MINIMUM_TOO_HOT")
    def test_battery_power(self):
        for sample,reason in [(replace(GOOD,powered=False),"POWER_NOT_READY"),(replace(GOOD,battery_good=False),"POWER_NOT_READY"),(replace(GOOD,battery_level=29),"POWER_NOT_READY"),(replace(GOOD,battery=42),"BAT_LIMIT"),(replace(GOOD,battery=40),"MINIMUM_TOO_HOT")]:
            p=self.start_policy();self.assertEqual(p.update(sample,10,running=True),reason);self.assertEqual(p.threads,0)
    def test_missing_sensor(self):
        p=self.start_policy();self.assertEqual(p.update(None,10,running=True),"SENSOR_LOST");self.assertEqual(p.threads,0)
        p=self.start_policy();self.assertEqual(p.update(None,10,running=True,sensor_timeout=True),"SENSOR_TIMEOUT");self.assertEqual(p.threads,0)
    def test_repeated_timeout_cap(self):
        p=c.Policy(8,2);p.threads=8
        p.update(None,5,running=True,sensor_timeout=True);p.threads=8
        p.update(None,10,running=True,sensor_timeout=True);self.assertEqual(p.effective_maximum,7)
class Compatibility(unittest.TestCase):
    def test_panel_v06(self):
        r=panel.parse_status(3,0,status06(),now=101)
        self.assertEqual(r["status"],"waiting");self.assertEqual(r["state"]["temperature_label"],"CPU")
        self.assertEqual(r["state"]["temperature_control_c"],40);self.assertIsNone(r["state"]["temperature_ap_c"])
    def test_panel_active(self):
        r=panel.parse_status(3,0,status06(active_threads=2,desired_threads=2,armed=True,miner_pid=55,reason="MAX_THREADS"),now=101)
        self.assertEqual(r["status"],"running")
    def test_panel_unsafe(self):
        for report in (status06(active_threads=1,miner_pid=55),status06(temperature_cpu_c=60),status06(worker="4")):
            self.assertFalse(panel.parse_status(3,0,report,now=101)["fresh"])
    def test_panel_v06_power_limits(self):
        for bad in (dict(powered=False),dict(battery_good=False),dict(battery_level=29),
                    dict(thermal_status=2),dict(temperature_bat_c=42),dict(effective_max_threads=1),
                    dict(sensor_error="error"),dict(reason="SENSOR_LOST")):
            active=dict(active_threads=2,desired_threads=2,armed=True,miner_pid=55,reason="MAX_THREADS")
            active.update(bad)
            self.assertFalse(panel.parse_status(3,0,status06(**active),now=101)["fresh"],bad)
    def test_panel_v06_not_ap(self):
        r=panel.parse_status(3,0,status06(temperature_ap_c=67,temperature_realbat_c=25),now=101)
        self.assertIsNone(r["state"]["temperature_ap_c"])
        self.assertIsNone(r["state"]["temperature_realbat_c"])
    def test_panel_v04(self):
        r=panel.demo_status(1,100);self.assertTrue(r["fresh"]);self.assertEqual(r["state"]["temperature_label"],"AP")
    def test_report_cpu(self):
        r=panel.parse_report(0,"Terra Android v0.6 | zachowane logi: 1.00 h\nCPU: srednia z zapisow 39.0 C; min/max 38.0/40.0 C")
        self.assertEqual(r["cpu"]["avg"],39)
    def test_arm_session_marker(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/"armed"
            self.assertFalse(c.armed_for_session(f,"session1"))
            f.touch()
            self.assertFalse(c.armed_for_session(f,"session1"))
            f.write_text("session1\n")
            self.assertTrue(c.armed_for_session(f,"session1"))
            self.assertFalse(c.armed_for_session(f,"session2"))
            f.unlink()
            self.assertFalse(c.armed_for_session(f,"session1"))
    def test_controller_restarts_disarmed(self):
        # Use the actual controller loop with synthetic sensors/time, no real mining.
        with tempfile.TemporaryDirectory() as d:
            base=Path(d); marker=base/"armed"; status=base/"status.json"
            args=SimpleNamespace(maximum=2,initial=1,state=str(status),worker="3")
            def simulate(session, expect_active, prepare):
                prepare()
                observed=[]
                class SimMiner:
                    proc=None; threads=0; starts=0; unexpected_exits=0
                    def __init__(self,args): pass
                    def reap(self,now): pass
                    def apply(self,target,now):
                        self.threads=target
                        self.proc=SimpleNamespace(pid=99) if target else None
                    def stop(self): self.threads=0;self.proc=None
                clock=[0.]
                def tick(sec):
                    observed.append(json.loads(status.read_text()))
                    clock[0]+=5
                    if len(observed)==4: raise KeyboardInterrupt
                with patch.object(c,"Miner",SimMiner),patch.object(c,"read_sample",return_value=GOOD),patch.object(c.uuid,"uuid4",return_value=SimpleNamespace(hex=session)),patch.object(c.time,"monotonic",side_effect=lambda:clock[0]),patch.object(c.time,"sleep",side_effect=tick):
                    with self.assertRaises(KeyboardInterrupt):c.run(args)
                self.assertEqual(any(x["active_threads"]>0 for x in observed),expect_active)
                self.assertEqual(observed[-1]["armed"],expect_active)
            simulate("a"*32,True,lambda:marker.write_text("a"*32+"\n"))
            simulate("b"*32,False,lambda:None)
    def test_fake_miner(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/"miner";f.write_text("#!/bin/sh\nexec sleep 120\n");f.chmod(0o700)
            a=SimpleNamespace(miner=str(f),pool="test.invalid",wallet="TEST",worker="1")
            miner=c.Miner(a);p=c.Policy(2,1)
            p.update(GOOD,0,armed=True);p.update(GOOD,5,armed=True)
            miner.apply(p.threads,time.monotonic());proc=miner.proc;self.assertIsNotNone(proc)
            try:
                p.update(None,10,running=True);miner.apply(p.threads,time.monotonic());self.assertIsNotNone(proc.poll());self.assertEqual(miner.threads,0)
            finally:miner.stop()
if __name__=="__main__":unittest.main(verbosity=2)
