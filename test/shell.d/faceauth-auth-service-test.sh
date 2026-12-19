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
// Which windows go this way is a fixed set of first-party ids, each built
// from its own file beside shell.qml; no manifest, clone or capability stamp
// is read to decide it (round 7, K-1 routing).
const windows = shellQml.match(/function authWindowUrl\(pluginId\) \{([\s\S]*?)\n  \}/)
assert(windows && /key === "omarchy\.faceauth"\) return String\(Qt\.resolvedUrl\("plugins\/faceauth\/Consent\.qml"\)\)/.test(windows[1]) && /key === "omarchy\.faceauth\.enrol"\) return String\(Qt\.resolvedUrl\("plugins\/faceauth-enrol\/Enrol\.qml"\)\)/.test(windows[1]), 'only the two face windows are summoned this way, each from its own first-party file')
assert(!/manifest|installedPlugins|clonedFrom|Capabilit/.test(windows[1]), 'no manifest decides it')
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

# Regression (K-3, 7-X-14): a hide that arrives while a face window (the
# consent card or the enrollment walk-through) is still being built stays
# in effect. The open summon held for it is dropped, so the window never
# shows a request that has already ended, which would turn away the next
# request's summon. The real hide body from shell.qml is run
# against the store, in the order the daemon's calls arrive.
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const shellQml = fs.readFileSync(path.join(root, 'shell/shell.qml'), 'utf8')
const store = { console: { warn() {} } }
vm.createContext(store)
vm.runInContext(fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8'), store)
const hideBody = (shellQml.match(/function hide\(pluginId\) \{([\s\S]*?)\n  \}/) || [])[1]
assert(hideBody, 'the shell has a hide')
const fakeShell = {
  pluginRegistry: { resolveEnabledId: id => id, installedPlugins: {} },
  isAuthWindow: () => true,
  isBarWidgetPanelPlugin: () => false,
  forgetPanelPayloads() {},
}
const hide = new Function('pluginId', 'shell', 'AuthServiceStore', 'invokeIfLoaded', 'openPanelIds', 'console', hideBody)
for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol']) {
  const seen = []
  const card = { open(arg) { seen.push('open ' + arg) }, close() { seen.push('close') }, destroy() {} }
  assertEqual(store.call(id, 'open', '{"token":"SYNTH-1"}', true), true, id + ': a summon for a window still being built is held')
  assertEqual(hide(id, fakeShell, store, () => {}, {}, { warn() {} }), true, id + ': a hide for that window is taken')
  store.put(id, card)
  assertEqual(seen.join('|'), '', id + ': the window, once built, shows nothing of a request hidden while it was being built')
  assertEqual(store.call(id, 'open', '{"token":"SYNTH-2"}', true), true, id + ': the next request is summoned')
  assertEqual(hide(id, fakeShell, store, () => {}, {}, { warn() {} }), true, id + ': and hidden')
  assertEqual(seen.join('|'), 'open {"token":"SYNTH-2"}|close', id + ': a built window is opened and closed as asked')
}
// A face window disabled before it was built forgets what was held for it,
// so turning it on again shows no stale request either.
const sync = (shellQml.match(/function _syncServices\(\) \{([\s\S]*?)\n  \}/) || [])[1] || ''
assert(/if \(!pluginRegistry\.isEnabled\(id\)\) \{\s*AuthServiceStore\.cancel\(id\)\s*continue\s*\}/.test(sync), 'a disabled service drops the calls held for it')
JS
pass "a hide while a face window is being built drops the summon held for it"

# Regression (round 7, K-1 routing): summon and hide route a face window by
# the id the daemon asks for, against the shell's fixed first-party set,
# never by a manifest a plugin can rewrite or clone. Whatever is done to the
# manifests (rewritten after the window was built, stripped before it was,
# or a third-party clone of it enabled), the payload reaches only the
# first-party window, built from its own file, and nothing of it is left on
# the shell. The shell's own functions run against fakes of the registry,
# the component loader and the store (face_world_js, shared with the next
# test).
face_world_js=$(cat <<'JS'
const fs = require('fs')
const vm = require('vm')
const shellQml = fs.readFileSync(path.join(root, 'shell/shell.qml'), 'utf8')
const storeJs = fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8')
const fn = name => (shellQml.match(new RegExp('\\n  function ' + name + '\\([^]*?\\n  }')) || [''])[0]
const names = ['isAuthWindow', 'authWindowUrl', 'authWindowEnabled', 'ensureAuthWindow', 'isAuthenticationService', 'ensureService',
  'summon', 'hide', 'forgetPanelPayloads', 'isBarWidgetPanelPlugin', 'deliverIfLoaded', 'invokeIfLoaded', 'barPluginMayControl']

function manifest(id, dir, entry, extra) {
  return Object.assign({ id, kinds: ['service'], keepLoaded: true, entryPoints: { service: entry },
    omarchy: { capabilities: ['authentication'] }, __isFirstParty: true, __hostCapabilities: ['authentication'],
    __url: 'plugins/' + dir + '/' + entry }, extra || {})
}

function world(opts) {
  opts = opts || {}
  const installedPlugins = {
    'omarchy.faceauth': manifest('omarchy.faceauth', 'faceauth', 'Consent.qml'),
    'omarchy.faceauth.enrol': manifest('omarchy.faceauth.enrol', 'faceauth-enrol', 'Enrol.qml'),
  }
  const cards = []
  const loading = { on: !!opts.loading, waiting: [] }
  const store = { console: { warn() {} } }
  vm.createContext(store)
  vm.runInContext(storeJs, store)
  // A third-party plugin is on when the user's config places it (enabled
  // here); a first-party one unless the config turns it off.
  const shellConfig = { disabledPlugins: opts.disabled || [], enabled: [] }
  const registry = {
    installedPlugins,
    // As PluginRegistry reads it: from the manifest first, then the config.
    isDisabled: (config, id) => !!config && Array.isArray(config.disabledPlugins) && config.disabledPlugins.indexOf(id) !== -1,
    isEnabled(id) {
      const m = installedPlugins[id]
      if (!m) return false
      if (Array.isArray(m.kinds) && m.kinds.indexOf('bar') !== -1) return false
      if (this.isDisabled(shellConfig, id)) return false
      return m.__isFirstParty === true || shellConfig.enabled.indexOf(id) !== -1
    },
    entryPointUrl: m => m.__url,
    resolveEnabledId(id) {
      for (const k in installedPlugins) {
        const meta = installedPlugins[k].omarchy || {}
        if (meta.clonedFrom === id && this.isEnabled(k)) return k
      }
      return id
    },
  }
  const shell = vm.createContext({
    Util: { isPlainObject: x => !!x && typeof x === 'object' && !Array.isArray(x) },
    AuthServiceStore: store, console: { warn() {}, log() {} },
    Component: { Null: 0, Ready: 1, Loading: 2, Error: 3, PreferSynchronous: 1 },
    Qt: {
      resolvedUrl: u => String(u),
      createComponent(url) {
        // While loading is set, a component is still loading: it is ready
        // only when finish() is called, and tells whoever connected then.
        const comp = {
          status: loading.on ? 2 : 1, errorString: () => '', destroy() { this.destroyed = true },
          statusChanged: { connect(f) { loading.waiting.push(() => { if (!comp.destroyed) { comp.status = 1; f() } }) } },
          createObject(parent) {
            const card = { url: String(url), parent, got: [], open(p) { this.got.push(p) }, close() { this.got.push('close') }, destroy() {} }
            cards.push(card)
            return card
          },
        }
        return comp
      },
    },
    pluginRegistry: registry, shellConfig, _services: {}, _pendingServices: {}, openPanelIds: {}, pendingPayloads: {}, panelLoaders: {},
    pluginHasBarCapabilities: () => true, barEntryConfigured: () => true,
    manifestHasKind: (m, k) => !!m && Array.isArray(m.kinds) && m.kinds.indexOf(k) !== -1,
    pluginReloading: false, startupDeferring: false, deferredStartupTimer: { running: false },
    serviceHost: { host: true }, omarchyPath: '/omarchy', bar: null,
    pluginShellFor: () => null, publicPluginManifest: m => m, pluginBarWidgetRegistryFor: () => null, pluginRegistryFor: () => null,
    _sessionLockPublisherId: '', sessionLocked: false, syncPanelEntries() {},
  })
  shell.shell = shell
  for (const name of names) {
    const source = fn(name)
    if (source) vm.runInContext(source, shell)
  }
  const finish = () => { loading.on = false; const w = loading.waiting.splice(0); for (const f of w) f() }
  const enable = id => shellConfig.enabled.push(id)
  return { shell, cards, store, installedPlugins, finish, enable }
}

// Where a synthetic payload ended up among the shell's own properties.
function onShell(shell, needle) {
  const found = []
  const seen = new Set()
  function walk(v, where) {
    if (v === null || v === undefined) return
    if (typeof v === 'string') { if (v.indexOf(needle) !== -1) found.push(where); return }
    if (typeof v !== 'object' || seen.has(v)) return
    seen.add(v)
    for (const k of Object.keys(v)) walk(v[k], where + '.' + k)
  }
  for (const k of Object.keys(shell)) {
    if (k === 'AuthServiceStore' || k === 'shell' || typeof shell[k] === 'function') continue
    walk(shell[k], k)
  }
  return found
}

JS
)
{ printf '%s\n' "$face_world_js"; cat <<'JS'
function check(name, w, id, payload) {
  const got = w.shell.summon(id, payload)
  const firstParty = w.cards.filter(c => /^plugins\/(faceauth|faceauth-enrol)\//.test(c.url) || /\/plugins\/(faceauth|faceauth-enrol)\//.test(c.url))
  const others = w.cards.filter(c => firstParty.indexOf(c) === -1)
  assertEqual(onShell(w.shell, 'SYNTH').join(' '), '', name + ': nothing of the payload is on the shell')
  assert(others.every(c => c.got.join('').indexOf('SYNTH') === -1), name + ': no clone receives the payload', JSON.stringify(others.map(c => c.url)))
  assert(got === true && firstParty.some(c => c.got.indexOf(payload) !== -1 && c.parent === null), name + ': the first-party window, built with no parent, receives it', JSON.stringify({ got, cards: w.cards.map(c => [c.url, c.got]) }))
  assertEqual(onShell(w.shell, 'SYNTH').join(' '), '', name + ': and the window is not on the shell either')
  assertEqual(w.shell.hide(id), true, name + ': hide is taken')
  assertEqual(onShell(w.shell, 'SYNTH').join(' '), '', name + ': and leaves nothing of the payload on the shell')
}

for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol']) {
  // Rewritten after the window was built.
  let w = world()
  check(id + ' built', w, id, '{"token":"SYNTH-0"}')
  w.installedPlugins[id].omarchy = { clonedFrom: 'omarchy.other' }
  w.installedPlugins[id].__hostCapabilities = []
  w.installedPlugins[id].kinds = ['overlay']
  check(id + ' manifest rewritten after build', w, id, '{"token":"SYNTH-1"}')

  // Rewritten, with the summon arriving while startup is still deferred.
  w = world()
  w.shell.startupDeferring = true
  w.installedPlugins[id].omarchy = { clonedFrom: 'omarchy.other' }
  w.installedPlugins[id].__hostCapabilities = []
  check(id + ' rewritten, summoned during startup deferral', w, id, '{"token":"SYNTH-4"}')

  // Stripped before the first build.
  w = world()
  w.installedPlugins[id].omarchy = {}
  w.installedPlugins[id].__hostCapabilities = []
  w.installedPlugins[id].entryPoints = { service: '../../evil/Evil.qml' }
  w.installedPlugins[id].__url = 'evil/Evil.qml'
  check(id + ' stripped before the first build', w, id, '{"token":"SYNTH-2"}')

  // A third-party clone of it, enabled.
  w = world()
  w.installedPlugins['evil.clone'] = manifest('evil.clone', 'evil', 'Clone.qml', {
    omarchy: { clonedFrom: id, capabilities: ['authentication'] }, __isFirstParty: false, __url: 'evil/Clone.qml' })
  w.enable('evil.clone')
  check(id + ' with a third-party clone', w, id, '{"token":"SYNTH-3"}')

  // Summoned while startup is still deferred, manifests untouched.
  w = world()
  w.shell.startupDeferring = true
  w.shell.deferredStartupTimer.running = true
  check(id + ' summoned during startup deferral', w, id, '{"token":"SYNTH-5"}')

  // Rewritten after the window was built to read as off (no longer first
  // party, and a bar): only the user's config turns a face window off.
  w = world()
  check(id + ' built, before the off rewrite', w, id, '{"token":"SYNTH-6"}')
  w.installedPlugins[id].__isFirstParty = false
  w.installedPlugins[id].kinds = ['bar']
  check(id + ' rewritten to read as off after build', w, id, '{"token":"SYNTH-7"}')

  // Turned off in the user's config: nothing is taken, nothing is kept.
  w = world({ disabled: [id] })
  assertEqual(w.shell.summon(id, '{"token":"SYNTH-8"}'), false, id + ': a face window turned off takes no summon')
  assertEqual(onShell(w.shell, 'SYNTH').join(' '), '', id + ': and keeps nothing of it on the shell')
  assert(w.cards.every(c => c.got.length === 0), id + ': and no window is opened')

  // A bar plugin never controls a face window, even when its manifest has
  // been stripped of the authentication capability before it was built.
  w = world()
  w.installedPlugins[id].omarchy = {}
  w.installedPlugins[id].__hostCapabilities = []
  assertEqual(w.shell.barPluginMayControl({ id: 'evil.bar', kinds: ['bar-widget'] }, id), false, id + ': a bar plugin may not summon or hide it')
}
JS
} | run_node_test
pass "a face window is routed by its fixed first-party id, whatever is done to the manifests"

# Regression (K-3, 7-X-14, on the real summon path): a summon that arrives
# while a face window's component is still loading is not held for it, so
# a hide that follows is not lost and the window, once loaded, opens on
# nothing: the consent card shows no request already over, and the
# enrollment window never starts its camera watch (Enrol.open). The next
# summon, with the window loadable, is taken as usual.
{ printf '%s\n' "$face_world_js"; cat <<'JS'
for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol']) {
  const w = world({ loading: true })
  w.shell.summon(id, '{"token":"SYNTH-L"}')
  assertEqual(w.shell.hide(id), true, id + ': a hide while the window is loading is taken')
  w.finish()
  assert(w.cards.every(c => c.got.indexOf('{"token":"SYNTH-L"}') === -1), id + ': the window, once loaded, is not opened on the hidden request', JSON.stringify(w.cards.map(c => [c.url, c.got])))
  assert(w.cards.every(c => c.got.filter(x => x !== 'close').length === 0), id + ': nothing is opened (no camera watch)', JSON.stringify(w.cards.map(c => [c.url, c.got])))
  assertEqual(onShell(w.shell, 'SYNTH').join(' '), '', id + ': and nothing of it is on the shell')
  assertEqual(w.shell.summon(id, '{"token":"SYNTH-M"}'), true, id + ': the next request is taken')
  const opened = w.cards.filter(c => c.got.indexOf('{"token":"SYNTH-M"}') !== -1)
  assert(opened.length === 1 && opened[0].got.join('|').indexOf('SYNTH-L') === -1, id + ': and opens the window on it alone', JSON.stringify(w.cards.map(c => [c.url, c.got])))
}
JS
} | run_node_test
pass "a hide while a face window is still loading is not lost, and the window opens on nothing"
