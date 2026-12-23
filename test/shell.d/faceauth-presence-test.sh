#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# The walk-away lock mode widget holds no state of its own: it reads the
# mode from the daemon through faceauth, switches it the same way, spawns
# nothing else, and stays hidden unless the daemon says the watch is on.

run_node_test <<'JS'
const fs = require('fs')
const qml = fs.readFileSync(path.join(root, 'shell/plugins/faceauth-presence/BarWidget.qml'), 'utf8')
const manifest = JSON.parse(fs.readFileSync(path.join(root, 'shell/plugins/faceauth-presence/manifest.json'), 'utf8'))
const layout = JSON.parse(fs.readFileSync(path.join(root, 'config/omarchy/shell.json'), 'utf8'))

assertEqual(manifest.id, 'omarchy.faceauth.presence', 'the plugin id is the widget id')
assert(manifest.kinds.indexOf('bar-widget') !== -1 && manifest.entryPoints.barWidget === 'BarWidget.qml', 'it is a bar widget with BarWidget.qml as its entry point')
assert(!JSON.stringify(layout).includes('omarchy.faceauth.presence'), 'the default layout does not carry it: setup puts it on the bar, removal takes it off')

const commands = [...qml.matchAll(/command\s*=\s*\["([^"]*)"/g)].map(m => m[1])
assert(commands.length === 3 && commands.every(c => c === '/usr/bin/faceauth'), 'the only process spawned is /usr/bin/faceauth', String(commands))
assert(/\["\/usr\/bin\/faceauth", "presence", "mode"\]/.test(qml), 'the mode is read with faceauth presence mode')
assert(/\["\/usr\/bin\/faceauth", "presence", "mode", root\.secure \? "default" : "secure"\]/.test(qml), 'a click switches to the other mode and nothing else')
assert(/visible: watching/.test(qml), 'the widget is hidden unless the daemon says the watch is on')
assert(/root\.watching = p\.watching === true/.test(qml), 'watching is read from the daemon\'s answer')
assert(/root\.mode = p\.mode === "secure" \? "secure" : "default"/.test(qml), 'any mode but secure reads as default')
const onExit = qml.match(/onExited: function\(exitCode\) \{([\s\S]*?)\n    \}/)
assert(onExit && /if \(wasSwitch\) root\.refresh\(\)\s*else root\.watching = false/.test(onExit[1]), 'a refused switch reads the state afresh; only a failed read hides the widget')
assert(!/pkexec|floating-terminal|"sudo"/.test(qml), 'no privilege and no terminal are involved')

// The bar sets itself on a widget after making it and clears it before
// tearing it down, so every binding that reads the bar holds with no bar.
const barReads = qml.split('\n').map(l => l.match(/^\s*[\w.]+:\s*(.*(?:\broot\.|(?<![\w.]))bar\.\w[\s\S]*)$/)).filter(Boolean).map(m => m[1])
assert(barReads.length > 0, 'the widget takes its colors and font from the bar')
// Under Qt 6.12 a bare Color names QtQuick's own Color type, which has no
// palette, so the fallback must go through Commons.Color, as the bar's own
// widgets do; the bare Color here models QtQuick's and holds nothing.
assert(/^import qs\.Commons as Commons$/m.test(qml), 'the widget imports Commons under its own name for the palette')
for (const expr of barReads) {
  let threw = null
  let value
  try {
    value = new Function('root', 'bar', 'Qt', 'Color', 'Commons', 'Style', 'return (' + expr + ')')({ bar: null }, null, { darker: c => c }, {}, { Color: { foreground: '#ffffff' } }, { font: { family: 'sans' } })
  } catch (e) {
    threw = e.message
  }
  assert(threw === null, 'with no bar, ' + expr + ' still holds', threw)
  assert(value !== undefined, 'with no bar, ' + expr + ' falls back to a real value')
}

// The poll is slow: every one is a daemon connection, and thirty seconds of
// them during a long enrollment once used up the daemon's connection slots.
// The chord's script refreshes the widget over IPC after a switch, so the
// timer only has to catch a daemon restart or a change of enrollment.
const timer = qml.match(/Timer \{([\s\S]*?)\n  \}/)
assert(timer, 'the widget has one poll timer')
const interval = Number((timer[1].match(/interval: (\d+)/) || [])[1])
assert(interval >= 300000, 'the poll runs at most every five minutes', String(interval))
assert(/triggeredOnStart: true/.test(timer[1]), 'the first read is at start, not after the first interval')
assert(/ShellIpc \{\s*target: "omarchy\.faceauth\.presence"[\s\S]*?function refresh\(\): void/.test(qml), 'a refresh can be pushed over IPC between polls')
const ipc = qml.match(/ShellIpc \{([\s\S]*?)\n  \}/)
assert(ipc && /root\.broadcast\("refresh"\)/.test(ipc[1]) && !/root\.refresh\(\)/.test(ipc[1]), 'the IPC refresh is relayed to the widget on every monitor, not only the instance that owns the target')

// A faceauth that cannot start never exits, so busy is also cleared by a
// watchdog armed with every spawn and stopped by the exit.
const watchdog = qml.match(/Timer \{\s*id: watchdog([\s\S]*?)\n  \}/)
assert(watchdog, 'a watchdog timer guards the busy flag')
assert(/root\.busy = false/.test(watchdog[1]) && /root\.watching = false/.test(watchdog[1]), 'the watchdog clears busy and hides the widget until a refresh answers')
const watchdogInterval = Number((watchdog[1].match(/interval: (\d+)/) || [])[1])
assert(watchdogInterval >= 5000 && watchdogInterval <= 30000, 'the watchdog waits longer than the CLI does for the daemon', String(watchdogInterval))
const spawns = qml.split(/root\.busy = true/).length - 1
assert(spawns === 3 && (qml.match(/watchdog\.restart\(\)/g) || []).length === spawns, 'every spawn arms the watchdog', String(spawns))
const exited = qml.match(/onExited: function\(exitCode\) \{([\s\S]*?)\n    \}/)
assert(exited && /watchdog\.stop\(\)/.test(exited[1]) && /root\.busy = false/.test(exited[1]), 'an exit stops the watchdog and clears busy')

// Right click: a menu of the two modes, each set through faceauth like a
// click, and nothing else.
assert(/if \(b === Qt\.RightButton\) root\.menuOpen = !root\.menuOpen/.test(qml), 'right click opens the mode menu')
assert(/PopupCard \{/.test(qml), 'the menu is a popup card anchored to the widget')
const values = [...qml.matchAll(/value: "([a-z]+)"/g)].map(m => m[1])
assertEqual(values.join(' '), 'default secure', 'the menu offers default and secure and nothing else')
const choose = qml.match(/function choose\(next\) \{([\s\S]*?)\n  \}/)
assert(choose, 'the menu rows call choose')
assert(/modeProc\.command = \["\/usr\/bin\/faceauth", "presence", "mode", next\]/.test(choose[1]), 'choosing a mode sets it through faceauth')
assert(/next === root\.mode\) return/.test(choose[1]), 'choosing the current mode changes nothing')
assert(!/bar\.run\(/.test(qml), 'the widget runs nothing through the bar')

// A camera that cannot flash its IR light cannot hold the secure mode's
// promise. The daemon says so, and the widget then offers secure nowhere,
// says why in the tooltip and the menu, and never asks for it (a refusal
// would hide the widget).
assert(/root\.secureAvailable = p\.secure_available !== false/.test(qml), 'whether secure is on offer is read from the daemon, and only an explicit false withdraws it')
assert(/next === "secure" && !root\.secureAvailable\) return/.test(choose[1]), 'the menu never asks for secure where it is not available')
const toggle = qml.match(/function toggle\(\) \{([\s\S]*?)\n  \}/)
assert(toggle && /!root\.secure && !root\.secureAvailable\) return/.test(toggle[1]), 'a click never asks for secure where it is not available')
assert(/IR light/.test(qml) && /secureAvailable \?/.test(qml), 'the tooltip and the menu say why secure is not available')
JS

# Regression (round 7, K-2): a switch the daemon takes changes the mode for
# the widget on every monitor, so the exit relays a refresh to all of them,
# as the IPC refresh does. A plain read never relays (no refresh loop), and
# a refused switch reads afresh on its own screen only, as before.
run_node_test <<'JS'
const fs = require('fs')
const qml = fs.readFileSync(path.join(root, 'shell/plugins/faceauth-presence/BarWidget.qml'), 'utf8')
const exited = qml.match(/onExited: function\(exitCode\) \{([\s\S]*?)\n    \}/)
assert(exited, 'the mode process has an exit handler')
function exit(exitCode, switching) {
  const calls = []
  const widget = {
    busy: true,
    switching: switching,
    watching: true,
    refresh() { calls.push('refresh') },
    broadcast(method) { calls.push('broadcast:' + method) },
  }
  new Function('root', 'watchdog', 'exitCode', exited[1])(widget, { stop() {} }, exitCode)
  return { calls: calls.join(' '), widget: widget }
}
assertEqual(exit(0, true).calls, 'broadcast:refresh', 'a switch the daemon takes relays a refresh to the widget on every monitor')
assertEqual(exit(0, false).calls, '', 'a plain read relays nothing, so a relayed refresh cannot loop')
assertEqual(exit(1, true).calls, 'refresh', 'a refused switch reads afresh on its own screen only')
const failedRead = exit(1, false)
assert(failedRead.calls === '' && failedRead.widget.watching === false, 'a failed read relays nothing and hides the widget')
JS
pass "a switch the daemon takes refreshes the widget on every monitor"

# Regression (round 7, K-2 busy): a refresh that reaches a widget while its
# own read is out is not dropped: it waits, and runs once that read ends,
# so two monitors never stay on different modes after a switch. The click
# and the menu both switch this way.
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const qml = fs.readFileSync(path.join(root, 'shell/plugins/faceauth-presence/BarWidget.qml'), 'utf8')
const base = fs.readFileSync(path.join(root, 'shell/Ui/BarWidget.qml'), 'utf8')
const fn = (source, name) => source.match(new RegExp('  function ' + name + '\\([^]*?\\n  }'))[0]
const exitedBody = qml.match(/onExited: function\(exitCode\) \{([\s\S]*?)\n    \}/)[1]
const widgets = []
const bar = { moduleWidgets: () => widgets }
function make() {
  let runs = 0
  const root = vm.createContext({
    bar, moduleName: 'omarchy.faceauth.presence', mode: 'default', watching: true, secureAvailable: true,
    busy: false, switching: false, menuOpen: false, refreshPending: false,
    watchdog: { restart() {}, stop() {} },
    modeProc: { set running(v) { if (v) runs++ } },
    runs: () => runs,
  })
  root.root = root
  Object.defineProperty(root, 'secure', { get() { return root.mode === 'secure' } })
  for (const name of ['choose', 'refresh', 'applyLine', 'toggle']) vm.runInContext(fn(qml, name), root)
  vm.runInContext(fn(base, 'broadcast'), root)
  vm.runInContext('function exited(exitCode) {' + exitedBody + '\n}', root)
  widgets.push(root)
  return root
}
const line = mode => JSON.stringify({ presence: { watching: true, mode } })
for (const how of ['menu', 'click']) {
  widgets.length = 0
  const a = make(), b = make()
  b.refresh()
  if (how === 'menu') a.choose('secure')
  else a.toggle()
  a.applyLine(line('secure')); a.exited(0)
  a.applyLine(line('secure')); a.exited(0)
  b.applyLine(line('default')); b.exited(0)
  assertEqual(b.runs(), 2, how + ': the peer reads again once its own read ends')
  b.applyLine(line('secure')); b.exited(0)
  assertEqual(a.mode + ' ' + b.mode, 'secure secure', how + ': both monitors end on the mode the daemon holds')
  assertEqual(b.runs() + ' ' + b.busy, '2 false', how + ': and the peer reads no more than that')
}
widgets.length = 0
const idle = make()
idle.refresh(); idle.applyLine(line('default')); idle.exited(0)
assertEqual(idle.runs() + ' ' + idle.busy, '1 false', 'a refresh on an idle widget reads once')
// The watchdog path: a read that never answers is given up on, and a
// refresh that waited for it runs then.
const watchdogBody = qml.match(/id: watchdog[\s\S]*?onTriggered: \{([\s\S]*?)\n    \}/)[1]
widgets.length = 0
const stuck = make()
vm.runInContext('function watchdogFired() {' + watchdogBody + '\n}', stuck)
stuck.refresh()
stuck.refresh()
assertEqual(stuck.runs(), 1, 'a refresh while the read is out does not start another')
stuck.watchdogFired()
assertEqual(stuck.runs() + ' ' + stuck.busy, '2 true', 'the refresh that waited runs once the watchdog gives up on the read')
stuck.applyLine(line('secure')); stuck.exited(0)
assertEqual(stuck.runs() + ' ' + stuck.busy + ' ' + stuck.mode, '2 false secure', 'and reads the mode, no more than once')
JS
pass "a refresh that reaches a busy widget runs once its read ends, so every monitor agrees"
