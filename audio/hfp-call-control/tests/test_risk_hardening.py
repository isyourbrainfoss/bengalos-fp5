"""Regression tests for fix/call-risk-hardening (2026-12-01): risk items
2 (ring on phone / HFP only after answer), 5 (CS calls: no car HFP,
speakerphone), 6 (car link lost mid-call -> handset), 7 (speaker floor only
at start or at 0%), 8 (prefer the car among several HFP devices),
10 (pactl subscribe / cache / journal rate limit)."""
import os, sys, tempfile, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
from test_units import A, bridge, FakePactl, FakeAudio, FakeInv, FakeBus, CAR, CAR_IDX, SINK, LOOP  # noqa: E402

PH_SINK = "alsa_output.platform-sound.HiFi__Speaker__sink"
PH_EAR = "alsa_output.platform-sound.VoiceCall__Earpiece__sink"
PH_MIC = "alsa_input.platform-sound.HiFi__Mic1__source"


class PhonePactl(FakePactl):
    """FakePactl plus the real phone card (HiFi / Voice Call profiles) and an
    optional second HFP device (headphones)."""
    def __init__(self, *a, headphones=False, car_desc="Tesla Model Y", **kw):
        super().__init__(*a, **kw)
        self.phone_profile = "HiFi"
        self.headphones = headphones
        self.car_desc = car_desc

    def json(self, what):
        out = super().json(what)
        if what == "cards":
            out[0] = {"index": 3, "name": A.PHONE_CARD, "active_profile": self.phone_profile,
                      "profiles": {"HiFi": {}, A.HANDSET_PROFILE: {}, "Voice Call (Mic1, Speaker)": {}}}
            for c in out:
                if c["name"] == CAR:
                    c["properties"] = {"device.description": self.car_desc}
            if self.headphones:
                out.insert(1, {"index": 9, "name": "bluez_card.YY_YY", "active_profile": "a2dp-sink",
                               "properties": {"device.description": "BT20 Pro"},
                               "profiles": {"a2dp-sink": {"available": True},
                                            "headset-head-unit": {"available": True}}})
        if what == "sinks":
            ph = PH_EAR if self.phone_profile.startswith("Voice Call") else PH_SINK
            out = [dict(s, name=ph) if s["name"] == "alsa_output.speaker" else s for s in out]
        if what == "sources":
            out = [dict(s, name=PH_MIC) if s["name"] == "alsa_input.mic" else s for s in out]
        return out

    def set(self, *a):
        if a[0] == "set-card-profile" and a[1] == A.PHONE_CARD:
            self.calls.append(a)
            self.phone_profile = a[2]
            return True
        if a[0] == "move-sink-input" and a[2].startswith("alsa_output.platform-sound"):
            self.calls.append(a)
            for s in self.inputs:
                if str(s["index"]) == a[1]:
                    s["sink"] = 1
            return True
        if a[0] == "move-source-output" and a[2] == PH_MIC:
            self.calls.append(a)
            for s in self.outputs:
                if str(s["index"]) == a[1]:
                    s["source"] = 10
            return True
        return super().set(*a)


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.logs, self.spk, self.adc = [], [], []

    def tearDown(self):
        self.tmp.cleanup()

    def router(self, p, timers=False, clock=None, tf=None):
        kw = {}
        if clock:
            kw["clock"] = clock
        return A.AudioRouter(pactl=p, log=self.logs.append, timers=timers,
                             state_path=os.path.join(self.tmp.name, "s.json"),
                             pause_fn=lambda log: None,
                             transport_fail_fn=tf or (lambda *_: False),
                             speaker_fn=lambda on: (self.spk.append(on), True)[1],
                             adc1_fn=lambda: (self.adc.append(1), True)[1], **kw)

    def assertClean(self):
        for m in self.logs:
            self.assertNotIn("bluez_", m)
            self.assertNotIn("XX", m)
            self.assertNotIn("YY", m)


# ---------------- item 2: HFP only once the call is answered ----------------
class FA(FakeAudio):
    def cs_calls_changed(self, n):
        self.ev.append("cs=%d" % n)


class FakeSigBus:
    def emit_signal(self, *a):
        pass

    def register_object(self, *a):
        return 1

    def unregister_object(self, *a):
        pass


class RingThenAnswerTest(unittest.TestCase):
    def _b(self):
        a = FA()
        b = bridge.Bridge(FakeSigBus(), FakeBus(), None, audio=a, allow_uids={0})
        b._uid_of = lambda s: 0
        b.ofono_modem, b.ofono_online = "/imsd", True
        return a, b

    def test_ringing_incoming_does_not_switch_car(self):
        a, b = self._b()
        c = b._add_call("/imsd/voicecall01", {"State": "incoming"})
        self.assertEqual(a.ev[-2:], ["live=0", "cs=0"], "ringtone must stay on A2DP/phone while ringing")
        b._set_call_state(c, bridge.MM_CALL_STATE["active"], 0)
        self.assertEqual(a.ev[-2:], ["live=1", "cs=0"], "answered on the phone -> car HFP")

    def test_car_accept_engages_before_imsd_reports_active(self):
        a, b = self._b()
        c = b._add_call("/imsd/voicecall01", {"State": "incoming"})
        inv = FakeInv()
        b._method(None, ":1.5", c.path, bridge.IF_CALL, "Accept", None, inv)
        self.assertTrue(c.car_answered)
        self.assertIn("live=1", a.ev)
        self.assertEqual(c.state, bridge.MM_CALL_STATE["incoming"])

    def test_outgoing_engages_at_once(self):
        a, b = self._b()
        b._add_call("/imsd/voicecall01", {"State": "dialing"})
        self.assertEqual(a.ev[-2:], ["live=1", "cs=0"])

    def test_missed_call_never_touches_car(self):
        a, b = self._b()
        b._add_call("/imsd/voicecall01", {"State": "incoming"})
        b._remove_call("/imsd/voicecall01")
        self.assertNotIn("live=1", a.ev)


# ---------------- item 5: CS calls ----------------
class CsCallTest(Base):
    def test_cs_call_not_counted_as_car_call(self):
        a = FA()
        b = bridge.Bridge(FakeSigBus(), None, None, audio=a)
        c = bridge.Call(0, "/mm/Call/1", {"State": bridge.MM_CALL_STATE["active"],
                                           "Direction": bridge.MM_DIR_OUTGOING}, bridge.ORIGIN_CS)
        b.calls[c.backend_path] = c
        b._audio()
        self.assertEqual(a.ev, ["live=0", "cs=1"])

    def test_cs_dial_does_not_prepare_car(self):
        a = FA()
        b = bridge.Bridge(None, FakeBus(), None, audio=a)
        b.ims_ok, b.cs_ok = (lambda: False), (lambda: True)
        dialled = []
        b._dial_cs = lambda n, inv: dialled.append(n)
        b.create_call({"number": "12345678"}, FakeInv())
        self.assertEqual(dialled, ["12345678"])
        self.assertNotIn("prepare", a.ev)

    def test_cs_speakerphone_with_car(self):
        p = PhonePactl()
        r = self.router(p)
        r.cs_calls_changed(1)
        self.assertEqual(self.spk, [True])
        self.assertEqual(p.acts("set-card-profile"), [], "car stays on A2DP")
        self.assertTrue(any("speakerphone on" in m for m in self.logs))
        r.cs_calls_changed(0)
        self.assertEqual(self.spk, [True, False])
        self.assertClean()

    def test_cs_without_car_leaves_speaker_alone(self):
        p = PhonePactl()
        p.card_gone = True
        r = self.router(p)
        r.cs_calls_changed(1)
        r.cs_calls_changed(0)
        self.assertEqual(self.spk, [])


# ---------------- item 6: car link lost mid-call ----------------
class CarLostTest(Base):
    def _live_call(self):
        p = PhonePactl()
        r = self.router(p)
        r.calls_changed(1)
        p.spawn()
        r._watch_step()
        self.assertTrue(r.ready)
        return p, r

    def test_car_gone_moves_call_to_handset(self):
        p, r = self._live_call()
        p.card_gone = True
        self.assertFalse(r._mic_guard_step() and r.car_lost, "one tick is not enough")
        r._mic_guard_step()
        self.assertTrue(r.car_lost)
        self.assertEqual(self.adc, [1], "ADC1 on")
        self.assertIn(("set-card-profile", A.PHONE_CARD, A.HANDSET_PROFILE), p.calls)
        self.assertEqual(p.default_source, PH_MIC)
        self.assertTrue(p.default_sink.startswith("alsa_output.platform-sound"))
        self.assertEqual(p.stream(p.outputs, "pw-record")["source"], 10)
        self.assertEqual(p.stream(p.inputs, "pw-play")["sink"], 1)
        self.assertFalse(os.path.exists(r.state_path), "fp5-call-mic must see a handset call")
        self.assertClean()

    def test_no_reengage_and_hifi_at_end(self):
        p, r = self._live_call()
        p.card_gone = True
        r._mic_guard_step(); r._mic_guard_step()
        p.card_gone = False  # car back mid-call
        n = len(p.acts("set-card-profile"))
        r.calls_changed(2)
        r._mic_guard_step()
        self.assertEqual(len(p.acts("set-card-profile")), n, "no re-engage mid-call")
        r.calls_changed(0)
        self.assertEqual(p.phone_profile, "HiFi")
        # car reconnected on HFP after the call: back to A2DP once
        p.profile = "headset-head-unit"
        r.idle_check()
        self.assertEqual(p.profile, "a2dp-sink")
        self.assertIsNone(r.profile_back)

    def test_brief_dropout_is_ignored(self):
        p, r = self._live_call()
        p.card_gone = True
        r._mic_guard_step()
        p.card_gone = False
        r._mic_guard_step()
        p.card_gone = True
        r._mic_guard_step()
        self.assertFalse(r.car_lost)
        self.assertEqual(self.adc, [])


# ---------------- item 7: speaker floor ----------------
class SpeakerFloorTest(Base):
    def test_mid_call_respects_wheel_volume(self):
        p = PhonePactl()
        r = self.router(p)
        r.calls_changed(1)
        p.hfp_spk_vol = int(0.3 * 65536)
        n = len(p.acts("set-sink-volume"))
        r._mic_guard_step()
        self.assertEqual(len(p.acts("set-sink-volume")), n, "30% mid-call is the driver's choice")
        p.hfp_spk_vol = 0
        r._mic_guard_step()
        self.assertEqual(len(p.acts("set-sink-volume")), n + 1, "0% mid-call is raised")

    def test_start_floor_still_applies(self):
        p = PhonePactl(hfp_spk_vol=int(0.2 * 65536))
        r = self.router(p)
        r.calls_changed(1)
        self.assertTrue(any("(start)" in m and "car speaker volume" in m for m in self.logs), self.logs)


# ---------------- item 8: several HFP devices ----------------
class PickCarTest(Base):
    def test_prefers_tesla(self):
        p = PhonePactl(headphones=True)
        logs = []
        self.assertEqual(A.pick_car(p.json("cards"), logs.append)[0], CAR)
        self.assertEqual(logs, ["call: 2 Bluetooth HFP devices connected; using the car"])

    def test_no_hint_uses_first_and_warns(self):
        p = PhonePactl(headphones=True, car_desc="Car")
        logs = []
        self.assertEqual(A.pick_car(p.json("cards"), logs.append)[0], "bluez_card.YY_YY")
        self.assertIn("none looks like the car", logs[0])

    def test_engage_uses_car_with_headphones_connected(self):
        p = PhonePactl(headphones=True)
        r = self.router(p)
        r.calls_changed(1)
        self.assertEqual(p.acts("set-card-profile")[0][1], CAR)
        self.assertClean()


# ---------------- item 10: subscribe / cache / journal ----------------
class FakeRun:
    def __init__(self):
        self.n = 0

    def __call__(self, *args):
        self.n += 1
        return type("R", (), {"returncode": 0, "stdout": "[]" if "list" in args else "x\n", "stderr": ""})()


class PollingTest(Base):
    def test_pactl_cache_and_invalidate(self):
        t = [100.0]
        p = A.Pactl(clock=lambda: t[0])
        p._run = FakeRun()
        p.json("sinks"); p.json("sinks"); p.get("sink"); p.get("sink")
        self.assertEqual(p._run.n, 2)
        t[0] += 0.25
        p.json("sinks")
        self.assertEqual(p._run.n, 3)
        p.set("set-default-sink", "x")
        p.json("sinks")
        self.assertEqual(p._run.n, 5)

    def test_engage_interval(self):
        r = self.router(PhonePactl())
        self.assertEqual(r._engage_every_ms(), A.POLL_MS)
        r.subscriber = type("S", (), {"alive": True})()
        self.assertEqual(r._engage_every_ms(), A.POLL_EVENT_MS)

    def test_event_wakes_step_and_cleans_up(self):
        from gi.repository import GLib
        r = self.router(PhonePactl(), timers=True)
        steps = []
        r._poll(60000, 120000, lambda: (steps.append(1), len(steps) >= 2)[1], wake=True)
        self.assertEqual(len(steps), 1)
        self.assertEqual(len(r.wakers), 1)
        r._wake_all()
        self.assertEqual(len(steps), 2)
        self.assertEqual(r.wakers, {})
        self.assertEqual(r.pending, set())

    def test_journal_rate_limited(self):
        t = [50.0]
        calls = []
        r = self.router(PhonePactl(), timers=True, clock=lambda: t[0],
                        tf=lambda since: (calls.append(since), False)[1])
        r.saw_running = True
        for _ in range(4):
            r._transport_hard_fail({}, {})
        self.assertEqual(len(calls), 1)
        t[0] += 1.1
        r._transport_hard_fail({}, {})
        self.assertEqual(len(calls), 2)


if __name__ == "__main__":
    unittest.main()
