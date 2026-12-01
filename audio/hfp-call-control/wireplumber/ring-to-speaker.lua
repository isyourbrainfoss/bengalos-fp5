-- FP5 (BengalOS avvik, 2026-12-01, call-risk item 2): ringtones and alarms
-- always play on the phone's own speaker, never on the car (A2DP or a fresh
-- HFP/SCO sink) or headphones. On 30.11 the ringtone went into the car's new
-- SCO sink and the transport failed; with the car volume low or the car off
-- an alarm or an incoming call could go unheard.
--
-- Matches playback streams with media.role Ringtone/Alarm/Emergency (any
-- case) or event.id phone-incoming-call / alarm-clock-elapsed (feedbackd,
-- fp5-repeat-caller, fp5-clocks-alarm-sound). Runs before
-- linking/find-defined-target, so a remembered or metadata target cannot
-- send them to the car. Falls through (normal linking) if no phone sink is
-- available. Never logs node names (car sinks carry its Bluetooth address).
--
-- Installed: ~/.local/share/wireplumber/scripts/fp5/ring-to-speaker.lua
-- Loaded by: ~/.config/wireplumber/wireplumber.conf.d/62-fp5-ring-to-speaker.conf
-- (optional feature: a load error leaves WirePlumber running as before).
-- Takes effect at the next WirePlumber start (reboot).
-- Off: delete the conf.d file (and this script), then reboot.

lutils = require ("linking-utils")
cutils = require ("common-utils")
log = Log.open_topic ("s-linking")

local ROLES = { ringtone = true, alarm = true, emergency = true }
local EVENTS = { ["phone-incoming-call"] = true, ["alarm-clock-elapsed"] = true }
local PHONE_SINK = "alsa_output.platform-sound."

local function wants_speaker (props)
  if props ["item.node.direction"] ~= "output" then
    return false  -- not a playback stream
  end
  local mc = props ["media.class"] or ""
  if not mc:find ("^Stream/Output/Audio") then
    return false
  end
  local role = props ["media.role"]
  if role and ROLES [string.lower (role)] then
    return true
  end
  local ev = props ["event.id"]
  return ev ~= nil and EVENTS [ev] == true
end

SimpleEventHook {
  name = "fp5/ring-to-speaker",
  before = "linking/find-defined-target",
  interests = {
    EventInterest {
      Constraint { "event.type", "=", "select-target" },
    },
  },
  execute = function (event)
    local _, om, si, si_props, si_flags, target =
        lutils:unwrap_select_target_event (event)
    if target or not wants_speaker (si_props) then
      return
    end
    local best = nil
    for lnkbl in om:iterate {
      type = "SiLinkable",
      Constraint { "item.node.direction", "=", "input" },
      Constraint { "media.type", "=", "Audio" },
    } do
      local name = lnkbl.properties ["node.name"] or ""
      if name:sub (1, #PHONE_SINK) == PHONE_SINK and lutils.canLink (si_props, lnkbl) then
        if name:find ("Speaker", 1, true) then
          best = lnkbl
          break
        end
        best = best or lnkbl
      end
    end
    if best == nil then
      log:info (si, "fp5: ring/alarm stream: no phone sink, normal linking")
      return
    end
    log:info (si, string.format ("fp5: ring/alarm stream %d -> phone speaker", si.id))
    si_flags.has_defined_target = false
    event:set_data ("target", best)
  end
}:register ()
