// The lock screen's face cascade: a cheap `faceauth probe` on a cadence, and
// a full face scan only for a face that is near enough to judge, likely the
// owner's and turned to the screen. The daemon sends its cadence table with every probe reply
// (the [unlock] section of its config); these are the shipped values, used
// until the first reply arrives and whenever a reply has no table.
function defaultCadence() {
  return { "ac": 2.0, "performance": 3.0, "balanced": 5.0, "power-saver": 8.0 }
}

// No entry probes more often than once a second: the probe drives the IR
// camera and its illuminator, and a daemon that answers at once would spin.
var MIN_CADENCE_SECONDS = 1.0

// The probe's Timer counts milliseconds in an int. A longer entry would wrap
// round to a zero or negative interval, so it is unusable.
var MAX_CADENCE_SECONDS = 2147483

// VALUE as a number, or NaN when it is neither a number nor text: JSON can
// hold an object Number() throws on ({"toString": 1}).
function numberFrom(value) {
  return typeof value === "number" || typeof value === "string" ? Number(value) : NaN
}

// The table from a reply, each entry a positive number of seconds; a missing
// or unusable entry takes the shipped value. Null when the reply has none.
function cadenceFrom(value) {
  if (!value || typeof value !== "object" || Array.isArray(value)) return null
  var shipped = defaultCadence()
  var table = {}
  for (var key in shipped) {
    var seconds = numberFrom(value[key])
    table[key] = seconds > 0 && seconds <= MAX_CADENCE_SECONDS ? Math.max(seconds, MIN_CADENCE_SECONDS) : shipped[key]
  }
  return table
}

// Seconds between probes: `ac` on mains, whatever the profile; on battery the
// active power profile's entry, and `balanced` for an unknown or empty one.
function cadenceSeconds(table, onBattery, profile) {
  var cadence = table || defaultCadence()
  if (!onBattery) return cadence.ac
  if (profile === "performance" || profile === "balanced" || profile === "power-saver") return cadence[profile]
  return cadence.balanced
}

// One probe reply. A reply that does not parse, or an error, is no face. An
// older daemon without `scannable`, `likely` or `attentive` answers as
// before: each reads as true while missing, and anything but true reads as
// false once present.
function parseProbe(text) {
  var info
  try {
    info = JSON.parse(String(text || ""))
  } catch (e) {
    info = null
  }
  if (!info || typeof info !== "object" || Array.isArray(info)) {
    return { face: false, scannable: false, likely: false, attentive: false, facePx: 0, cadence: null }
  }
  return {
    face: info.face === true,
    scannable: !("scannable" in info) || info.scannable === true,
    likely: !("likely" in info) || info.likely === true,
    attentive: !("attentive" in info) || info.attentive === true,
    facePx: numberFrom(info.face_px) || 0,
    cadence: cadenceFrom(info.cadence)
  }
}

// What the lock does with a reply: "scan" runs the full face scan, waking a
// dark panel for it. Every other answer does nothing and waits for the next
// probe: "no-face", "not-scannable" (too far to judge), "not-likely" or
// "not-attentive" (turned away: the owner working at another screen reads as
// likely, and a full scan of that pose misses).
// The answer to `faceauth key-lane`: true or false from the daemon's
// well-formed key_lane reply; "down" when the CLI found no daemon at all
// (its socket missing, or nothing listening on it); and null for anything
// else (no reply, a busy or failing daemon, garbage), which changes
// nothing: once offered, the lane stays for the whole lock, and only the
// daemon's own "not available" or "down" takes it away.
function parseKeyLane(text) {
  var info
  try {
    info = JSON.parse(String(text || ""))
  } catch (e) {
    return null
  }
  if (!info || typeof info !== "object" || Array.isArray(info)) return null
  if (info.result === "not_running") return "down"
  if (info.result !== "key_lane" || typeof info.available !== "boolean") return null
  return info.available
}

function probeAction(reply) {
  if (!reply || !reply.face) return "no-face"
  if (!reply.scannable) return "not-scannable"
  if (!reply.likely) return "not-likely"
  if (!reply.attentive) return "not-attentive"
  return "scan"
}

if (typeof module !== "undefined") {
  module.exports = {
    defaultCadence: defaultCadence,
    cadenceFrom: cadenceFrom,
    cadenceSeconds: cadenceSeconds,
    parseProbe: parseProbe,
    parseKeyLane: parseKeyLane,
    probeAction: probeAction
  }
}
