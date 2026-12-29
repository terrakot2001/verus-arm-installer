"""Simulated firmware outputs, profile stability and preparer identity tests."""
from dataclasses import replace
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch, call
from test_v06 import c, panel, HAL, BAT, GOOD, status06

ROOT=Path(__file__).parent
DUMP="""Current Battery Service state:
  AC powered: true
  USB powered: false
  Wireless powered: false
  present: true
  health: 2
  level: 95
  scale: 100
  temperature: 325
  technology: Li-ion
  USE_FAKE_BATTERY: false
  health: vendor.samsung.hardware.health
"""
NAMED=HAL.replace("mName=CPU0","mName=cpu-cluster-little").replace("mName=CPU1","mName=cpu.cluster.big")
FRONT={"schema":1,"firmware":"samsung/a20e/test:13","battery_source":"DUMPSYS_BATTERY","cpu_names":["cpu-cluster-little","cpu.cluster.big"]}

class Adaptive(unittest.TestCase):
    def test_native_battery(self):
        self.assertEqual(c.parse_battery_dump(DUMP),(32.5,True,True,95))
        self.assertEqual(c.parse_battery_dump(DUMP.replace("AC powered: true","AC powered: false"))[2],False)
        self.assertEqual(c.parse_battery_dump(DUMP.replace("present: true","present: false"))[1],False)
        for text in (DUMP.replace("USE_FAKE_BATTERY: false","USE_FAKE_BATTERY: true"),DUMP+"UPDATES STOPPED",
                     DUMP.replace("health: 2","health: 2\n  health: 3"),DUMP.replace("temperature: 325","temperature: 3250"),
                     DUMP.replace("level: 95","level: -1"), DUMP.replace("USB powered: false","USB powered: perhaps")):
            with self.assertRaises(ValueError):c.parse_battery_dump(text)
    def test_api_alternate_capacity(self):
        v=dict(BAT);v.pop("percentage")
        self.assertEqual(c.parse_battery(json.dumps(v))[3],100)
        self.assertEqual(c.parse_battery(json.dumps(dict(BAT,plugged="PLUGGED_DOCK")))[2],True)
        with self.assertRaises(ValueError): c.parse_battery(json.dumps(dict(BAT,percentage=80)))
    def test_differing_names_and_max_of_all_cpu(self):
        t=NAMED.replace("Current cooling devices from HAL:","   Temperature{mValue=51.0, mType=0, mName=AP, mStatus=1}\n   Temperature{mValue=65, mType=1, mName=GPU, mStatus=0}\nCurrent cooling devices from HAL:")
        v,global_status=c.parse_hal(t)
        self.assertEqual(set(v),{"cpu-cluster-little","cpu.cluster.big","AP"})
        self.assertEqual(max(x[0] for x in v.values()),51)
        self.assertEqual(max(x[1] for x in v.values()),1)
        self.assertEqual(global_status,0)
    def test_single_cpu_typed_sensor(self):
        t="\n".join(l for l in HAL.splitlines() if not ("Temperature" in l and "CPU1" in l))
        self.assertEqual(set(c.parse_hal(t)[0]),{"CPU0"})
    def test_inventory_changed_stops_read(self):
        with patch.object(c,"command",side_effect=[(DUMP,""),(HAL,"")]):
            with self.assertRaisesRegex(ValueError,"inventory changed"): c.read_sample(FRONT)
    def test_no_runtime_source_fallback(self):
        with patch.object(c,"command",side_effect=ValueError("native error")) as fake:
            with self.assertRaises(ValueError):c.read_sample(FRONT)
            fake.assert_called_once_with("/system/bin/dumpsys","battery")
    def test_profile_native_3_samples(self):
        with patch.object(c,"fingerprint",return_value=FRONT["firmware"]),patch.object(c.time,"sleep"),patch.object(c,"command",side_effect=[(DUMP,""),(NAMED,"")]+[(DUMP,""),(NAMED,"")]*3):
            p,samples=c.probe_profile()
            self.assertEqual(p,FRONT);self.assertEqual(len(samples),3);self.assertEqual(samples[0].temp,40)
    def test_profile_api_fallback(self):
        with patch.object(c,"fingerprint",return_value=FRONT["firmware"]),patch.object(c.time,"sleep"),patch.object(c,"command",side_effect=[("Permission Denial",""),(json.dumps(BAT),""),(NAMED,"")]+[(json.dumps(BAT),""),(NAMED,"")]*3):
            p,samples=c.probe_profile();self.assertEqual(p["battery_source"],"TERMUX_API");self.assertEqual(len(samples),3)
    def test_no_fallback_on_simulation(self):
        with patch.object(c,"fingerprint",return_value=FRONT["firmware"]),patch.object(c,"command",return_value=(DUMP+"\nUPDATES STOPPED","")) as fake:
            with self.assertRaisesRegex(ValueError,"simulated"):c.probe_profile()
            self.assertEqual(fake.call_count,1)
    def test_firmware_change(self):
        with tempfile.TemporaryDirectory() as d:
            f=Path(d)/"profile";f.write_text(json.dumps(FRONT))
            with patch.object(c,"fingerprint",return_value=FRONT["firmware"]):self.assertEqual(c.load_profile(f),FRONT)
            with patch.object(c,"fingerprint",return_value="OTHER"):
                with self.assertRaises(ValueError):c.load_profile(f)
    def test_panel_typed(self):
        d=dict(temperature_source="HAL_CPU_TYPED",cpu_sensors={"cluster0":39,"cluster1":40},temperature_cpu0_c=None,temperature_cpu1_c=None,battery_source="DUMPSYS_BATTERY",installer_revision="android13-r2")
        r=panel.parse_status(3,0,status06(**d),now=101);self.assertTrue(r["fresh"]);self.assertEqual(r["state"]["cpu_sensors"],d["cpu_sensors"])
        d["temperature_cpu_c"]=70
        self.assertFalse(panel.parse_status(3,0,status06(**d),now=101)["fresh"])
    def test_device_variants(self):
        for args,ok in [
            (["33","SM-A202F","SM-A202F","a20e","a20e","arm64-v8a,armeabi-v7a"],True),
            (["33","crDroid","SM-A202F","generic_arm64","a20e","arm64-v8a"],True),
            (["33","AOSP","","a20eea","","arm64-v8a"],True),
            (["33","SM-A205F","","a20e","","arm64-v8a"],False),
            (["33","AOSP","","generic_arm64","","arm64-v8a"],False),
            (["30","SM-A202F","","a20e","","arm64-v8a"],False),
            (["33","SM-A202F","","a20e","","armeabi-v7a"],False)]:
            p=subprocess.run(["bash","-c",'source "$1"; shift; terra_device_ok "$@"',"test",str(ROOT/"telefon/device-check.sh"),*args])
            self.assertEqual(p.returncode==0,ok,args)

    def test_prepare_mock_adb(self):
        # Exercise the real staging shell with a fake authorized A20e and no actual ADB.
        with tempfile.TemporaryDirectory() as d:
            root=Path(d); pc=root/".config/verus-farm";pc.mkdir(parents=True)
            subprocess.run(["ssh-keygen","-q","-t","ed25519","-N","","-f",str(pc/"id_ed25519")],check=True)
            bin=root/"bin";bin.mkdir();adb=bin/"adb"
            adb.write_text(r"""#!/usr/bin/env python3
import os,sys,shutil,pathlib
a=sys.argv[1:]
assert a[:2]==["-s","fake-device"],a
a=a[2:]
props={"ro.serialno":"TESTSERIAL","ro.product.model":"LineageOS","ro.product.vendor.model":"SM-A202F","ro.product.device":"generic_arm64","ro.product.vendor.device":"a20e","ro.build.version.release":"13","ro.build.version.sdk":"33","ro.product.cpu.abilist":"arm64-v8a","ro.build.fingerprint":"test/fingerprint"}
stage=pathlib.Path(os.environ["HOME"])/"staged"
with open(pathlib.Path(os.environ["HOME"])/"adb.log","a") as f:f.write(" ".join(a)+"\n")
if a==["get-state"]:print("device")
elif a[:2]==["shell","getprop"]:print(props[a[2]])
elif a[:3]==["shell","pm","path"]:print("package:/data/app/test.apk")
elif a[:3]==["shell","pm","grant"]:pass
elif a[:3]==["shell","dumpsys","package"]:print("android.permission.DUMP: granted=true")
elif a[:3]==["shell","test","-e"]:sys.exit(1 if not stage.exists() else 0)
elif a[:2]==["shell","mkdir"]:stage.mkdir()
elif a[0]=="push":shutil.copytree(a[1],stage,dirs_exist_ok=True)
else:raise SystemExit("unexpected "+str(a))
""")
            adb.chmod(0o700)
            env=dict(os.environ,HOME=str(root),PATH=str(bin)+":"+os.environ["PATH"])
            def prepare(): return subprocess.run(["bash",str(ROOT/"prepare-v06.sh"),"12","fake-device"],input="TAK\n",text=True,capture_output=True,env=env)
            result=prepare();self.assertEqual(result.returncode,0,result.stderr+result.stdout)
            self.assertEqual((root/"staged/worker").read_text().strip(),"12")
            self.assertEqual((root/"staged/expected-firmware").read_text().strip(),"test/fingerprint")
            self.assertFalse((root/"staged/id_ed25519").exists())
            subprocess.run(["sha256sum","-c","SHA256SUMS"],cwd=root/"staged",check=True,capture_output=True)
            self.assertNotEqual(prepare().returncode,0)

if __name__=="__main__":unittest.main(verbosity=2)
