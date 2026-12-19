#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# Regression (K-1): a bar widget resolves an unqualified `shell` or
# `panelLoaders` to the ShellRoot, so anything the panel loader holds is in
# its reach. The face consent card holds the request's answer token and
# answers the daemon, so it, like every authentication UI, is an
# authentication service: built outside the host's object tree and kept in
# AuthServiceStore, never in panelLoaders, _services or a shell property.
# The daemon still opens and closes it with `shell summon` and `shell hide`,
# which hand the payload straight to the service and return only whether it
# was taken.

run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const shellQml = fs.readFileSync(path.join(root, 'shell/shell.qml'), 'utf8')

// Every plugin in the tree that declares the authentication capability is
// a service and nothing else, so the panel loader never builds one.
function manifests(dir) {
  let out = []
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name)
    if (entry.isDirectory()) out = out.concat(manifests(full))
    else if (entry.name === 'manifest.json') out.push(full)
  }
  return out
}
const authentication = []
for (const file of manifests(path.join(root, 'shell/plugins'))) {
  const m = JSON.parse(fs.readFileSync(file, 'utf8'))
  const capabilities = (m.omarchy && m.omarchy.capabilities) || []
  if (capabilities.indexOf('authentication') === -1) continue
  authentication.push(m.id)
  assertEqual(JSON.stringify(m.kinds), '["service"]', m.id + ' is an authentication service and no panel, overlay or menu')
  assertEqual(JSON.stringify(Object.keys(m.entryPoints || {})), '["service"]', m.id + ' has a service entry point and no other')
  assert(m.keepLoaded === true, m.id + ' stays loaded across plugin reloads')
}
for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol', 'omarchy.polkit', 'omarchy.lock'])
  assert(authentication.indexOf(id) !== -1, id + ' declares the authentication capability')

// The panel loader refuses an authentication plugin whatever kinds a
// manifest declares, so none can reach panelLoaders.
const panelEntries = shellQml.match(/function computePanelEntries\(\) \{([\s\S]*?)\n  \}/)
assert(panelEntries && /if \(shell\.isAuthenticationService\(m, id\)\) continue/.test(panelEntries[1]), 'the panel loader never takes an authentication plugin')

// summon and hide reach the face windows through AuthServiceStore, before
// anything is stored on the shell (openPanelIds, pendingPayloads).
const summon = shellQml.match(/function summon\(pluginId, payloadJson\) \{([\s\S]*?)\n  \}/)
assert(summon, 'the shell has a summon')
const bridge = summon[1].indexOf('AuthServiceStore.call(id, "open"')
assert(bridge !== -1 && bridge < summon[1].indexOf('openPanelIds = next') && bridge < summon[1].indexOf('pendingPayloads = pending'), 'summon hands a face window its payload through AuthServiceStore before anything is stored on the shell')
assert(/return AuthServiceStore\.call\(id, "open", String\(payloadJson \|\| ""\), true\)/.test(summon[1]), 'summon answers only whether the payload was taken')
const hide = shellQml.match(/function hide\(pluginId\) \{([\s\S]*?)\n  \}/)
assert(hide && hide[1].indexOf('AuthServiceStore.call(id, "close"') !== -1 && hide[1].indexOf('AuthServiceStore.call(id, "close"') < hide[1].indexOf('invokeIfLoaded'), 'hide closes a face window through AuthServiceStore')
const windows = shellQml.match(/function isAuthWindow\(pluginId, manifest\) \{([\s\S]*?)\n  \}/)
assert(windows && /sourceId === "omarchy\.faceauth" \|\| sourceId === "omarchy\.faceauth\.enrol"/.test(windows[1]) && /shell\.isAuthenticationService\(manifest, key\)/.test(windows[1]), 'only the two face windows, as trusted authentication services, are summoned this way')
assert(!/omarchy\.(lock|polkit)/.test(windows[1]), 'the lock and the polkit agent are never summoned')

// AuthServiceStore delivers a call to the service, or holds it (a few at
// most) until the service is put, and returns only whether it was taken.
const store = { console: { warn() {} } }
vm.createContext(store)
vm.runInContext(fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8'), store)
const seen = []
const card = { open(arg) { seen.push('open ' + arg) }, close(arg) { seen.push('close') }, destroy() {} }
assertEqual(store.call('omarchy.faceauth', 'close', null, false), false, 'a close for a window not loaded is not held')
assertEqual(store.call('omarchy.faceauth', 'open', '{"token":"a"}', true), true, 'an open for a window not loaded yet is held')
store.put('omarchy.faceauth', card)
assertEqual(seen.join('|'), 'open {"token":"a"}', 'the held open reaches the window once it is put')
assertEqual(store.call('omarchy.faceauth', 'open', '{"token":"b"}', true), true, 'an open for a loaded window is taken')
assertEqual(store.call('omarchy.faceauth', 'close', null, false), true, 'a close for a loaded window is taken')
assertEqual(seen.join('|'), 'open {"token":"a"}|open {"token":"b"}|close', 'calls reach the window in order')
assertEqual(store.call('omarchy.faceauth', 'answer', null, false), false, 'a method the window does not have is not taken')
for (let i = 0; i < 40; i++) store.call('omarchy.faceauth.enrol', 'open', String(i), true)
const enrol = []
store.put('omarchy.faceauth.enrol', { open(arg) { enrol.push(arg) }, destroy() {} })
assertEqual(enrol.length, 16, 'at most sixteen calls are held for a window not loaded yet')
assertEqual(enrol[15], '39', 'the newest held calls are kept')
store.call('omarchy.faceauth.held', 'open', 'x', true)
store.destroy('omarchy.faceauth.held')
const late = []
store.put('omarchy.faceauth.held', { open(arg) { late.push(arg) }, destroy() {} })
assertEqual(late.length, 0, 'a window torn down drops what was held for it')
JS
pass "the face windows are authentication services, kept out of the panel loader and reached only through AuthServiceStore"
