"""Item 2: WirePlumber hook wireplumber/ring-to-speaker.lua, run against a
small mock of the WirePlumber 0.5 Lua API (needs the `lupa` module; skipped
without it)."""
import os, unittest

HERE = os.path.dirname(os.path.abspath(__file__))
SCRIPT = os.path.join(os.path.dirname(HERE), "wireplumber", "ring-to-speaker.lua")
try:
    try:
        from lupa import lua54 as lupa_mod
    except ImportError:
        import lupa as lupa_mod
except ImportError:
    lupa_mod = None

MOCK = r'''
local M = { hooks = {}, logs = {} }
package.preload["linking-utils"] = function ()
  local l = {}
  function l:unwrap_select_target_event (ev) return nil, ev.om, ev.si, ev.si.properties, ev.flags, ev.data.target end
  function l.canLink (a, b) return b.properties["ok"] ~= "no" end
  return l
end
package.preload["common-utils"] = function () return {} end
Log = { open_topic = function () return { info = function (_, _, m) table.insert(M.logs, m) end } end }
function Constraint (t) return t end
function EventInterest (t) return t end
function SimpleEventHook (t) return { register = function () table.insert(M.hooks, t) end } end
function M.om (nodes)
  return { iterate = function (_, q)
    local i = 0
    return function ()
      while true do
        i = i + 1
        local n = nodes[i]
        if n == nil then return nil end
        local ok = true
        for _, c in ipairs(q) do
          if n.properties[c[1]] ~= c[3] then ok = false end
        end
        if ok then return n end
      end
    end
  end }
end
function M.run (si_props, sinks, pre)
  local ev = { om = M.om(sinks), si = { id = 7, properties = si_props }, flags = {}, data = { target = pre } }
  function ev:set_data (k, v) self.data[k] = v end
  M.hooks[1].execute(ev)
  local t = ev.data.target
  return t and t.properties["node.name"] or nil
end
return M
'''


def sink(name, ok="yes"):
    return {"node.name": name, "item.node.direction": "input", "media.type": "Audio", "ok": ok}


@unittest.skipIf(lupa_mod is None, "lupa (Lua) not installed")
class RingToSpeakerTest(unittest.TestCase):
    def setUp(self):
        self.L = lupa_mod.LuaRuntime(unpack_returned_tuples=True)
        self.M = self.L.execute(MOCK)
        with open(SCRIPT) as f:
            self.L.execute(f.read())
        self.assertEqual(len(self.M.hooks), 1)
        self.assertEqual(self.M.hooks[1].before, "linking/find-defined-target")
        car = sink("bluez_output.XX.1")
        spk = sink("alsa_output.platform-sound.HiFi__Speaker__sink")
        self.sinks = [car, spk]

    def t(self, d):
        return self.L.table_from(d)

    def run_(self, props, sinks=None, pre=None):
        lst = [{"properties": self.t(s)} for s in (sinks or self.sinks)]
        return self.M.run(self.t(props), self.t([self.t(x) for x in lst]), pre)

    def stream(self, **kw):
        p = {"item.node.direction": "output", "media.class": "Stream/Output/Audio"}
        p.update(kw)
        return p

    def test_ringtone_role_goes_to_speaker(self):
        for role in ("Ringtone", "ringtone", "Alarm", "Emergency"):
            self.assertEqual(self.run_(self.stream(**{"media.role": role})),
                             "alsa_output.platform-sound.HiFi__Speaker__sink", role)

    def test_feedbackd_event_ids(self):
        for ev in ("phone-incoming-call", "alarm-clock-elapsed"):
            self.assertTrue(self.run_(self.stream(**{"event.id": ev, "media.role": "event"})).startswith(
                "alsa_output.platform-sound"))

    def test_music_and_notifications_untouched(self):
        self.assertIsNone(self.run_(self.stream(**{"media.role": "Music"})))
        self.assertIsNone(self.run_(self.stream(**{"event.id": "message-new-instant", "media.role": "event"})))
        self.assertIsNone(self.run_(self.stream()))

    def test_capture_streams_untouched(self):
        self.assertIsNone(self.run_({"item.node.direction": "input", "media.class": "Stream/Input/Audio",
                                     "media.role": "Ringtone"}))

    def test_no_phone_sink_falls_through(self):
        self.assertIsNone(self.run_(self.stream(**{"media.role": "Ringtone"}), sinks=[sink("bluez_output.XX.1")]))

    def test_other_phone_sink_when_no_speaker(self):
        self.assertEqual(self.run_(self.stream(**{"media.role": "Alarm"}),
                                   sinks=[sink("alsa_output.platform-sound.VoiceCall__Earpiece__sink")]),
                         "alsa_output.platform-sound.VoiceCall__Earpiece__sink")

    def test_logs_have_no_node_names(self):
        self.run_(self.stream(**{"media.role": "Ringtone"}))
        for m in self.M.logs.values():
            self.assertNotIn("bluez", m)
            self.assertNotIn("alsa_", m)


if __name__ == "__main__":
    unittest.main()
