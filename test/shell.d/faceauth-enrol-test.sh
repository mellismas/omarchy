#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# The enrollment walk-through window draws a dot from the daemon's pose
# stream and never asks for, receives or shows a camera image. Its only
# way back to the daemon is continue, redo and cancel.

run_node_test <<'JS'
const fs = require('fs')
const qml = fs.readFileSync(path.join(root, 'shell/plugins/faceauth-enrol/Enrol.qml'), 'utf8')
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'shell/plugins/faceauth-enrol/manifest.json'), 'utf8'))

assertEqual(manifest.id, 'omarchy.faceauth.enrol', 'the plugin id is what the daemon summons')
assert(manifest.kinds.indexOf('service') !== -1 && manifest.entryPoints.service === 'Enrol.qml', 'it is an authentication service with Enrol.qml as its entry point')

assert(/enrol_watch: true/.test(qml), 'the window watches the stream over its own socket connection')
assert(/path: "\/run\/faceauth\/sock"/.test(qml), 'the socket is the daemon\'s')
// No image of any kind: the window draws a dot and a ring from the pose
// stream, and nothing is ever asked of the daemon but that stream.
const code = qml.replace(/\/\/.*$/gm, '')
assert(!/Image \{|source:|jpeg|png|ppm|base64|enrol_frame/i.test(code), 'no camera image is drawn or requested')

const commands = [...qml.matchAll(/command\s*[=:]\s*\[\s*"([^"]*)"/g)].map(m => m[1])
assert(commands.length === 1 && commands[0] === '/usr/bin/faceauth', 'the only process spawned is /usr/bin/faceauth', String(commands))
assert(/"enrol-control", word/.test(qml), 'the buttons send enrol-control words')
for (const w of ['continue', 'redo', 'cancel']) assert(new RegExp('root\\.control\\("' + w + '"\\)').test(qml), 'the window can send ' + w)

assert(/dotUx: Number\(t\.dot_x/.test(qml) && /targetUx: Number\(t\.target_x/.test(qml), 'the dot and the target come from the daemon in ring units; the window does no mapping of its own')
assert(/readonly property real dotX: root\.dotUx \* root\.ringRadius/.test(qml), 'the dot is drawn at the daemon\'s position')
assert(/ctx\.setLineDash/.test(qml), 'the target is a dashed circle')
assert(/width: root\.ringRadius \* 0\.70/.test(qml), 'the target circle is drawn at the daemon\'s acceptance radius')
assert(/readonly property real dotRadius: [\s\S]*root\.size/.test(qml), 'the dot\'s size follows the distance')
assert(/^FaceAuthOverlay \{\n  id: root$/m.test(qml), 'the window is a FaceAuthOverlay, which picks the camera\'s screen')
assert(/screen: root\.cameraScreen/.test(qml), 'the window is drawn on the camera\'s screen')
assert(/WlrLayershell\.namespace: "omarchy-faceauth-enrol"/.test(qml), 'the layer has its own namespace for a layer rule')

// The rounds: the reading texts are placed around the screen, one at a
// time as the daemon says, and the card shows the round and its clock.
assert(/root\.round === "read" && !root\.countdown && root\.readSlot === index/.test(qml), 'the reading text shows one slot at a time, as the daemon streams it')
const enShell = JSON.parse(fs.readFileSync(path.join(root, 'default/i18n/en/shell.json'), 'utf8'))
const namesRound = (key) => new RegExp('I18n\\.t\\("' + key.replace(/\./g, '\\.') + '"\\)\\.arg\\(Commons\\.I18n\\.formatNumber\\(root\\.roundNo\\)\\)\\.arg\\(Commons\\.I18n\\.formatNumber\\(root\\.roundOf\\)\\)').test(qml)
  && /^Round %1 of %2:/.test(enShell[key])
assert(namesRound('faceEnroll.roundStarting') && namesRound('faceEnroll.roundRecording'), 'the card names the round')
assert(/visible: root\.step === "welcome" \|\| root\.step === "bridge"/.test(qml), 'Continue also starts the rounds from the bridge')

// The window never outlives the session: a done or failed tick closes it
// after its message, and the daemon closing the stream (a session that
// ended without a tick, a daemon that went away) closes it too.
assert(/if \(tick\.step === "done" \|\| tick\.step === "failed"\) doneTimer\.restart\(\)/.test(qml), 'a done or failed tick closes the window')
assert(/onTriggered: root\.close\(\)/.test(qml), 'the timer closes it')
assert(/else if \(root\.streamed\) \{[\s\S]*?if \(!doneTimer\.running\) root\.close\(\)/.test(qml), 'the stream closing closes the window unless a final tick already started the timer')
assert(/root\.streamed = false\n\s*watch\.connected = false\n\s*watch\.connected = true/.test(qml), 'reopening resets the stream flag before the socket is re-armed')

// Regression (round 15, 15-SN-1): a payload that is JSON but not an object
// opens the walk-through as an empty one does, and a stream line that is
// JSON null is passed by, as one that is not JSON is.
const openBody = (qml.match(/\n  function open\(payloadJson\) \{([\s\S]*?)\n  \}/) || [])[1]
const lineBody = (qml.match(/onRead: line => \{([\s\S]*?)\n      \}/) || [])[1]
assert(openBody && lineBody, 'the window has open() and reads the stream line by line')
const timer = { restart() {}, stop() {} }
const opened = (payload) => {
  const root = { session: 1 }
  new Function('root', 'payloadJson', 'Quickshell', 'Commons', 'doneTimer', 'connectTimer', 'watch', openBody)(
    root, payload, { env: () => 'someone' }, { I18n: { t: (key) => key } }, timer, timer, {})
  return JSON.stringify(root)
}
for (const odd of ['null', 'false', '0', '""', '[]', '7', 'not json']) {
  let got = ''
  try { got = opened(odd) } catch (e) { got = String(e) }
  assert(got === opened('{}'), 'the payload ' + odd + ' opens the window as an empty one does', got)
}
const readLine = (root, line) => new Function('root', 'line', 'doneTimer', lineBody)(root, line, timer)
for (const odd of ['null', 'not json']) {
  const root = { step: 'path' }
  let threw = null
  try { readLine(root, odd) } catch (e) { threw = String(e) }
  assert(threw === null && JSON.stringify(root) === '{"step":"path"}', 'the stream line ' + odd + ' changes nothing', JSON.stringify({ threw, root }))
}
const read = {}
readLine(read, '{"step":"hold","taken":2}')
assert(read.step === 'hold' && read.taken === 2, 'and a tick still moves the window')

// Regression (round 16, 15-SN-1 and 16-SN-2): a payload with a field that
// will not convert is refused before the session moves on, and a stream line
// that is not an object, or has such a field, is passed by whole.
const stuck = { toString: 1 }
for (const odd of [{ user: stuck }, { start: stuck }, { user: 'second', start: stuck }]) {
  const root = { session: 4, user: 'someone', step: 'hold', message: 'as it was', opened: true, streamed: true }
  const watch = { connected: true }
  const was = JSON.stringify([root, watch])
  let threw = false
  try {
    new Function('root', 'payloadJson', 'Quickshell', 'Commons', 'doneTimer', 'connectTimer', 'watch', openBody)(
      root, JSON.stringify(odd), { env: () => 'someone' }, { I18n: { t: (key) => key } }, timer, timer, watch)
  } catch (e) { threw = true }
  assert(threw && JSON.stringify([root, watch]) === was, 'the payload ' + JSON.stringify(odd) + ' is refused and leaves the session as it is', JSON.stringify({ threw, root, watch }))
}
const oddLines = ['true', '7', '"text"', '[]', '[{"step":"path"}]', JSON.stringify({ result: 'failed', message: stuck }), JSON.stringify({ result: stuck })]
for (const field of ['step', 'zone', 'size', 'distance', 'dot_x', 'dot_y', 'target_x', 'target_y', 'taken', 'wanted', 'message', 'round', 'round_no', 'round_of', 'seconds_left', 'read_slot'])
  oddLines.push(JSON.stringify({ step: 'done', zone: 'left', [field]: stuck }))
for (const odd of oddLines) {
  const root = { step: 'path', message: 'as it was' }
  let threw = null
  try { readLine(root, odd) } catch (e) { threw = String(e) }
  assert(threw === null && JSON.stringify(root) === '{"step":"path","message":"as it was"}', 'the stream line ' + odd + ' changes nothing', JSON.stringify({ threw, root }))
}
const whole = {}
readLine(whole, JSON.stringify({
  step: 'round', zone: 'left', face: true, size: 0.2, distance: 'near', dot_x: 0.1, dot_y: 0.2, target_x: 0.3, target_y: 0.4,
  on_target: true, taken: 1, wanted: 2, message: 'm', round: 'read', round_no: 3, round_of: 5, seconds_left: 6, countdown: true, read_slot: 0,
}))
assertEqual(JSON.stringify(whole), JSON.stringify({
  step: 'round', zone: 'left', face: true, size: 0.2, distance: 'near', dotUx: 0.1, dotUy: 0.2, targetUx: 0.3, targetUy: 0.4,
  onTarget: true, taken: 1, wanted: 2, message: 'm', round: 'read', roundNo: 3, roundOf: 5, secondsLeft: 6, countdown: true, readSlot: 0,
}), 'every field of a tick reaches the window')
const ended = { step: 'path' }
readLine(ended, '{"result":"busy"}')
assertEqual(JSON.stringify(ended), '{"step":"path","message":"busy"}', 'a result line changes the message alone')
JS

# Regression (round 8, K-5 and 8-X-17), run offscreen on Enrol.qml's own
# logic (faceauth-enrol/make-fixture.py), against a scratch socket and a
# scratch CLI, never the daemon's. A daemon that summoned the window and
# went away before the stream came up leaves nothing to close it, so the
# window closes itself when the connection fails, and Cancel and Escape
# close it when the stream is not up or the cancel fails. A cancel the
# daemon takes still leaves the closing to the daemon, a done tick still
# closes it after its message, and the daemon closing the stream still
# closes it; a done tick's timer never closes the next enrollment.
if ! command -v quickshell >/dev/null 2>&1; then
  skip "quickshell not installed; skipping the enrollment window's lifecycle"
  exit 0
fi
enrol_tmp=$(mktemp -d)
enrol_pid=""
enrol_cleanup() {
  [[ -n $enrol_pid ]] && kill "$enrol_pid" 2>/dev/null && wait "$enrol_pid" 2>/dev/null
  rm -rf "$enrol_tmp"
  return 0
}
trap enrol_cleanup EXIT
mkdir -p "$enrol_tmp/home" "$enrol_tmp/rt"
chmod 700 "$enrol_tmp/rt"
enrol_cli="$enrol_tmp/faceauth"
# The scratch CLI takes a cancel for "accepts", refuses one for "refuses",
# and for "slow" refuses it only after 1.2 seconds, long enough for the
# window to be hidden and opened again while it runs (round 10, 8-X-17).
printf '#!/bin/bash\nprintf "%%s\\n" "$*" >>"%s/cli.log"\n[[ " $* " == *" --user slow "* ]] && { sleep 1.2; exit 1; }\n[[ " $* " == *" --user accepts "* ]]\n' "$enrol_tmp" >"$enrol_cli"
chmod +x "$enrol_cli"
for mode in nodaemon daemon; do
  cfg="$enrol_tmp/$mode"
  mkdir -p "$cfg"
  rm -f "$enrol_tmp/sock"
  python3 "$SHELL_TEST_DIR/faceauth-enrol/make-fixture.py" "$ROOT/shell/plugins/faceauth-enrol/Enrol.qml" \
    "$cfg/shell.qml" "$enrol_tmp/sock" "$enrol_cli" "$mode" "$SHELL_TEST_DIR/faceauth-enrol/scenario.qml.in" ||
    fail "the enrollment fixture builds from Enrol.qml ($mode)"
  log="$enrol_tmp/$mode.log"
  env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE -u QT_QPA_PLATFORMTHEME \
    HOME="$enrol_tmp/home" XDG_RUNTIME_DIR="$enrol_tmp/rt" XDG_CONFIG_HOME="$enrol_tmp/home/.config" \
    XDG_CACHE_HOME="$enrol_tmp/home/.cache" XDG_STATE_HOME="$enrol_tmp/home/.local/state" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$enrol_tmp/no-bus" QT_QPA_PLATFORM=offscreen \
    quickshell -p "$cfg" --no-color >"$log" 2>&1 &
  enrol_pid=$!
  for _ in $(seq 1 450); do
    grep -q 'ENROLTEST DONE' "$log" && break
    kill -0 "$enrol_pid" 2>/dev/null || break
    sleep 0.1
  done
  kill "$enrol_pid" 2>/dev/null || true
  wait "$enrol_pid" 2>/dev/null || true
  enrol_pid=""
  results=$(grep -o 'ENROLTEST .*' "$log" || true)
  printf '%s\n' "$results" | sed "s/^/# $mode: /"
  grep -q 'ENROLTEST DONE' <<<"$results" && ! grep -q 'ENROLTEST FAIL' <<<"$results" ||
    fail "the enrollment window closes when the daemon is not there, and keeps the daemon's own closing otherwise ($mode)" "$(sed -n '1,80p' "$log")"
done
# Round 16 (15-SN-1): a cancel waiting behind a running word still goes when
# a malformed payload comes in between.
grep -A1 -x 'enrol-control continue --user slow' "$enrol_tmp/cli.log" | tail -n 1 | grep -qx 'enrol-control cancel --user slow' ||
  fail "a cancel waiting to go still goes after a malformed payload" "$(cat "$enrol_tmp/cli.log")"
pass "a cancel waiting to go still goes after a malformed payload"
# Round 10 (8-X-17): the new session's cancel waited for the old one's to
# exit, then went; the old session's cancel went first.
grep -A1 -x 'enrol-control cancel --user slow' "$enrol_tmp/cli.log" | tail -n 1 | grep -qx 'enrol-control cancel --user accepts' ||
  fail "a cancel for the new session waits for the old session's cancel to exit, then goes" "$(cat "$enrol_tmp/cli.log")"
pass "a cancel for the new session waits for the old session's cancel to exit, then goes"
pass "the enrollment window closes itself when the daemon's stream never comes up or a cancel fails, and an old done tick never closes the next one"
