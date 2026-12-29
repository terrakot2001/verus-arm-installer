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
