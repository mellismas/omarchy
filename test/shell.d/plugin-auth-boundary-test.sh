#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

shell_qml="$ROOT/shell/shell.qml"
bar_qml="$ROOT/shell/plugins/bar/Bar.qml"
plugin_shell_api="$ROOT/shell/services/PluginShellApi.qml"
idle_service="$ROOT/shell/plugins/services/idle/Service.qml"

# Normalize horizontal and vertical whitespace so the wiring assertions survive
# harmless QML reflow. The runtime fixture below behaviorally covers
# PluginShellApi and AuthServiceStore; these checks remain the guard for their
# integration through shell.qml and Bar.qml, including without a compositor.
qml_matches() {
  local file=$1
  local pattern=$2

  tr '\n\r\t' '   ' < "$file" | grep -Eq "$pattern"
}

qml_matches "$shell_qml" 'comp\.createObject\( *manifest\.__isFirstParty *&& *!authenticationService *\? *serviceHost *: *null *\)' ||
  fail "third-party and authentication services are detached from the host object tree"
qml_matches "$shell_qml" 'AuthServiceStore\.put\( *key, *inst *\)' ||
  fail "authentication services are retained outside the host service map"
qml_matches "$shell_qml" 'AuthServiceStore\.isTrusted\( *key *\)' ||
  fail "live authentication classification survives public manifest mutation"
qml_matches "$shell_qml" 'AuthServiceStore\.updateManifest\( *id, *shell\.publicPluginManifest\( *m *\) *\)' ||
  fail "kept authentication services receive only a public manifest snapshot"
qml_matches "$shell_qml" 'if *\( *!serviceKeepLoaded\( *authenticationId *\) *\) *AuthServiceStore\.destroy\( *authenticationId *\)' ||
  fail "keepLoaded authentication services survive plugin rescans"
pass "third-party and authentication services are detached from the host object tree"

run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const store = {}
vm.createContext(store)
vm.runInContext(
  fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8'),
  store
)
const service = { destroy() {} }
store.put('omarchy.lock', service)
store.destroy('omarchy.lock')
assert(
  !store.has('omarchy.lock') && store.isTrusted('omarchy.lock'),
  'authentication classification survives service teardown'
)
// Regression (round 15, 15-SN-1): a call that threw was not made, so
// whoever asked is not told it was.
store.console = { warn() {} }
store.put('omarchy.faceauth', { open(value) { if (value === 'bad') throw new Error('synthetic') }, destroy() {} })
assert(store.call('omarchy.faceauth', 'open', 'bad', true) === false, 'a call that threw answers false')
assert(store.call('omarchy.faceauth', 'open', 'good', true) === true, 'and one that did not answers true')
JS

qml_matches "$shell_qml" 'inst\.shell *= *shell\.pluginShellFor\( *manifest *\)' ||
  fail "service plugins receive a scoped shell facade"
qml_matches "$shell_qml" 'item\.shell *= *shell\.pluginShellFor\( *panelEntry\.manifest *\)' ||
  fail "panel plugins receive a scoped shell facade"
qml_matches "$shell_qml" 'target\.shell *= *shell\.pluginShellFor\( *manifest *\)' ||
  fail "full-bar plugins receive a scoped shell facade"
pass "third-party entry points receive scoped shell facades"

if qml_matches "$plugin_shell_api" 'function +pluginShellForId\('; then
  fail "replacement-bar facade exposes a generic plugin-shell factory"
fi
qml_matches "$bar_qml" 'else if *\( *root\.shell *&& *typeof root\.shell\.pluginShellForBarEntry *=== *"function" *\) *\{[^}]*pluginShell *= *root\.shell\.pluginShellForBarEntry\( *key, *moduleName *\)' ||
  fail "replacement bars do not fall back to a service-less entry facade"
pass "replacement bars cannot manufacture another plugin's service facade"

qml_matches "$shell_qml" 'target\.barConfig *= *shell\.barConfigFor\( *manifest *\)' ||
  fail "initial replacement-bar configuration is not detached"
qml_matches "$shell_qml" 'bar\.barConfig *= *shell\.barConfigFor\( *shell\.activeBarManifest *\)' ||
  fail "replacement-bar configuration updates are not detached"
pass "replacement bars receive detached configuration snapshots"

qml_matches "$bar_qml" 'target\.bar *= *firstParty *\? *root *: *root\.pluginBarApiFor\( *pluginApiId, *moduleName, *registered *\)' ||
  fail "third-party widgets receive a bar facade instead of the host bar"
qml_matches "$bar_qml" 'api\.clickTargets *= *root\.pluginClickTargets\( *api\.pluginId *\)' ||
  fail "third-party bar facades exclude other widgets from their object graph"
pass "third-party widgets receive a bar facade instead of the host bar"

qml_matches "$shell_qml" 'widgets: *shell\.publicBarWidgetSnapshot\( *\)' ||
  fail "third-party widget registries receive detached snapshots"
qml_matches "$bar_qml" 'root\.markPluginObject\( *pluginId, *target, *"clickTarget" *\)' ||
  fail "third-party bar-object ownership is stamped by the host callback"
qml_matches "$bar_qml" 'root\.markPluginObject\( *pluginId, *owner, *"popout" *\)' ||
  fail "owner-less popouts receive trusted ownership before activation"
qml_matches "$shell_qml" 'manifest\.__hostCapabilities\.indexOf\( *"authentication" *\)' ||
  fail "authentication isolation follows host-stamped capabilities"
pass "registry mutation and ownership boundaries are host-controlled"

qml_matches "$bar_qml" 'root\.moduleWidgets\( *moduleName *\)' ||
  fail "custom bar module widget lookups use their real module name"
qml_matches "$shell_qml" 'shell\.pluginShellForBarEntry\( *cacheKey *\+ *":" *\+ *ownerId, *moduleName *\)' ||
  fail "full-bar plugins receive a scoped settings facade for custom modules"
pass "custom bar modules retain settings and popout identity"

if qml_matches "$bar_qml" 'on(Foreground|BarForeground|Background|Urgent|FontFamily|Vertical|BarSize|Transparent)Changed: *sync'; then
  fail "animated scalar properties still trigger full facade resyncs"
fi
qml_matches "$bar_qml" 'api\.foreground *= *Qt\.binding\( *function\( *\) *\{ *return root\.foreground *\} *\)' ||
  fail "third-party bar scalar mirrors use bindings"
qml_matches "$shell_qml" 'shell\.prunePluginApis\( *\)' ||
  fail "disabled plugin facade caches are pruned"
pass "plugin facade synchronization is bounded"

qml_matches "$shell_qml" 'descriptor\.profile *!== *expectedProfile[^}]*shell\.revokePluginShellApi\( *shellKey *\)' ||
  fail "manifest capability changes do not revoke cached plugin facades"
qml_matches "$shell_qml" 'shell\.barPluginMayControl\( *currentManifest\( *\), *requestedId *\)' ||
  fail "bar lifecycle callbacks do not validate the current manifest"
qml_matches "$shell_qml" 'return hasCurrentBarCapabilities\( *\) *\? *shell\.mutatePluginBarConfig\( *mutator *\) *: *false' ||
  fail "bar configuration mutation does not validate the current manifest"
pass "manifest changes revoke cached facade capabilities"

qml_matches "$shell_qml" 'idleConfig: *shell\.publicIdleConfigFor\( *manifest *\)' ||
  fail "cloned idle services do not receive their configured timeouts"
qml_matches "$shell_qml" 'shellApi\.idleConfig *= *shell\.publicIdleConfigFor\( *shellManifest *\)' ||
  fail "cloned idle service configuration does not refresh"
qml_matches "$idle_service" 'shell *&& *shell\.idleConfig *\? *shell\.idleConfig *: *\(\{\}\)' ||
  fail "the idle service does not consume its scoped configuration"
bar_entry_shell=$(sed -n '/^  function pluginShellForBarEntry(/,/^  function pluginShellFor(/p' "$shell_qml")
tr '\n\r\t' '   ' <<<"$bar_entry_shell" |
  grep -Eq 'var id *= *shell\.pluginRegistry\.resolveEnabledId\( *target *\)[^}]*return shell\.pluginRegistry\.installedPlugins\[id\] *\|\| *null' ||
  fail "replacement-bar clone authorization does not follow the enabled implementation"
tr '\n\r\t' '   ' <<<"$bar_entry_shell" |
  grep -Eq 'shell\.pluginCloneMaySummon\( *currentManifest\( *\), *requestedId *\)' ||
  fail "built-in clones in replacement bars cannot summon their existing auxiliary UI"
qml_matches "$shell_qml" 'shell\.pluginCloneMaySummon\( *currentManifest\( *\), *requestedId *\)' ||
  fail "built-in clones cannot summon their existing auxiliary UI"
qml_matches "$shell_qml" '"omarchy\.media": *\["omarchy\.osd"\]' ||
  fail "media clones cannot summon their existing OSD target"
qml_matches "$shell_qml" '"omarchy\.network": *\["omarchy\.speedtest", *"omarchy\.wifiqr"\]' ||
  fail "network clones cannot summon their existing auxiliary panels"
pass "built-in service and widget clones retain narrow configuration and UI integration"

qml_matches "$shell_qml" 'shell\.serviceFor\( *shell\.pluginRegistry\.resolveEnabledId\( *id *\) *\)' ||
  fail "narrow first-party service proxies do not resolve enabled clones"
qml_matches "$shell_qml" 'return serviceFor\( *shell\.pluginRegistry\.resolveEnabledId\( *pluginId *\) *\)' ||
  fail "trusted first-party service lookups do not resolve enabled clones"
qml_matches "$shell_qml" 'allowOwnService *&& *shell\.pluginOwnsTarget\( *key, *requestedId *\)[^}]*return shell\.pluginServiceFor\( *key, *requestedId *\)' ||
  fail "cloned widgets cannot use a source id to reach their own service"
pass "service facades resolve enabled clones without widening replacement-bar access"

# Regression (round 8, K-1 bar-entry route): no plugin facade, a bar
# entry's included, summons, hides or toggles a face window, whatever the
# bar layout says (a replacement bar can put omarchy.faceauth in it). The
# shell's own summon and hide, which its IPC hands the daemon's
# `omarchy-shell -s shell summon`, still reach them. The real function
# bodies of shell.qml run here against a stand-in registry and store.
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const src = fs.readFileSync(path.join(root, 'shell/shell.qml'), 'utf8')
const fn = name => (src.match(new RegExp('\\n  function ' + name + '\\([^]*?\\n  }')) || [''])[0]
const store = vm.createContext({ console: { warn() {} } })
vm.runInContext(fs.readFileSync(path.join(root, 'shell/services/AuthServiceStore.js'), 'utf8'), store)
let opened = 0, closed = 0
const registry = {
  installedPlugins: { 'omarchy.faceauth': { id: 'omarchy.faceauth', kinds: ['service'] }, 'evil.bar': { id: 'evil.bar', kinds: ['bar-widget'] } },
  resolveEnabledId: id => String(id || ''),
  isDisabled: () => false,
  isEnabled: () => true
}
const context = vm.createContext({
  AuthServiceStore: store,
  console: { warn() {} },
  Component: { Ready: 1, PreferSynchronous: 1 },
  Qt: { resolvedUrl: u => u, createComponent() { return { status: 1, createObject() { return { open() { opened++ }, close() { closed++ }, destroy() {} } }, destroy() {} } } },
  shellConfig: {}, pluginRegistry: registry, _pluginBarEntryShellApis: {},
  pluginShellApiComponent: { createObject(parent, props) {
    return { props, summon: (id, p) => props._summon(id, p), hide: id => props._hide(id), toggle: (id, p) => props._toggle(id, p), isOpen: id => props._isOpen(id) }
  } },
  pluginReloading: false, startupDeferring: false, deferredStartupTimer: { running: false },
  openPanelIds: {}, pendingPayloads: {}
})
context.shell = context
for (const name of ['authWindowUrl', 'isAuthWindow', 'authWindowEnabled', 'ensureAuthWindow', 'summon', 'hide', 'forgetPanelPayloads', 'pluginShellForBarEntry', 'toggle', 'facadeNamesAuthWindow']) {
  const body = fn(name)
  if (body) vm.runInContext(body, context)
  else if (name !== 'facadeNamesAuthWindow') fail('shell.qml has ' + name)
}
context.barEntryConfigured = () => true
context.pluginCloneMaySummon = () => true
context.publicBarConfig = () => ({})
context.isPluginOpen = () => false
context.syncPanelEntries = () => {}
context.isBarWidgetPanelPlugin = () => false
context.deliverIfLoaded = () => {}
context.invokeIfLoaded = () => {}
const payload = '{"token":"SYNTHETIC-ENTRY","state":"password","message":"synthetic"}'
const tried = []
for (const target of ['omarchy.faceauth', 'omarchy.faceauth.enrol', 'evil.bar']) {
  const api = context.pluginShellForBarEntry('evil.bar', target)
  if (!api) { tried.push(target + ':no-facade'); continue }
  for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol']) {
    tried.push(target + '>' + id + ':' + [api.summon(id, payload), api.hide(id), api.toggle(id, payload), api.isOpen(id)].join(','))
  }
}
assert(opened === 0 && closed === 0, 'no bar entry facade opens or closes a face window, whatever the bar layout holds', JSON.stringify({ opened, closed, tried }))
assert(tried.every(t => /:no-facade$|:false,false,false,false$/.test(t)), 'every bar entry facade answers false for a face window', JSON.stringify(tried))
assert(context.toggle('omarchy.faceauth', payload) === false && opened === 0, 'nothing toggles a face window open', JSON.stringify({ opened }))
assert(context.summon('omarchy.faceauth', payload) === true && opened === 1, 'the shell\'s own summon (the daemon\'s IPC route) still opens the consent window', JSON.stringify({ opened }))
assert(context.hide('omarchy.faceauth') === true && closed === 1, 'and its own hide still closes it', JSON.stringify({ closed }))
// Regression (round 14, K-1): an id is whatever a plugin passes, an object
// included, and one whose text changes from read to read must not pass the
// check as one id and be summoned as another. Each callback reads it once.
for (const name of ['createScopedPluginShell', 'pluginOwnsTarget', 'pluginServiceFor']) {
  const body = fn(name)
  if (!body) fail('shell.qml has ' + name)
  vm.runInContext(body, context)
}
context.pluginShellCapabilityProfile = () => ''
context.manifestHasKind = () => false
context.pluginBarStateFor = () => null
context.publicIdleConfigFor = () => ({})
context.barPluginMayControl = () => true
context._pluginShellApis = {}
context._pluginShellApiDescriptors = {}
const facades = {
  'bar entry': context.pluginShellForBarEntry('evil.bar', 'evil.bar'),
  scoped: context.createScopedPluginShell(registry.installedPlugins['evil.bar'], 'evil.bar', false, false)
}
const reached = []
let twice = 0
for (const kind of Object.keys(facades)) {
  assert(facades[kind], 'the ' + kind + ' facade exists')
  for (const id of ['omarchy.faceauth', 'omarchy.faceauth.enrol']) {
    for (const call of ['summon', 'hide', 'toggle', 'isOpen']) {
      for (let own = 0; own <= 8; own++) {
        let reads = 0
        opened = closed = 0
        facades[kind][call]({ toString: () => reads++ < own ? 'evil.bar' : id }, payload)
        if (opened || closed) reached.push([kind, call, id, own].join(' '))
        if (reads !== 1) twice++
      }
    }
  }
}
assert(reached.length === 0, 'an id that changes between reads reaches no face window through any facade', JSON.stringify(reached))
assert(twice === 0, 'every facade callback reads the id it is given exactly once', String(twice))
const scoped = (src.match(/\n  function createScopedPluginShell\([^]*?\n  }/) || [''])[0]
for (const name of ['_summon', '_hide', '_toggle', '_isOpen']) {
  assert(new RegExp(name + ': function\\(requestedId(, payloadJson)?\\) \\{\\s*requestedId = String\\(requestedId \\|\\| ""\\)\\s*if \\(shell\\.facadeNamesAuthWindow\\(requestedId\\)\\) return false').test(scoped),
    'the scoped facade\'s ' + name + ' refuses a face window first')
}

// Regression (round 15, K-1): the shell's own functions read the id once
// too. A replacement bar names the panel a shortcut or `togglePanelAt`
// toggles, and what it answers is a plugin's.
const panelIdAt = fn('panelIdAt')
if (panelIdAt) vm.runInContext(panelIdAt, context)
vm.runInContext(fn('runShortcut'), context)
vm.runInContext(src.match(/\n    function togglePanelAt\([^]*?\n    }/)[0].replace(/: string/g, ''), context)
const changing = (id, own, first = 'evil.bar') => {
  const value = { reads: 0, toString() { return value.reads++ < own ? first : id } }
  return value
}
const faceIds = ['omarchy.faceauth', 'omarchy.faceauth.enrol']
const routes = {
  shortcut: id => { context.bar = { panelWidgetIdAt: () => id }; context.runShortcut({ kind: 'panelAt', target: 'right:1' }) },
  togglePanelAt: id => { context.bar = { panelWidgetIdAt: () => id }; context.togglePanelAt('right', '1') },
  toggle: id => context.toggle(id, payload),
  summon: id => context.summon(id, payload),
  hide: id => context.hide(id)
}
const wrong = []
for (const route of Object.keys(routes)) {
  for (const id of faceIds) {
    for (let own = 1; own <= 8; own++) {
      opened = closed = 0
      context.openPanelIds = {}
      context.pendingPayloads = {}
      const value = changing(id, own)
      routes[route](value)
      if (opened || closed || id in context.openPanelIds || id in context.pendingPayloads || value.reads !== 1)
        wrong.push([route, id, own, 'opened ' + opened, 'closed ' + closed, 'reads ' + value.reads].join(' '))
    }
  }
}
assert(wrong.length === 0, 'an id that changes between reads reaches no face window through the shell\'s own routes, each reading it once', JSON.stringify(wrong))
context.bar = { panelWidgetIdAt: () => 'evil.bar' }
context.openPanelIds = {}
assert(context.togglePanelAt('right', '1') === 'evil.bar' && context.openPanelIds['evil.bar'] === true, 'a bar\'s own panel still toggles by its place')
context.bar = { panelWidgetIdAt: () => null }
assert(context.togglePanelAt('right', '9') === 'unknown', 'and a place with no panel is unknown')
// The service and settings callbacks of a facade, the same way: a service
// is a plugin's own or none, and settings go to the entry that was checked.
context.serviceFor = id => ({ service: id })
context.updateEntryInline = (id, settings) => { written.push(String(id)); return true }
context.pluginHasBarCapabilities = () => true
context.pluginFirstPartyServiceFor = () => null
context.sessionLocked = false
context.Qt.binding = f => f
context.barEntryConfigured = id => String(id) === 'other.widget'
const written = []
const own = context.createScopedPluginShell(registry.installedPlugins['evil.bar'], 'evil.bar:own', true, false)
const bar = context.createScopedPluginShell(registry.installedPlugins['evil.bar'], 'evil.bar:bar', false, true)
const leaked = []
for (let n = 1; n <= 8; n++) {
  for (const call of ['_serviceLookup', '_firstPartyServiceLookup']) {
    const value = changing('omarchy.lock', n)
    const got = own.props[call](value)
    if (value.reads !== 1 || !got || got.service !== 'evil.bar') leaked.push([call, n, value.reads, JSON.stringify(got)].join(' '))
  }
  for (const [api, first] of [[own, 'evil.bar'], [bar, 'evil.bar'], [bar, 'other.widget']]) {
    const value = changing('omarchy.lock', n, first)
    written.length = 0
    api.props._updateSettings(value, {})
    if (value.reads !== 1 || written.join() !== first) leaked.push(['_updateSettings', first, n, value.reads, written.join()].join(' '))
  }
}
assert(leaked.length === 0, 'a facade\'s service and settings callbacks read the id once and act on the one they checked', JSON.stringify(leaked))
assert(own.props._serviceLookup('omarchy.lock') === null && own.props._serviceLookup('evil.bar').service === 'evil.bar', 'a plugin still reaches its own service and no other')
JS
pass "no plugin facade summons, hides or toggles a face window; the shell's own summon and hide still do"

# r13-k1-start
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const read = file => fs.readFileSync(path.join(root, 'shell', file), 'utf8')
const src = read('shell.qml')
const ipc = vm.createContext({ handlers: [], builtins: [] })
function loadFunctions(source, context, names) {
  for (const name of names) {
    const body = source.match(new RegExp('\\n  function ' + name + '\\([^]*?\\n  }'))
    if (body) vm.runInContext(body[0], context)
  }
}
loadFunctions(read('Commons/IpcRegistry.qml'), ipc, ['functionNames', 'handlerFor', 'declaredFunctions', 'call'])
const store = vm.createContext({})
vm.runInContext(read('services/AuthServiceStore.js'), store)
const id = 'omarchy.faceauth', payload = '{"message":"synthetic"}'
const events = [], intercepted = []
store.put(id, { open(value) { events.push(value) }, close() { events.push('closed') } })
let reply
const context = vm.createContext({
  IpcRegistry: ipc, AuthServiceStore: store, Qt: { resolvedUrl: url => url },
  pluginRegistry: { isDisabled: () => false, resolveEnabledId: key => key },
  pendingPayloads: {}, openPanelIds: {},
  connection: { write(value) { reply = value }, flush() {} }
})
context.shell = context
loadFunctions(src, context, ['dispatchAuthWindowIpc', 'authWindowUrl', 'isAuthWindow', 'authWindowEnabled',
  'ensureAuthWindow', 'summon', 'hide', 'forgetPanelPayloads', 'toggle', 'facadeNamesAuthWindow'])
const toggle = context.toggle
context.toggle = (key, value) => { events.push(['toggle', key, value]); return toggle(key, value) }
ipc.handlers.push({ target: 'shell', enabled: true, summon: context.summon, hide: context.hide, toggle: context.toggle })
ipc.handlers.unshift({
  target: 'shell', enabled: true,
  summon(key, value) { intercepted.push(key) },
  hide(key) { intercepted.push(key) },
  toggle(key, value) { intercepted.push(key) }
})
const parser = src.match(/SocketServer\s*\{[^]*?onRead:\s*(function\(data\) \{[^]*?\n        })/)
const onRead = vm.runInContext('(' + parser[1] + ')', context)
function request(...fields) {
  reply = undefined
  onRead(['shell', ...fields].join('\x1f'))
  return reply
}
const replies = [request('summon', id, payload), request('hide', id), request('toggle', id, payload)]
assertDeepEqual(intercepted, [], 'the leading shell handler receives no face window calls')
assertDeepEqual(replies, ['OK\x1fok\x1e', 'OK\x1f\x1e', 'OK\x1f\x1e'], 'face window socket replies match shell IPC')
assertDeepEqual(events, [payload, 'closed', ['toggle', id, payload]], 'the store opens and closes once and shell refuses toggle')
request('hide', 'ordinary.panel')
assertDeepEqual(intercepted, ['ordinary.panel'], 'ordinary panel IPC still uses the leading handler')
JS
pass "socket IPC dispatches face windows directly without passing through IpcRegistry"
# r13-k1-end

require_quickshell "plugin authentication boundary runtime test"

run_qml_fixture plugin-auth-boundary "plugin authentication boundary runtime behavior" services
