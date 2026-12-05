import importlib.machinery
import importlib.util
import os
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
_l = importlib.machinery.SourceFileLoader("wd", os.path.join(os.path.dirname(HERE), "fp5-modem-ps-watchdog"))
_s = importlib.util.spec_from_loader("wd", _l)
W = importlib.util.module_from_spec(_s)
_l.exec_module(W)

MMCLI_K = """modem.generic.state                             : connected
modem.generic.power-state                       : on
modem.generic.signal-quality.value              : 49
modem.generic.access-technologies.length        : 2
modem.generic.access-technologies.value[1]      : lte
modem.generic.access-technologies.value[2]      : 5gnr
modem.3gpp.registration-state                   : home
modem.3gpp.packet-service-state                 : attached
modem.generic.bearers.length                    : 2
modem.generic.bearers.value[1]                  : /org/freedesktop/ModemManager1/Bearer/2
modem.generic.bearers.value[2]                  : /org/freedesktop/ModemManager1/Bearer/1
"""


def snap(state="registered", reg="home", ps="detached", signal=60, bearers=()):
    return {"state": state, "power": "on", "reg": reg, "ps": ps, "signal": signal, "bearers": list(bearers)}


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.mkdtemp()
        self.rl = W.RateLimit(os.path.join(self.tmp, "c.json"), 600, 3)
        self.w = W.Watch()
        self.errs = 0
        self.call = False
        W.CFG["DRY_RUN"] = True
        W.internal_errors = lambda now, win: self.errs
        W.call_active = lambda: self.call
        self.t = 1000.0       # monotonic
        self.wall = 1_000_000.0
        self.out = []
        W.log = self.out.append

    def poll(self, s, data=True, dt=15.0):
        self.t += dt
        self.wall += dt
        return W.decide_and_act(self.w, self.rl, s, data, self.t, self.wall)

    def hold(self, s, secs, data=True):
        r = "none"
        for _ in range(int(secs // 15)):
            r = self.poll(s, data)
            if r != "none":
                return r
        return r


class Trigger(Base):
    def test_detached_90s_triggers(self):
        self.assertEqual(self.hold(snap(), 75), "none")
        self.assertEqual(self.poll(snap()), "none")  # 90 s mark reached on next
        self.assertEqual(self.hold(snap(), 30), "dry-cycle")

    def test_internal_errors_trigger_early(self):
        self.errs = 3
        self.assertEqual(self.poll(snap()), "dry-cycle")

    def test_two_internal_errors_not_enough(self):
        self.errs = 2
        self.assertEqual(self.poll(snap()), "none")

    def test_roaming_counts(self):
        self.assertEqual(self.hold(snap(reg="roaming"), 120), "dry-cycle")


class NeverActs(Base):
    def test_no_coverage_searching(self):
        for reg in ("searching", "idle", "denied", "unknown"):
            self.setUp()
            self.errs = 5
            self.assertEqual(self.hold(snap(reg=reg, state="enabled"), 600), "none", reg)

    def test_poor_coverage_2g_attached(self):
        self.assertEqual(self.hold(snap(ps="attached", signal=12), 600), "none")

    def test_2g_attached_good_signal(self):
        self.assertEqual(self.hold(snap(ps="attached"), 600), "none")

    def test_poor_signal_detached(self):
        self.errs = 5
        self.assertEqual(self.hold(snap(signal=10), 600), "none")
        self.assertTrue(any("poor signal" in m for m in self.out))

    def test_signal_unknown_does_not_block(self):
        self.assertEqual(self.hold(snap(signal=None), 120), "dry-cycle")

    def test_data_off_or_unknown(self):
        self.assertEqual(self.hold(snap(), 600, data=False), "none")
        self.assertEqual(self.hold(snap(), 600, data=None), "none")

    def test_sim_locked_disabled_failed(self):
        for st in ("locked", "disabled", "disabling", "enabling", "failed", "initializing", "unknown"):
            self.setUp()
            self.errs = 5
            self.assertEqual(self.hold(snap(state=st), 300), "none", st)

    def test_no_modem(self):
        self.assertEqual(self.hold(None, 300), "none")

    def test_call_active_or_unknown(self):
        self.call = True
        self.assertEqual(self.hold(snap(), 300), "none")
        self.call = None
        self.assertEqual(self.hold(snap(), 300), "none")
        self.assertTrue(any("call" in m for m in self.out))

    def test_resume_grace_and_timer_reset(self):
        self.hold(snap(), 60)
        self.w.resumed(self.t, 60)
        self.assertEqual(self.hold(snap(), 45), "none")      # still in grace
        self.assertEqual(self.hold(snap(), 180), "dry-cycle")  # then needs a fresh 90 s

    def test_blip_resets_timer(self):
        self.hold(snap(), 75)
        self.poll(snap(ps="attached"))
        self.assertEqual(self.hold(snap(), 60), "none")

    def test_searching_blip_resets_timer(self):
        self.hold(snap(), 75)
        self.poll(snap(reg="searching", state="enabled"))
        self.assertEqual(self.hold(snap(), 60), "none")


class RateLimitTests(Base):
    def test_min_gap_then_hour_cap(self):
        self.errs = 5
        self.assertEqual(self.poll(snap()), "dry-cycle")          # 1
        self.assertEqual(self.hold(snap(), 540), "none")           # within 10 min
        self.assertEqual(self.hold(snap(), 90), "dry-cycle")       # 2 after >10 min
        self.assertEqual(self.hold(snap(), 600), "dry-cycle")      # 3
        self.assertEqual(self.hold(snap(), 900), "none")           # 4th inside the hour: capped
        self.assertTrue(any("max 3" in m for m in self.out))
        self.assertEqual(self.hold(snap(), 3600), "dry-cycle")     # hour passed

    def test_state_survives_restart(self):
        self.errs = 5
        self.poll(snap())
        rl2 = W.RateLimit(os.path.join(self.tmp, "c.json"), 600, 3)
        ok, _ = rl2.check(self.wall + 60)
        self.assertFalse(ok)
        ok, _ = rl2.check(self.wall + 700)
        self.assertTrue(ok)

    def test_corrupt_state_file_is_ignored(self):
        p = os.path.join(self.tmp, "bad.json")
        with open(p, "w") as f:
            f.write("{not json")
        self.assertEqual(W.RateLimit(p, 600, 3).times, [])

    def test_log_not_repeated_every_poll(self):
        self.errs = 5
        self.poll(snap())
        n = len(self.out)
        for _ in range(10):
            self.poll(snap())
        skips = [m for m in self.out[n:] if m.startswith("SKIP")]
        self.assertEqual(len(skips), 1)


class Wwan(unittest.TestCase):
    def test_release_after_off_once(self):
        w = W.Watch()
        s = snap(state="disabling")
        self.assertFalse(w.wwan_check(s, False, 100, 20))
        self.assertFalse(w.wwan_check(s, False, 115, 20))
        self.assertTrue(w.wwan_check(s, False, 121, 20))
        w.ims_released = True
        self.assertFalse(w.wwan_check(s, False, 200, 20))

    def test_wwan_on_resets(self):
        w = W.Watch()
        w.wwan_check(snap(), False, 100, 20)
        w.wwan_check(snap(), True, 110, 20)
        self.assertIsNone(w.wwan_off_since)
        self.assertFalse(w.wwan_check(snap(), None, 500, 20))   # unknown never releases


class Parse(unittest.TestCase):
    def test_snapshot(self):
        W.run = lambda a, t=20: (0, MMCLI_K)
        s = W.modem_snapshot()
        self.assertEqual((s["state"], s["reg"], s["ps"], s["signal"], s["tech"]),
                         ("connected", "home", "attached", 49, ("lte", "5gnr")))
        self.assertEqual(len(s["bearers"]), 2)

    def test_no_modem(self):
        W.run = lambda a, t=20: (1, "")
        self.assertIsNone(W.modem_snapshot())

    def test_internal_regex(self):
        line = "<wrn> [modem0] packet service attach in 3GPP network failed: Couldn't set packet service state: QMI protocol error (3): 'Internal'"
        self.assertTrue(W.INTERNAL_RE.search(line))
        self.assertFalse(W.INTERNAL_RE.search("packet service attach in 3GPP network failed: Operation was cancelled"))

    def test_access_techs_order_and_aliases(self):
        d = {
            "modem.generic.access-technologies.value[1]": "5gnr",
            "modem.generic.access-technologies.value[2]": "lte",
            "modem.generic.access-technologies.value[3]": "NR",
        }
        self.assertEqual(W.access_techs(d), ("lte", "5gnr"))
        self.assertEqual(W.access_techs({"modem.generic.access-technologies.value[1]": "edge, 4g"}),
                         ("gsm", "lte"))
        self.assertEqual(W.access_techs({}), ())


class RatLog(unittest.TestCase):
    def setUp(self):
        self.w = W.Watch()
        self.out = []
        W.log = self.out.append

    def test_startup_and_change_only(self):
        s = snap()
        s["tech"] = ("lte", "5gnr")
        self.assertTrue(W.log_rat_if_changed(self.w, s, True))
        self.assertTrue(self.out[-1].startswith("rat: tech=lte,5gnr reg=home ps=detached"))
        self.assertIn("signal=60%", self.out[-1])
        self.assertIn("wwan=on", self.out[-1])
        n = len(self.out)
        # signal / ps / wwan changes must not log
        s2 = dict(s, signal=20, ps="attached")
        self.assertFalse(W.log_rat_if_changed(self.w, s2, False))
        self.assertEqual(len(self.out), n)
        # registration change logs
        s3 = dict(s, reg="searching", state="enabled")
        self.assertTrue(W.log_rat_if_changed(self.w, s3, True))
        self.assertIn("reg=searching", self.out[-1])
        # RAT change logs
        s4 = dict(s, tech=("gsm",), reg="home")
        self.assertTrue(W.log_rat_if_changed(self.w, s4, True))
        self.assertIn("tech=gsm ", self.out[-1])
        # same key again is silent
        n = len(self.out)
        self.assertFalse(W.log_rat_if_changed(self.w, dict(s4, signal=10), True))
        self.assertEqual(len(self.out), n)

    def test_no_modem_and_force(self):
        self.assertTrue(W.log_rat_if_changed(self.w, None, None))
        self.assertEqual(self.out[-1], "rat: no modem")
        self.assertFalse(W.log_rat_if_changed(self.w, None, None))
        self.assertTrue(W.log_rat_if_changed(self.w, None, None, force=True))
        self.assertEqual(self.out.count("rat: no modem"), 2)



def lo(tech=("gsm",), **kw):
    s = snap(ps="attached", **kw)
    s["tech"] = tuple(tech)
    return s


def hi(**kw):
    s = snap(ps="attached", **kw)
    s["tech"] = ("lte", "5gnr")
    return s


class NudgeTests(unittest.TestCase):
    def setUp(self):
        self.n = W.Nudger(20, [60, 120, 240], 6, 60)
        self.t = 1000.0
        self.acts = []

    def go(self, s, secs, hotspot=True, call=False, wwan=True, dt=5.0, resume_until=0.0):
        """Advance in dt steps; record the times (relative) where a nudge fired."""
        for _ in range(int(secs // dt)):
            self.t += dt
            a, _note = self.n.step(s, wwan, hotspot, call, self.t, resume_until)
            if a == "nudge":
                self.acts.append(self.t)

    def test_fires_after_20s_only(self):
        self.go(lo(), 15)
        self.assertEqual(self.acts, [])
        self.go(lo(), 10)
        self.assertEqual(len(self.acts), 1)

    def test_backoff_1_2_4_4(self):
        self.go(lo(), 20 + 60 + 120 + 240 + 240 + 5)
        gaps = [b - a for a, b in zip(self.acts, self.acts[1:])]
        self.assertEqual(len(self.acts), 5)
        self.assertEqual(gaps, [60, 120, 240, 240])

    def test_hour_cap(self):
        self.go(lo(), 3600 - 30)
        self.assertEqual(len(self.acts), 6)
        self.go(lo(), 600)
        self.assertGreaterEqual(len(self.acts), 7)   # older ones aged out of the hour

    def test_no_hotspot_never(self):
        self.go(lo(), 600, hotspot=False)
        self.go(lo(), 600, hotspot=None)
        self.assertEqual(self.acts, [])

    def test_lte_or_5g_never_and_resets(self):
        self.go(lo(), 30)
        self.assertEqual(len(self.acts), 1)
        self.go(hi(), 300)
        self.assertEqual(len(self.acts), 1)
        self.assertEqual(self.n.count, 0)
        self.go(lo(), 25)           # a fresh 2G episode starts again at 20 s, backoff reset
        self.assertEqual(len(self.acts), 2)

    def test_hotspot_stop_resets_backoff(self):
        self.go(lo(), 30)
        self.go(lo(), 70)           # second nudge at 60 s gap
        self.assertEqual(len(self.acts), 2)
        self.go(lo(), 10, hotspot=False)
        self.assertEqual(self.n.count, 0)
        self.go(lo(), 25)
        self.assertEqual(len(self.acts), 3)

    def test_call_active_or_unknown_blocks_and_restarts_the_20s(self):
        self.go(lo(), 300, call=True)
        self.go(lo(), 300, call=None)
        self.assertEqual(self.acts, [])
        self.go(lo(), 15)           # the 20 s are continuous: starts only now
        self.assertEqual(self.acts, [])
        self.go(lo(), 10)
        self.assertEqual(len(self.acts), 1)

    def test_interruption_restarts_arm_timer_but_keeps_backoff(self):
        self.go(lo(), 30)
        self.assertEqual(len(self.acts), 1)
        self.go(lo(), 10, call=True)
        self.go(lo(), 40)           # still inside the 60 s gap after the first nudge
        self.assertEqual(len(self.acts), 1)
        self.go(lo(), 30)
        self.assertEqual(len(self.acts), 2)

    def test_not_registered_wwan_off_or_resume_grace(self):
        self.go(lo(reg="searching", state="enabled"), 300)
        self.go(lo(state="locked"), 300)
        self.go(lo(), 300, wwan=False)
        self.go(lo(), 300, wwan=None)
        self.go(lo(), 60, resume_until=self.t + 100)
        self.assertEqual(self.acts, [])

    def test_umts_counts_and_empty_tech_does_not(self):
        self.go(lo(tech=("umts",)), 25)
        self.assertEqual(len(self.acts), 1)
        self.setUp()
        s = lo()
        s["tech"] = ()
        self.go(s, 300)
        self.assertEqual(self.acts, [])

    def test_fast_poll_flag(self):
        self.go(lo(), 5)
        self.assertTrue(self.n.fast)
        self.go(lo(), 5, hotspot=False)
        self.assertFalse(self.n.fast)

    def test_outcome_improved_and_no_change(self):
        self.go(lo(), 25)
        self.n.started(self.t)
        self.assertIsNone(self.n.outcome(lo(), self.t + 10))
        self.assertIn("improved tech=lte,5gnr after 12s", self.n.outcome(hi(), self.t + 12))
        self.assertIsNone(self.n.outcome(hi(), self.t + 13))      # reported once
        self.n.started(self.t)
        self.assertIn("no change after 60s (tech=gsm)", self.n.outcome(lo(), self.t + 60))

    def test_undo_frees_the_slot(self):
        self.go(lo(), 25)
        self.assertEqual(self.n.count, 1)
        self.n.undo()
        self.assertEqual((self.n.count, self.n.last, len(self.n.times)), (0, None, 0))


class NudgeIO(unittest.TestCase):
    def setUp(self):
        self.out = []
        W.log = self.out.append
        self.calls = []

        def fake_run(a, t=20):
            self.calls.append(list(a))
            if a[1:3] == ["-t", "-f"]:
                return 0, "wifi:connected:abc-uuid\nwifi-p2p:disconnected:\ngsm:connected:\n"
            if "802-11-wireless.mode" in a:
                return 0, self.mode + "\n"
            return 0, ""
        W.run = fake_run
        self.mode = "ap"

    def test_hotspot_detection(self):
        self.assertTrue(W.hotspot_active())
        self.mode = "infrastructure"
        self.assertFalse(W.hotspot_active())
        self.mode = ""
        self.assertFalse(W.hotspot_active())
        W.run = lambda a, t=20: (1, "")
        self.assertIsNone(W.hotspot_active())

    def test_nudge_runs_only_register_home(self):
        W.CFG["DRY_RUN"] = False
        W.do_nudge(lo(), 1)
        self.assertEqual(self.calls, [["mmcli", "-m", "any", "--3gpp-register-home"]])
        self.assertIn("rat: nudge 1: 2g+hotspot tech=gsm signal=60%: mmcli --3gpp-register-home rc=0", self.out[-1])
        for bad in ("--disable", "--set-power-state-low", "--set-allowed-modes", "--simple-disconnect"):
            self.assertFalse(any(bad in " ".join(c) for c in self.calls))

    def test_dry_run_touches_nothing(self):
        W.CFG["DRY_RUN"] = True
        W.do_nudge(lo(), 2)
        self.assertEqual(self.calls, [])
        self.assertIn("DRY-RUN", self.out[-1])
        W.CFG["DRY_RUN"] = False

    def test_parse_backoff(self):
        self.assertEqual(W.parse_backoff("60,120, 240"), [60.0, 120.0, 240.0])
        self.assertEqual(W.parse_backoff("x"), [60.0, 120.0, 240.0])


if __name__ == "__main__":
    unittest.main()
