import importlib.machinery, importlib.util, os, subprocess, sys, tempfile, unittest
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent


def load(name, file):
    l = importlib.machinery.SourceFileLoader(name, str(ROOT / file))
    s = importlib.util.spec_from_loader(name, l)
    m = importlib.util.module_from_spec(s)
    l.exec_module(m)
    return m


CH = load("ch", "fp5-call-health")
QH = load("qh", "fp5-quiet-hours-apply")
GOOD = dict(mm=(True, 11, 3), ims=True, bridge=True, overlay="overlay", profile="full",
            wp=(False, False), health=0)


class CallHealthTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        CH.STATE = Path(self.tmp.name) / "st"
        CH.OFF = Path(self.tmp.name) / "off"
        self.notes, self.closed, self.rechecks, self.logs = [], [], [], []

    def tearDown(self):
        self.tmp.cleanup()

    def run_(self, now, hour=12, **over):
        p = dict(GOOD, **over)
        probes = {k: (lambda v=v: v) for k, v in p.items()}

        def notifier(text, critical, rep):
            self.notes.append((text, critical, rep))
            return 42
        CH.main(probes=probes, now=now, hour=hour, notifier=notifier, closer=self.closed.append,
                rechecker=self.rechecks.append, log=self.logs.append)
        import json
        return json.loads((CH.STATE / "status.json").read_text())

    def test_all_good_no_notification(self):
        s = self.run_(1000)
        self.assertTrue(s["ok"])
        self.assertEqual(self.notes, [])

    def test_sim_locked_is_critical_and_persistent(self):
        self.run_(1000, mm=(True, 2, 2))
        self.assertEqual(len(self.notes), 1)
        self.assertTrue(self.notes[0][1])
        self.assertIn("SIM is locked", self.notes[0][0])
        self.run_(1900, mm=(True, 2, 2))
        self.assertEqual(len(self.notes), 1, "same problem: not re-sent")
        self.run_(2800)
        self.assertEqual(self.closed, [42], "closed once fixed")

    def test_pin2_is_not_locked(self):
        self.assertTrue(self.run_(1000, mm=(True, 11, 3))["ok"])

    def test_ims_grace_then_critical(self):
        self.run_(1000, ims=False)
        self.assertEqual(self.notes, [])
        self.assertEqual(len(self.rechecks), 1, "re-run scheduled after the 5 min grace")
        self.assertGreater(self.rechecks[0], 300)
        self.run_(1000 + 301, ims=False)
        self.assertEqual(len(self.notes), 1)
        self.assertIn("VoLTE has been offline for 5 min", self.notes[0][0])
        self.run_(1000 + 400, ims=True)
        self.assertEqual(self.closed, [42])

    def test_ims_flap_resets_timer(self):
        self.run_(1000, ims=False)
        self.run_(1200, ims=True)
        self.run_(1400, ims=False)
        self.run_(1650, ims=False)
        self.assertEqual(self.notes, [])

    def test_imsd_absent_counts_as_offline(self):
        self.run_(0, ims=None)
        self.run_(400, ims=None)
        self.assertEqual(len(self.notes), 1)

    def test_warn_items(self):
        self.run_(1000, bridge=False, overlay="system", health=2)
        t, crit, _ = self.notes[0]
        self.assertFalse(crit)
        for s in ("Car call control", "without the patched", "2 carried"):
            self.assertIn(s, t)

    def test_quiet_profile(self):
        self.assertTrue(self.run_(1000, hour=23, profile="silent")["ok"])
        self.assertFalse(self.run_(2000, hour=8, profile="silent")["ok"])

    def test_info_items_do_not_notify(self):
        s = self.run_(1000, wp=(True, True))
        self.assertTrue(s["ok"])
        self.assertEqual({p["id"] for p in s["problems"]}, {"route0", "cvsd"})
        self.assertEqual(self.notes, [])

    def test_changed_problem_replaces_notification(self):
        self.run_(1000, bridge=False)
        self.run_(1100, bridge=False, mm=(True, 2, 2))
        self.assertEqual(len(self.notes), 2)
        self.assertEqual(self.notes[1][2], 42, "replaces the first notification")

    def test_off_switch(self):
        CH.OFF.write_text("")
        CH.main(probes={}, now=0, hour=12, notifier=None, log=self.logs.append)
        self.assertIn("off", self.logs[0])

    def test_redact(self):
        s = CH.redact("x AA:BB:CC:DD:EE:FF 192.0.2.20 sip:+4712345678@ims +4712345678")
        for bad in ("AA:BB", "192.0", "4712345678", "sip:"):
            self.assertNotIn(bad, s)

    def test_wp_state_parse(self):
        d = Path(self.tmp.name) / "wp"
        d.mkdir()
        (d / "default-routes").write_text('[default-routes]\nbluez_card.XX:output:handsfree-input={"mute":false, '
                                          '"channelMap":["MONO"], "channelVolumes":[0.000000]}\n')
        (d / "bluetooth-autoswitch").write_text("[bluetooth-autoswitch]\nsaved-headset-profile:bluez_card.XX=headset-head-unit-cvsd\n")
        CH.WP_STATE = d
        self.assertEqual(CH.probe_wp_state(), (True, True))
        (d / "default-routes").write_text('x:handsfree-input={"channelVolumes":[0.650000]}\n')
        self.assertEqual(CH.probe_wp_state()[0], False)


class OverlayProbeTest(unittest.TestCase):
    def test_replaced_overlay_still_counts(self):
        d = tempfile.mkdtemp()
        maps = Path(d) / "maps"
        maps.write_text("7f0000-7f1000 r-xp 0 b3:1 12 /var/lib/fp5-oot/spa-hfp/spa-0.2/bluez5/libspa-bluez5.so (deleted)\n")
        real_run, real_path = CH.run, CH.Path
        CH.run = lambda argv, timeout=8: (0, "77\n")
        CH.Path = lambda p: maps if p == "/proc/77/maps" else real_path(p)
        try:
            self.assertEqual(CH.probe_overlay(), "overlay")
            maps.write_text("7f0000-7f1000 r-xp 0 b3:1 12 /usr/lib/aarch64-linux-gnu/spa-0.2/bluez5/libspa-bluez5.so\n")
            self.assertEqual(CH.probe_overlay(), "system")
        finally:
            CH.run, CH.Path = real_run, real_path


class QuietHoursTest(unittest.TestCase):
    def go(self, hour, cur):
        sets, logs = [], []
        QH.apply("end", hour, get=lambda: cur, set_=lambda v: (sets.append(v), True)[1], log=logs.append)
        return sets

    def test_catch_up_inside_quiet_hours_does_nothing(self):
        for h in (21, 23, 0, 3, 6):
            self.assertEqual(self.go(h, "silent"), [], h)

    def test_outside_quiet_hours_sets_full(self):
        for h in (7, 8, 12, 20):
            self.assertEqual(self.go(h, "silent"), ["full"], h)

    def test_already_full_no_write(self):
        self.assertEqual(self.go(9, "full"), [])

    def test_units(self):
        t = (ROOT / "systemd/fp5-quiet-hours-off.timer.d/50-fp5-persistent.conf").read_text()
        self.assertIn("Persistent=true", t)
        s = (ROOT / "systemd/fp5-quiet-hours-off.service.d/50-fp5-window.conf").read_text()
        self.assertIn("ExecStart=\nExecStart=%h/.local/bin/fp5-quiet-hours-apply end", s)
        timer = (ROOT / "systemd/fp5-call-health.timer").read_text()
        self.assertIn("OnCalendar=*:0/15", timer)
        svc = (ROOT / "systemd/fp5-call-health.service").read_text()
        self.assertIn("Wants=fp5-health.service", svc)


class ResumeCheckTest(unittest.TestCase):
    def test_runs_health_on_resume_only(self):
        with tempfile.TemporaryDirectory() as d:
            log = os.path.join(d, "calls")
            for name, body in (("gdbus", "printf '%s\\n' "
                                "\"/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (true,)\" "
                                "\"/org/freedesktop/login1: org.freedesktop.login1.Manager.PrepareForSleep (false,)\" "
                                "\"/org/freedesktop/login1: org.freedesktop.login1.Manager.SessionNew ('3', '/x')\""),
                               ("systemctl", 'echo "$*" >> ' + log)):
                p = os.path.join(d, name)
                Path(p).write_text("#!/bin/sh\n" + body + "\n")
                os.chmod(p, 0o755)
            env = dict(os.environ, PATH=d + ":" + os.environ["PATH"], FP5_RESUME_DELAY="0")
            subprocess.run(["sh", str(ROOT / "fp5-resume-check")], env=env, timeout=10, check=True)
            self.assertEqual(Path(log).read_text().splitlines(),
                             ["--user start --no-block fp5-call-health.service"])


if __name__ == "__main__":
    unittest.main()
