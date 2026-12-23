#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

run_node_test <<'JS'
const fs = require('fs')
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')

assert(polkit.promptLooksFingerprint('Swipe your finger'), 'polkit detects fingerprint prompts')
assert(polkit.promptLooksFingerprint('fprintd verification'), 'polkit detects fprint prompts')
assert(!polkit.promptLooksFingerprint('Password:'), 'polkit ignores password prompts')

assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user"),
  'Authorize running command',
  'polkit uses a heading for standard pkexec prompts while the command goes on line two'
)
assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user", undefined, 'Claude'),
  'Authorize Claude to run command',
  'polkit names the agent in the heading for pkexec prompts'
)
assertEqual(
  polkit.authorizationLabel("Authentication is needed to run `/usr/bin/true' as the super user", undefined, ''),
  'Authorize running command',
  'polkit falls back when no agent name is given'
)
assertEqual(
  polkit.authorizationLabel('Authentication is required to format Crucial X10 Pro (/dev/sda)'),
  'Authorize formatting of Crucial X10 Pro (/dev/sda)',
  'polkit says which drive udisks is formatting'
)
assertEqual(
  polkit.authorizationLabel('Authentication is required to change system settings'),
  'Authentication is required to change system settings',
  'polkit preserves custom authorization messages'
)
assertEqual(
  polkit.authorizationLabel('Set up fingerprint authentication', key => key === 'fingerprint.authorize' ? 'Opsæt fingeraftryksgodkendelse' : key),
  'Opsæt fingeraftryksgodkendelse',
  'polkit translates the fingerprint setup policy message through the shell catalog'
)
assertEqual(
  polkit.promptProgram('Set up fingerprint authentication'),
  '',
  'fingerprint setup policy message hides the command line'
)
const multilineSh = "Authentication is needed to run `/usr/bin/sh -c\nfor f in /sys/device ... [ -w \"$f\" ] && echo 1 > \"$f\"\ndone\n' as the super user"
assertEqual(
  polkit.authorizationLabel(multilineSh),
  'Authorize running command',
  'polkit keeps a single-line heading for multi-line pkexec commands'
)
assertEqual(
  polkit.authorizationLabel(multilineSh, undefined, 'Antigravity'),
  'Authorize Antigravity to run command',
  'polkit names the agent in the heading for multi-line pkexec commands'
)
assertEqual(
  polkit.authorizationLabel("Authentication is required\nto update\tfirmware\n"),
  'Authentication is required to update firmware',
  'polkit collapses embedded newlines in custom authorization messages'
)
assertEqual(
  polkit.promptProgram(multilineSh),
  "/usr/bin/sh -c\nfor f in /sys/device ... [ -w \"$f\" ] && echo 1 > \"$f\"\ndone\n",
  'promptProgram preserves raw newlines so requester matching stays exact'
)

// A command that knows what its pkexec is for labels the prompt for that
// program once, within its minute; any other prompt keeps its own.
const pacman = "Authentication is needed to run `/usr/bin/pacman' as the super user"
const expected = { program: '/usr/bin/pacman', label: 'Authorize installing ChatGPT Desktop', until: 1000 }
assertEqual(polkit.expectedLabel(pacman, expected, 500), 'Authorize installing ChatGPT Desktop', 'a prompt for the program a command expected says what it asked')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/true' as the super user", expected, 500), '', 'a prompt for another program keeps its own label')
assertEqual(polkit.expectedLabel('Authentication is required to change system settings', expected, 500), '', 'a prompt that names no program keeps its own label')
assertEqual(polkit.expectedLabel(pacman, expected, 1001), '', 'a label not used within its minute is dropped')
assertEqual(polkit.expectedLabel(pacman, null, 500), '', 'with nothing expected a prompt keeps its own label')
const longLine = '/usr/bin/pacman -S --noconfirm valkey redis-cli sidekiq-dashboard postgresql-libs'
const cutPrompt = "Authentication is needed to run `" + longLine.slice(0, 38) + ' ... ' + longLine.slice(-37) + "' as the super user"
assertEqual(polkit.expectedLabel(cutPrompt, { program: longLine, label: 'Claude needs to install Valkey', until: 1000 }, 500), 'Claude needs to install Valkey', 'a long command line expected whole matches the prompt that cuts it')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/pacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), 'Install Valkey', 'a bare program name matches the resolved path in the prompt')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/unpacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), '', 'a bare program name does not match a different program suffix')
assertEqual(polkit.expectedLabel("Authentication is needed to run `/usr/bin/echo /usr/bin/pacman -S valkey' as the super user", { program: 'pacman -S valkey', label: 'Install Valkey', until: 1000 }, 500), '', 'a bare program name does not match when appearing inside arguments')
const longExe = '/usr/share/omarchy/bin/omarchy-setup-security-fingerprint-enroll enroll right-index-finger'
const cutExePrompt = "Authentication is needed to run `" + longExe.slice(0, 38) + ' ... ' + longExe.slice(-37) + "' as the super user"
assertEqual(
  polkit.expectedLabel(cutExePrompt, { program: 'omarchy-setup-security-fingerprint-enroll enroll right-index-finger', label: 'Set up fingerprint authentication', until: 1000 }, 500),
  'Set up fingerprint authentication',
  'a bare program name matches even when pkexec cuts inside the executable name'
)
const badPrefixExe = '/usr/share/omarchy/bin/unomarchy-setup-security-fingerprint-enroll enroll right-index-finger'
const cutBadPrefixPrompt = "Authentication is needed to run `" + badPrefixExe.slice(0, 38) + ' ... ' + badPrefixExe.slice(-37) + "' as the super user"
assertEqual(
  polkit.expectedLabel(cutBadPrefixPrompt, { program: 'omarchy-setup-security-fingerprint-enroll enroll right-index-finger', label: 'Set up fingerprint authentication', until: 1000 }, 500),
  '',
  'a bare program name cut inside the executable still rejects a different program prefix'
)
assertEqual(polkit.promptProgram(pacman), '/usr/bin/pacman', 'a pkexec prompt names the program it runs, which a label never hides')
assertEqual(polkit.promptProgram("Authentication is needed to run `/usr/bin/sh -c echo it's' as the super user"), "/usr/bin/sh -c echo it's", 'a command line holding a quote is read up to the quote that closes it')
assertEqual(JSON.stringify(polkit.parseRequester('claude\tClaude\t0\n')), JSON.stringify({ mark: 'claude', name: 'Claude', light: false }), 'parseRequester reads mark, display name, and light flag')
assertEqual(JSON.stringify(polkit.parseRequester('codex\tCodex\t1\n')), JSON.stringify({ mark: 'codex', name: 'Codex', light: true }), 'parseRequester preserves the light-variant flag')
assertEqual(polkit.parseRequester('../../x\tBad\t0'), null, 'a mark is a file name in the agents plugin, never a path')
assertEqual(polkit.parseRequester(''), null, 'empty requester output yields null')

assert(
  polkit.fingerprintConfiguredFromPamConfig(`
# comment
auth sufficient pam_fprintd.so
auth include system-auth
`),
  'polkit detects fingerprint in a PAM config'
)
assert(
  polkit.fingerprintConfiguredFromPamConfig(`
auth [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed
auth sufficient pam_fprintd.so
auth required pam_unix.so
`),
  'polkit detects fingerprint even behind a clamshell gate'
)
// The polkit line is read out of the setup script, so the agent is tested on
// what setup writes: the whole polkit-1 it creates when none exists, and the
// line alone, which it inserts into an existing one.
const setupScript = fs.readFileSync(path.join(process.env.ROOT, 'bin/omarchy-setup-security-face'), 'utf8')
const polkitLine = (setupScript.match(/^polkit_face_line='(.*)'$/m) || [])[1]
assert(polkitLine, 'setup names its polkit line')
const createdStack = (setupScript.match(/^polkit_stack="([\s\S]*?)"$/m) || [])[1]
assert(/pam_stack_write \/etc\/pam\.d\/polkit-1 "\$polkit_stack"/.test(setupScript), 'setup writes that stack as polkit-1 when none exists')
assert(createdStack && createdStack.includes('$polkit_face_line'), 'setup writes a whole polkit-1 around its line when none exists')
assert(
  polkit.faceConsentConfiguredFromPamConfig(createdStack.replace('$polkit_face_line', polkitLine)),
  "the polkit-1 setup creates puts the face window in charge of the request"
)
assert(
  polkit.faceConsentConfiguredFromPamConfig(`${polkitLine}\nauth include system-auth\n`),
  "the line setup inserts into an existing polkit-1 puts the face window in charge of the request"
)
assert(
  !polkit.faceConsentConfiguredFromPamConfig(`${polkitLine.replace(/ consent$/, '')}\nauth include system-auth\n`),
  "the same line without consent leaves the agent dialog as it was"
)
assert(
  !polkit.fingerprintConfiguredFromPamConfig(`
account include system-auth
auth include system-auth
auth required pam_unix.so
`),
  'polkit reports no fingerprint when pam_fprintd is absent'
)

// Auth completion, drive unlock completion, and Escape must drop the
// exclusive-focus overlay immediately instead of holding it behind a timer.
const vm = require('vm')
const agentSource = fs.readFileSync(path.join(root, 'shell/plugins/polkit/PolkitAgent.qml'), 'utf8')
const dialogExpr = agentSource.match(/readonly property bool dialogVisible:\s*([^\n]+)/)[1]
const faceModeExpr = agentSource.match(/readonly property bool faceMode:\s*([^\n]+)/)[1]
const fingerprintPendingExpr = (agentSource.match(/readonly property bool fingerprintPending:\s*([^\n]+)/) || [])[1] || 'false'
const fingerprintModeExpr = agentSource.match(/readonly property bool fingerprintMode:\s*([^\n]+)/)[1]
const labelProgramExpr = agentSource.match(/readonly property string labelProgram:\s*([^\n]+)/)[1]
const extractFn = (name, required = true) => {
  const m = agentSource.match(new RegExp(`^( *)function ${name}\\([^)]*\\)\\s*\\{([\\s\\S]*?)\\n\\1\\}`, 'm'))
  if (!m) {
    if (required) throw new Error('missing function ' + name)
    return ''
  }
  return m[0]
}
const activeHandler = agentSource.match(/onIsActiveChanged:\s*\{([\s\S]*?)\n      \}/)[1]
const succeededBody = agentSource.match(/function onAuthenticationSucceeded\(\)\s*\{([\s\S]*?)\n    \}/)[0]
const cancelledBody = agentSource.match(/function onAuthenticationRequestCancelled\(\)\s*\{([\s\S]*?)\n    \}/)[0]

const makeScope = () => {
  let cancelled = 0
  const scope = {
    polkitAgent: { isActive: true, flow: { message: '', cancelAuthenticationRequest: () => { cancelled += 1 } } },
    get agentActive() { return !!scope.polkitAgent && scope.polkitAgent.isActive },
    faceConfigured: false,
    fingerprintConfigured: false,
    laptopClosed: false,
    faceAsked: false,
    faceMode: false,
    refusing: false,
    closing: false,
    dismissed: false,
    closeTimer: { stop: () => {}, restart: () => {} },
    errorTimer: { stop: () => {}, restart: () => {} },
    requesterTimeout: { stop: () => {}, restart: () => {} },
    driveDevice: '',
    driveLabel: '',
    driveQueue: [],
    submitted: true,
    cancelRevealed: false,
    pointerGate: { reset: () => {} },
    currentMessage: 'auth',
    currentLabel: 'label',
    currentAgent: { mark: 'claude', name: 'Claude', light: false },
    requesterPending: false,
    requestSerial: 0,
    expected: null,
    PolkitModel: polkit,
    findRequester: () => {},
    currentPrompt: 'Password:',
    currentSupplementary: '',
    responseRequired: true,
    responseVisible: false,
    failed: false,
    errorFlash: false,
    passwordInput: { text: 'secret' },
    I18n: { t: key => key === 'polkit.unlockDrive' ? 'Unlock %1' : key },
    refreshLidState: () => {},
    triggerFailureFeedback: () => {},
    refocus: () => {},
    console: { log: () => {} },
    Qt: { callLater: () => {} },
    get cancelledCount() { return cancelled },
  }
  scope.root = scope
  vm.createContext(scope)
  vm.runInContext([
    extractFn('authorizationLabel'),
    extractFn('hideCancel'),
    extractFn('clearRequester'),
    extractFn('resetSnapshot'),
    extractFn('syncFromFlow'),
    extractFn('nextDrive'),
    extractFn('beginDrive'),
    extractFn('driveChecked'),
    extractFn('dismissPolkit', false),
    extractFn('beginFlow'),
    extractFn('cancelRequest'),
    extractFn('cancelRefusal', false),
    extractFn('onAuthenticationFailed'),
    succeededBody,
    cancelledBody,
    `function onAgentActiveChanged(isActive) { ${activeHandler} }`,
  ].filter(Boolean).join('\n'), scope)
  Object.defineProperty(scope, 'fingerprintPending', { get: () => vm.runInContext(`(${fingerprintPendingExpr})`, scope) })
  Object.defineProperty(scope, 'faceMode', { get: () => vm.runInContext(`(${faceModeExpr})`, scope) })
  Object.defineProperty(scope, 'dialogVisible', { get: () => vm.runInContext(`(${dialogExpr})`, scope) })
  Object.defineProperty(scope, 'fingerprintMode', { get: () => vm.runInContext(`(${fingerprintModeExpr})`, scope) })
  scope.isDialogVisible = () => vm.runInContext(`(${dialogExpr})`, scope)
  scope.getLabelProgram = () => vm.runInContext(`(${labelProgramExpr})`, scope)
  return scope
}

{
  const s = makeScope()
  assert(s.isDialogVisible(), 'polkit dialog is visible while active')
  s.cancelRequest()
  assert(!s.isDialogVisible(), 'cancelling polkit hides the overlay immediately even while polkitd is still active')
  assertEqual(s.cancelledCount, 1, 'cancelling polkit forwards cancellation to the flow')
  s.beginFlow()
  assert(s.isDialogVisible(), 'a subsequent polkit request shows the dialog again')
}
{
  // Quickshell sets isActive before emitting authenticationRequestStarted;
  // syncing on isActive must not consume expected before beginFlow takes it.
  const s = makeScope()
  s.currentLabel = ''
  s.polkitAgent.flow.message = pacman
  s.expected = { program: '/usr/bin/pacman', label: 'Install Valkey', until: Date.now() + 60000 }
  s.onAgentActiveChanged(true)
  s.beginFlow()
  assertEqual(s.currentLabel, 'Install Valkey', 'beginFlow preserves an expected label even after isActive fires first')
  assertEqual(s.expected, null, 'consuming an expected label clears it for subsequent requests')
}
{
  const s = makeScope()
  s.onAuthenticationSucceeded()
  assert(!s.isDialogVisible(), 'successful polkit auth hides the overlay immediately')
}
{
  const s = makeScope()
  s.onAuthenticationRequestCancelled()
  assert(!s.isDialogVisible(), 'remote polkit cancellation hides the overlay immediately')
}
{
  // Completing polkit with a queued drive advances to the drive prompt right
  // away and keeps it intact when polkitd finishes tearing down its flow.
  const s = makeScope()
  s.driveQueue = [{ device: '/dev/sdb1', label: 'Backup' }]
  s.cancelRequest()
  assert(s.isDialogVisible(), 'queued drive takes over immediately after polkit is cancelled')
  assertEqual(s.driveDevice, '/dev/sdb1', 'queued drive becomes active right away')
  s.onAuthenticationRequestCancelled()
  s.polkitAgent.isActive = false
  s.onAgentActiveChanged(false)
  assertEqual(s.driveDevice, '/dev/sdb1', 'delayed polkit teardown does not clear the active drive prompt')
  assertEqual(s.currentLabel, 'Unlock Backup', 'delayed polkit teardown preserves the drive label')
  s.driveChecked('/dev/sdb1', 0, '')
  assert(!s.isDialogVisible(), 'successful drive unlock hides the overlay immediately')
}
{
  // Multi-line labels and commands collapse to a single line in the pill,
  // and whitespace-only messages fall back to the default prompt.
  const s = makeScope()
  s.currentLabel = 'Apply\nGPU   workaround'
  s.currentMessage = multilineSh
  assertEqual(s.authorizationLabel(multilineSh), 'Apply GPU workaround', 'agent authorizationLabel flattens multi-line custom labels')
  assertEqual(
    s.getLabelProgram(),
    '/usr/bin/sh -c for f in /sys/device ... [ -w "$f" ] && echo 1 > "$f" done',
    'agent labelProgram flattens multi-line commands for display'
  )
  s.currentLabel = ''
  assertEqual(
    s.getLabelProgram(),
    '/usr/bin/sh -c for f in /sys/device ... [ -w "$f" ] && echo 1 > "$f" done',
    'unlabelled pkexec prompt still shows its command on the second line'
  )
  s.currentMessage = 'Authentication is required to format Crucial X10 Pro (/dev/sda)'
  assertEqual(s.getLabelProgram(), '', 'non-pkexec prompts leave the second line empty')
  s.currentLabel = '   \n  '
  assertEqual(s.authorizationLabel('  \n\t '), 'polkit.authenticationNeeded', 'whitespace-only label and message fall back to default authentication prompt')
}
{
  // Revealing the Cancel pill on one prompt never leaks into the next prompt
  // (whether advancing to a queued drive or preempting a drive with polkit).
  const s = makeScope()
  s.cancelRevealed = true
  s.driveQueue = [{ device: '/dev/sdb1', label: 'Backup' }]
  s.cancelRequest()
  assertEqual(s.cancelRevealed, false, 'cancelling polkit resets cancelRevealed before advancing to a queued drive')
  s.cancelRevealed = true
  s.beginFlow()
  assertEqual(s.cancelRevealed, false, 'preempting an active drive prompt with polkit resets cancelRevealed')
}

const agent = agentSource
// The retry makes the new agent on a later turn: made in the same handler, it
// would find the old one still holding Quickshell's one agent slot and never
// register, so only every other retry would count.
const retry = agent.match(/id: registerRetry[\s\S]*?onTriggered: \{([\s\S]*?)\n    \}/)
assert(retry, 'the agent retries its registration')
assert(/agentLoader\.active = false/.test(retry[1]), 'the retry drops the old agent')
assert(!/agentLoader\.active = true/.test(retry[1]), 'the retry does not make the new agent in the same handler')
assert(/Qt\.callLater\(root\.reloadAgent\)/.test(retry[1]), 'the retry makes the new agent on the next turn')
const reload = agent.match(/function reloadAgent\(\) \{([\s\S]*?)\n  \}/)
assert(reload && /^\s*agentLoader\.active = true\s*$/.test(reload[1]), 'reloadAgent makes the new agent and does nothing else')
// A face refusal reaches the agent as a PAM failure; polkit would then ask
// again forever. The agent must cancel the request instead, and only when
// no password was submitted from its own dialog.
const failed = agent.match(/function onAuthenticationFailed\(\) \{([\s\S]*?)\n    \}/)
assert(failed, 'the agent handles authenticationFailed')
assert(/if \(root\.faceConfigured && !root\.submitted\)/.test(failed[1]), 'a failure in face mode with nothing submitted is the face refusal')
// The cancel is deferred past the flow restart, and lands only on the flow
// that was refused: a drive that took the card as that flow ended, or the
// next request, is left alone.
const faceRefusal = () => {
  const s = makeScope()
  Object.assign(s, { faceConfigured: true, submitted: false, responseRequired: false })
  s.beginFlow()
  s.later = []
  s.Qt.callLater = f => { s.later.push(f) }
  s.onAuthenticationFailed()
  return s
}
{
  const s = faceRefusal()
  assert(s.later.length === 1 && s.cancelledCount === 0 && !s.isDialogVisible(), 'a face refusal defers its cancel and shows nothing meanwhile')
  s.later.shift()()
  assertEqual(s.cancelledCount, 1, 'the deferred cancel ends the refused request')
}
{
  const s = faceRefusal()
  s.driveQueue = [{ device: '/dev/sdb1', label: 'Backup' }]
  s.onAuthenticationRequestCancelled()
  assertEqual(s.driveDevice, '/dev/sdb1', 'a queued drive takes the card as the refused request ends')
  s.later.shift()()
  assert(s.driveDevice === '/dev/sdb1' && s.isDialogVisible(), 'the refusal\'s deferred cancel leaves that drive asking', JSON.stringify({ drive: s.driveDevice }))
}
{
  const s = faceRefusal()
  let nextCancelled = 0
  s.polkitAgent.flow = { message: '', cancelAuthenticationRequest: () => { nextCancelled += 1 } }
  s.beginFlow()
  s.later.shift()()
  assert(nextCancelled === 0 && !s.dismissed, 'the refusal\'s deferred cancel never ends the next request', JSON.stringify({ nextCancelled, dismissed: s.dismissed }))
}
assert(/root\.refusing = true/.test(failed[1]), 'the agent marks the refusal before the cancel lands')
assert(/dialogVisible: \(agentActive && !dismissed && !faceMode && !refusing\) \|\| driveDevice !== ""/.test(agent), 'the dialog stays hidden while a face refusal is being canceled')
assert(failed[1].indexOf('return') !== -1 && failed[1].indexOf('return') < failed[1].indexOf('root.triggerFailureFeedback()'), 'no failure feedback is shown for a face refusal')
// Upstream closes the card the moment a request ends. A face request never
// showed the card, so when it ends on its own (granted after a nod) the card
// stays hidden and no password card flashes; and a new flow drops a failure
// flash left from the request before it.
for (const queued of [[], [{ device: '/dev/sdb1', label: 'Backup' }]]) {
  const drive = queued.length ? 'with a drive queued' : 'with nothing queued'
  const s = makeScope()
  s.faceConfigured = true
  s.submitted = false
  s.responseRequired = false
  s.driveQueue = queued.slice()
  s.beginFlow()
  assert(!s.isDialogVisible(), 'a face request keeps the password card hidden while the face window answers, ' + drive)
  // Granted after a nod: success arrives while polkit still holds the request.
  s.onAuthenticationSucceeded()
  if (queued.length) assert(s.isDialogVisible() && s.driveDevice === '/dev/sdb1' && s.currentLabel === 'Unlock Backup', 'the queued drive takes the card at once, ' + drive, JSON.stringify({ drive: s.driveDevice, label: s.currentLabel }))
  else assert(!s.isDialogVisible() && !s.responseRequired, 'a face request granted while still active never shows the card or a password field, ' + drive)
  s.polkitAgent.isActive = false
  s.onAgentActiveChanged(false)
  if (queued.length) assertEqual(s.driveDevice, '/dev/sdb1', 'the request ending after it leaves the drive asking')
  else assert(!s.isDialogVisible(), 'a face request that ends on its own leaves the card hidden')
}
// With both fingerprint and face in the stack, PAM waits on the reader
// first: the reader's prompt shows until pam_faceauth asks its cookie
// question, then the face window has the request and the card hides. A
// failed password starts the stack over, the reader first.
{
  const s = makeScope()
  Object.assign(s, { faceConfigured: true, fingerprintConfigured: true, submitted: false, responseRequired: false })
  s.beginFlow()
  assert(s.isDialogVisible() && s.fingerprintMode, 'the reader\'s prompt shows while PAM waits on the fingerprint', JSON.stringify({ visible: s.isDialogVisible(), faceMode: s.faceMode }))
  let answered = ''
  s.polkitAgent.flow = { message: '', isResponseRequired: true, inputPrompt: 'faceauth: polkit cookie challenge ' + '0123456789abcdef'.repeat(2), cookie: 'c-1', submit: t => { answered = t }, cancelAuthenticationRequest: () => {} }
  s.syncFromFlow()
  assert(answered !== '' && s.faceMode && !s.isDialogVisible(), 'the face step\'s cookie question hands the request to the face window')
  s.polkitAgent.flow = { message: '', isResponseRequired: false }
  s.submitted = true
  s.onAuthenticationFailed()
  s.submitted = false
  s.errorFlash = false
  assert(s.fingerprintMode && s.isDialogVisible(), 'a failed password starts over at the reader')
  s.laptopClosed = true
  assert(s.faceMode && !s.isDialogVisible(), 'with the lid shut the reader is skipped and face has the request at once')
}
// A coding agent's pkexec on a machine with face set up: the lookup ends
// while the face window has the request and the card is hidden. The agent
// it names is kept for the card a fall back to the password shows.
{
  const s = makeScope()
  Object.assign(s, { faceConfigured: true, submitted: false, responseRequired: false })
  s.beginFlow()
  const exited = agentSource.match(/id: requesterProc[\s\S]*?onExited: \{([\s\S]*?)\n    \}/)[1]
  s.requesterProc = { forSerial: s.requestSerial }
  s.requesterOut = { text: 'codex\tCodex\t1\n' }
  s.currentAgent = null
  s.requesterPending = true
  vm.runInContext(`with (requesterProc) { ${exited} }`, s)
  assert(!s.isDialogVisible() && s.currentAgent && s.currentAgent.name === 'Codex' && !s.requesterPending, 'an agent found while the face window has the request is kept', JSON.stringify(s.currentAgent))
}
{
  const s = makeScope()
  s.errorFlash = true
  s.beginFlow()
  assertEqual(s.errorFlash, false, 'a new flow drops the last one\'s failure flash')
}
// The daemon labels a request with a context only when it came over a
// connection from the very process systemd says connected polkit's helper:
// the agent itself. A child process (the faceauth CLI) would be a different
// peer, and a description planted by any other process of the user's would
// match just as well.
const tell = agent.match(/function tellFaceauth\(\) \{([\s\S]*?)\n  \}/)
assert(tell, 'the agent tells faceauth about the request')
assert(/contextSocket\.connected = true/.test(tell[1]), 'the context goes over the agent\'s own socket connection')
assert(!/consent-context/.test(tell[1]) && !/contextProc/.test(agent), 'the context is not sent through a child process')
assert(/Socket \{\s*id: contextSocket\s*path: "\/run\/faceauth\/sock"/.test(agent), 'the socket is the daemon\'s')
assert(/context_action: String\(flow\.actionId/.test(tell[1]) && /context_message: String\(flow\.message/.test(tell[1]), 'the context carries the action and the message')
assert(/details\["polkit\.caller-pid"\]/.test(tell[1]) && /details\["polkit\.subject-pid"\]/.test(tell[1]), 'the context carries polkitd\'s caller and subject pids when the flow exposes its details')
assert(/var details = flow\.details \|\| \{\}/.test(tell[1]), 'a Quickshell without request details still sends the context')
assert(/if \(flow\.details === undefined && !root\.detailsWarned\) \{\s*root\.detailsWarned = true\s*console\.warn\(/.test(tell[1]), 'a Quickshell without request details is warned about once per shell')

// The face daemon matches a polkit request to its context by polkit's
// cookie, which pam_faceauth asks the agent for through polkit's own helper:
// the agent says it answers that prompt, answers it with the request's
// cookie before anything is shown, and treats no other prompt as it.
// It names the prompt it answers by the text the prompt starts with (a shell
// that knows another text is never asked this one). The prompt ends with a
// fresh challenge, and the answer carries it back with the cookie behind a
// tag, so nothing typed into a prompt shown by mistake is ever taken for
// one: a password was chosen before its challenge existed.
const challenge = '0123456789abcdef0123456789abcdef'
const question = 'faceauth: polkit cookie challenge ' + challenge
assert(/context_cookie_prompt: PolkitModel\.FACEAUTH_COOKIE_PROMPT/.test(tell[1]), 'the context names the cookie prompt the agent answers')
assertEqual(polkit.FACEAUTH_COOKIE_PROMPT, 'faceauth: polkit cookie challenge ', 'the prompt starts with the face daemon\'s text')
assert(polkit.isFaceauthCookiePrompt(question), 'the cookie prompt is recognized')
assertEqual(polkit.faceauthCookieChallenge(question), challenge, 'its challenge is read off its end')
assertEqual(polkit.faceauthCookieAnswer(question, '1-ab-2-3'), 'faceauth-cookie ' + challenge + ' 1-ab-2-3', 'the answer is the tag, the challenge and the cookie')
assertEqual(polkit.faceauthCookieAnswer(question, ''), 'faceauth-cookie ' + challenge + ' ', 'no cookie is the tag and the challenge alone')
assertEqual(polkit.faceauthCookieAnswer(question, undefined), 'faceauth-cookie ' + challenge + ' ', 'a flow with no cookie answers the tag and the challenge alone')
// A cookie prompt without a well-formed challenge is still never shown: it is
// answered with nothing, which the module takes as no answer.
for (const bad of ['faceauth: polkit cookie challenge ', question + '0', question.slice(0, -1), 'faceauth: polkit cookie challenge ' + challenge.toUpperCase(), question + ' ', question + '\n', question + ' 1-ab-2-3']) {
  assert(polkit.isFaceauthCookiePrompt(bad), `still the cookie prompt: ${JSON.stringify(bad)}`)
  assertEqual(polkit.faceauthCookieChallenge(bad), '', `no challenge in ${JSON.stringify(bad)}`)
  assertEqual(polkit.faceauthCookieAnswer(bad, '1-ab-2-3'), '', `answered with nothing: ${JSON.stringify(bad)}`)
}
for (const other of ['Password:', 'faceauth: polkit request cookie', 'faceauth: polkit cookie challenge', ' ' + question, 'Faceauth: polkit cookie challenge ' + challenge, '', undefined]) {
  assert(!polkit.isFaceauthCookiePrompt(other), `not the cookie prompt: ${JSON.stringify(other)}`)
}
const sync = agent.match(/function syncFromFlow\(\) \{([\s\S]*?)\n  \}/)
assert(sync, 'the agent syncs from its flow')
const answer = sync[1].indexOf('PolkitModel.isFaceauthCookiePrompt(flow.inputPrompt)')
assert(answer !== -1, 'the flow sync answers the cookie prompt')
assert(answer < sync[1].indexOf('currentPrompt ='), 'the cookie prompt is answered before the prompt is shown')
assert(answer < sync[1].indexOf('responseRequired = !!flow.isResponseRequired'), 'the cookie prompt never switches the dialog to a password field')
assert(/flow\.submit\(PolkitModel\.faceauthCookieAnswer\(flow\.inputPrompt, root\.faceConfigured \? flow\.cookie : ""\)\)\s*return/.test(sync[1]), 'it answers with the prompt\'s challenge and the request\'s cookie when face is configured, and no cookie otherwise, then stops')
JS

# requester.py finds the agent a pkexec prompt comes from in OMARCHY_PROC_ROOT:
# this user's pkexec running the prompt's command line, then up its parents.
uid=$(id -u)
proc_dir=$(mktemp -d)
trap 'rm -rf "$proc_dir"' EXIT

fake_process() { # pid ppid comm uid [arguments...]
  local pid=$1 ppid=$2 comm=$3 owner=$4
  shift 4
  mkdir -p "$proc_dir/$pid"
  printf '%s\n' "$comm" >"$proc_dir/$pid/comm"
  printf '%s (%s) S %s 0 0\n' "$pid" "$comm" "$ppid" >"$proc_dir/$pid/stat"
  printf 'Name:\t%s\nUid:\t%s\t0\t0\t0\n' "$comm" "$owner" >"$proc_dir/$pid/status"
  printf '%s\0' "$comm" "$@" >"$proc_dir/$pid/cmdline"
  : >"$proc_dir/$pid/environ"
}

requester() {
  OMARCHY_PROC_ROOT="$proc_dir" python3 "$ROOT/shell/plugins/polkit/requester.py" "$1"
}

long=(/usr/bin/pacman -S --noconfirm valkey redis-cli sidekiq-dashboard postgresql-libs)
fake_process 100 1 claude "$uid"
fake_process 101 100 bash "$uid"
fake_process 102 101 pkexec "$uid" --disable-internal-agent "${long[@]}"
shown="${long[*]}"
shown="${shown:0:38} ... ${shown: -37}"
[[ $(requester "$shown") == $'claude\tClaude\t0' ]] || fail "polkit names the agent a pkexec runs under, its command line cut as the prompt cuts it"
pass "polkit names the agent a pkexec runs under, its command line cut as the prompt cuts it"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 foot "$uid"
fake_process 101 100 bash "$uid"
fake_process 102 101 pkexec "$uid" /usr/bin/true
[[ -z $(requester /usr/bin/true) ]] || fail "polkit names no agent for a pkexec from a terminal"
pass "polkit names no agent for a pkexec from a terminal"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/pacman -Syu
[[ -z $(requester "/usr/bin/rm -rf /srv") ]] || fail "polkit names no agent when no pkexec runs the prompt's command line"
pass "polkit names no agent when no pkexec runs the prompt's command line"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 node "$uid"
fake_process 101 100 bash "$uid"
printf 'PATH=/usr/bin\0CLAUDECODE=1\0' >"$proc_dir/101/environ"
fake_process 102 101 pkexec "$uid" true
[[ $(requester /usr/local/bin/true) == $'claude\tClaude\t0' ]] || fail "polkit knows Claude Code by its environment, and a program given by name by the end of the line"
pass "polkit knows Claude Code by its environment, and a program given by name by the end of the line"
[[ -z $(requester "/usr/bin/echo /usr/local/bin/true") ]] || fail "polkit does not match a bare program name when it appears in arguments"
pass "polkit does not match a bare program name when it appears in arguments"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 node "$uid" /usr/bin/copilot --stdio
fake_process 101 100 pkexec "$uid" -- /usr/bin/true
[[ $(requester /usr/bin/true) == $'copilot\tCopilot\t1' ]] || fail "polkit recognizes interpreter-wrapped agents and pkexec -- separator"
pass "polkit recognizes interpreter-wrapped agents and pkexec -- separator"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 bash "$uid"
printf 'ANTIGRAVITY_AGENT=1\0' >"$proc_dir/100/environ"
fake_process 101 100 pkexec "$uid" /usr/bin/true
[[ $(requester /usr/bin/true) == $'agy\tAntigravity\t1' ]] || fail "polkit recognizes Antigravity from its environment"
pass "polkit recognizes Antigravity from its environment"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/true
fake_process 200 1 codex "$uid"
fake_process 201 200 pkexec "$uid" /usr/bin/pacman -Syu
fake_process 300 1 grok 4242
fake_process 301 300 pkexec 4242 /usr/bin/pacman -Syu
[[ $(requester "/usr/bin/pacman -Syu") == $'codex\tCodex\t1' ]] || fail "polkit picks the pkexec that runs the prompt's command line, of this user"
pass "polkit picks the pkexec that runs the prompt's command line, of this user"

rm -rf "${proc_dir:?}"/*
fake_process 100 1 claude "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/true
fake_process 200 1 foot "$uid"
fake_process 201 200 pkexec "$uid" /usr/bin/true
[[ -z $(requester /usr/bin/true) ]] || fail "polkit names no agent when two waiting pkexecs disagree"
pass "polkit names no agent when two waiting pkexecs disagree"

rm -rf "${proc_dir:?}"/*
multiline_script=$'for f in /sys/devices/system/cpu/cpu*/cpufreq/boost; do\n  [ -w "$f" ] && echo 1 > "$f"\ndone'
fake_process 100 1 agy "$uid"
fake_process 101 100 pkexec "$uid" /usr/bin/sh -c "$multiline_script"
multiline_raw="/usr/bin/sh -c $multiline_script"
multiline_shown="${multiline_raw:0:38} ... ${multiline_raw: -37}"
[[ $(requester "$multiline_shown") == $'agy\tAntigravity\t1' ]] || fail "polkit still recognizes the agent behind a multi-line pkexec command"
pass "polkit still recognizes the agent behind a multi-line pkexec command"

# Regression (round 7, SX-1, X-13, SX-6): the agent reads the polkit stack
# as Linux-PAM does: a module counts only on an auth line (the type without
# case, one leading `-`). Since round 10 a backslash or a carriage return
# anywhere puts the stack off the allowlist, so it counts as not configured.
run_node_test <<'JS'
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
assert(!polkit.faceConsentConfiguredFromPamConfig('session required pam_faceauth.so socket=/run/faceauth/sock consent\n'), 'a pam_faceauth session line is not the face window')
assert(!polkit.fingerprintConfiguredFromPamConfig('session sufficient pam_fprintd.so\n'), 'a pam_fprintd session line is not fingerprint')
assert(polkit.faceConsentConfiguredFromPamConfig(consent.replace(/^auth/, '-AUTH') + '\n'), 'an -AUTH face line is the face window')
assert(polkit.fingerprintConfiguredFromPamConfig('Auth sufficient pam_fprintd.so\n'), 'an Auth fingerprint line is fingerprint')
assert(!polkit.faceConsentConfiguredFromPamConfig(consent + '\r\nauth include system-auth\r\n'), 'a stack with CRLF line ends is off the allowlist, so not configured (round 10)')
assert(!polkit.faceConsentConfiguredFromPamConfig('auth [success=done auth_err=die default=ignore] \\\n  pam_faceauth.so socket=/run/faceauth/sock consent\n'), 'a face line continued on the next line is off the allowlist, so not configured (round 10)')
assert(!polkit.faceConsentConfiguredFromPamConfig('auth required pam_exec.so quiet \\  \nauth sufficient pam_faceauth.so socket=/run/faceauth/sock consent\n'), 'a face module after a backslash is off the allowlist, so not configured (round 10)')
assert(!polkit.fingerprintConfiguredFromPamConfig('auth required pam_exec.so quiet \\\npam_fprintd.so\n'), 'a fingerprint module after a backslash is off the allowlist, so not configured (round 10)')
JS
pass "the agent reads only auth lines, and a backslash or carriage return counts as not configured"

# Regression (round 8, SX-11): the agent reads polkit-1 as Linux-PAM runs
# it: the stacks its auth lines include or substack (a bare name in the
# config directory, an absolute path as given) are read too, so a consent
# or fingerprint line in one counts. What it cannot read (a missing stack,
# a loop, a NUL byte, a line libpam reads differently) adds nothing, so a
# module only there counts as not configured: the password card shows and
# no cookie goes to the face daemon on a guess. Since round 10 one stack
# it cannot read makes the whole walk not configured, lines it can read
# included.
run_node_test <<'JS'
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
const files = {
  '/etc/pam.d/child': consent + '\n',
  '/etc/pam.d/fp': 'auth sufficient pam_fprintd.so\n',
  '/etc/pam.d/nested': 'auth include child\n',
  '/etc/pam.d/system-auth': 'auth [success=1 default=bad] pam_unix.so try_first_pass\nauth required pam_deny.so\n',
  '/etc/pam.d/loop': 'auth include loop\n',
  '/etc/pam.d/nul': consent + '\u0000x\n',
  '/etc/pam.d/odd': '[auth] sufficient pam_faceauth.so socket=/run/faceauth/sock consent\n',
  '/srv/pam/abs': consent + '\n'
}
const reads = []
const read = p => { reads.push(p); return Object.prototype.hasOwnProperty.call(files, p) ? files[p] : null }
const face = text => polkit.faceConsentConfiguredFromPamConfig(text, read, '/etc/pam.d')
const fingerprint = text => polkit.fingerprintConfiguredFromPamConfig(text, read, '/etc/pam.d')
assert(face('auth include child\nauth include system-auth\n'), 'a consent line in an included stack is the face window')
assert(face('auth substack child\n'), 'a consent line in a substack is the face window')
assert(face('AUTH Include nested\n'), 'an include is followed through another, whatever its case')
assert(face('auth include /srv/pam/abs\n'), 'an include by absolute path is followed as given')
assert(fingerprint('auth include fp\nauth include system-auth\n'), 'a fingerprint line in an included stack is fingerprint')
assert(!face('auth include system-auth\n') && !fingerprint('auth include system-auth\n'), 'Arch\'s system-auth holds neither')
assert(!face('account include child\n'), 'a non-auth include is not part of the auth stack')
// Round 14 (SX-1): the word after include or substack names a stack, even
// one named like a module.
files['/etc/pam.d/pam_fprintd.so'] = files['/etc/pam.d/pam_faceauth.so'] = 'auth required pam_unix.so\n'
for (const how of ['include', 'substack', 'Include', 'SUBSTACK']) {
  assert(!fingerprint('auth ' + how + ' pam_fprintd.so\n'), 'a stack named pam_fprintd.so is not fingerprint (' + how + ')')
  assert(!face('auth ' + how + ' pam_faceauth.so socket=/run/faceauth/sock consent\n'), 'a stack named pam_faceauth.so is not the face window (' + how + ')')
}
assert(fingerprint('auth sufficient pam_fprintd.so\n') && face(consent + '\n'), 'the modules themselves still count')
assert(!face('auth include missing\n'), 'a stack it cannot read adds nothing')
assert(!face(consent + '\nauth include missing\n'), 'a consent line beside a stack it cannot read is not configured (round 10)')
assert(!face('auth include loop\n'), 'an include loop ends')
assert(!face('auth include nul\n'), 'a stack with a NUL byte adds nothing')
assert(!face('auth include odd\n') && !face('auth [include] child\n'), 'a line libpam reads differently adds nothing')
assert(polkit.faceConsentConfiguredFromPamConfig(consent + '\n') && !polkit.faceConsentConfiguredFromPamConfig('auth include child\n'), 'without a reader, only the stack\'s own lines count, as before')
const agent = require('fs').readFileSync(path.join(root, 'shell/plugins/polkit/PolkitAgent.qml'), 'utf8')
assert(/PolkitModel\.pamStackLines\(root\.readPamStack\(top\), root\.readPamStack, root\.pamConfDir, top\)/.test(agent)
  && /readonly property string pamConfDir: "\/etc\/pam\.d"/.test(agent),
  'the agent hands the model a reader for the stacks polkit-1 includes (round 10: one walk per request)')
assert(/id: pamIncludeReader\s+property bool failed: false\s+blockAllReads: true[^}]*onLoadFailed: failed = true/.test(agent)
  && /pamIncludeReader\.failed = false\s+pamIncludeReader\.reload\(\)/.test(agent)
  && /return pamIncludeReader\.loaded && !pamIncludeReader\.failed \? text : null/.test(agent),
  'the reader reads at once and answers null for a stack it cannot read, a FIFO or directory included (round 10)')
JS
pass "the agent follows polkit-1's auth includes and substacks, and counts nothing it cannot read"

# Regression (round 10, Mike's allowlist in the agent): the agent reads a
# stack only when every line of it, and of every stack it includes, fits
# the shell's allowlist (pamLineProblem, the same forms as pam_stack_check).
# Stock Arch stacks (test/shell.d/pam-stack) and FaceAuth's own lines
# read, and the consent line counts in them; anything else, an unreadable
# stack, a loop by any spelling, a nameless include or a stack past
# libpam's 16 counts as not configured, so the password card shows.
run_node_test <<'JS'
const fs = require('fs')
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const stock = name => fs.readFileSync(path.join(root, 'test/shell.d/pam-stack', name), 'utf8')
const consent = 'auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
let files = {}
const reset = () => { files = { '/etc/pam.d/system-auth': stock('system-auth') } }
const read = p => Object.prototype.hasOwnProperty.call(files, p) ? files[p] : null
const lines = text => polkit.pamStackLines(text, read, '/etc/pam.d', '/etc/pam.d/polkit-1')
const face = text => polkit.faceConsentConfiguredFromPamConfig(text, read, '/etc/pam.d', '/etc/pam.d/polkit-1')
const fp = text => polkit.fingerprintConfiguredFromPamConfig(text, read, '/etc/pam.d', '/etc/pam.d/polkit-1')
reset()
assert(!face(stock('polkit-1')) && !fp(stock('polkit-1')), 'the stock polkit-1 holds neither')
assert(face(stock('polkit-1').replace('#%PAM-1.0\n', '#%PAM-1.0\n' + consent + '\n')), 'the consent line setup writes counts in the stock stack')
assert(face(consent + '\nauth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue\nauth       include      system-auth\n'), 'the stack every setup order ends in counts')
assert(fp('auth [success=1\tdefault=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed\nauth sufficient pam_fprintd.so\nauth include system-auth\n'), 'a clamshell gate and a fingerprint line count')
const refused = [
  '[auth] required pam_unix.so', 'auth required [pam_unix.so]', 'auth required pam_unix.so [arg]', 'auth required pam_unix.so arg]',
  'auth [success=ok\\] pam_unix.so', 'auth required pam_exec.so quiet \\', '# a comment \\', 'auth [[success=ok]] pam_unix.so',
  'auth [success=ok pam_unix.so', 'auth success=ok] pam_unix.so', 'auth [success=ok#] pam_unix.so', 'auth required pam_unix.so # note',
  'auth [succes=ok] pam_unix.so', 'auth [SUCCESS=ok] pam_unix.so', 'auth [success=okay] pam_unix.so', 'auth [success=0] pam_unix.so',
  'auth [] pam_unix.so', 'auth [ success=ok] pam_unix.so', 'auth [success=ok  default=bad] pam_unix.so', 'auth required pam_unix.so\r',
  'auth required pam_unix.so\u0000x', 'auth required pam_unix.so\u0001', '@include common-auth', 'auth include', 'auth substack',
  'auth include ./system-auth', 'auth', 'auth required', 'authx required pam_unix.so', 'auth requisitex pam_unix.so'
]
for (const bad of refused) {
  reset()
  assert(!face(consent + '\n' + bad + '\nauth include system-auth\n'), 'a stack with ' + JSON.stringify(bad) + ' is not configured')
  files['/etc/pam.d/child'] = bad + '\n'
  assert(!face(consent + '\nauth include child\n'), 'a stack including one with ' + JSON.stringify(bad) + ' is not configured')
  assert(polkit.pamLineProblem(bad) !== '', 'off the allowlist: ' + JSON.stringify(bad))
}
for (const loop of ['auth include polkit-1', 'auth substack polkit-1', 'AUTH INCLUDE polkit-1', 'auth include /etc/pam.d/polkit-1', 'auth include /etc/pam.d/./polkit-1', 'auth include back', 'account include back', 'auth include missing']) {
  reset()
  files['/etc/pam.d/back'] = 'auth include polkit-1\n'
  assert(!face(consent + '\n' + loop + '\n'), JSON.stringify(loop) + ' is not configured')
}
reset()
for (let i = 1; i <= 16; i++) files['/etc/pam.d/c' + i] = i < 16 ? 'auth include c' + (i + 1) + '\n' : consent + '\n'
assert(face('auth include c2\n'), 'a consent line 16 stacks deep, polkit-1 counted, counts (libpam reads it)')
assert(!face('auth include c1\n'), 'one 17 stacks deep does not (libpam stops at 16): the depth bound matches the shell\'s')
assert(polkit.PAM_INCLUDE_DEPTH === 16, 'the agent\'s depth bound is the shell\'s')
files['/etc/pam.d/wide'] = 'auth include c12\nauth include c2\n'
assert(!face('auth include wide\n'), 'a stack reached again deeper than the bound does not count')
reset()
for (const name of ['system-auth', 'polkit-1', 'sudo']) assert(lines(stock(name)) !== null, 'the stock ' + name + ' reads')
JS
pass "the agent applies the shell's allowlist: stock and FaceAuth stacks count, anything else is not configured"

# Regression (round 10, 9-C-1, 9-X-19): one walk reads each stack once, by
# its path, however many stacks include it, and never more than
# PAM_READ_LIMIT; face and fingerprint come from that one walk. The seats'
# 16-deep chain where every stack both includes and substacks the next
# read 65,535 times before; a stack wider than the bound is not
# configured.
run_node_test <<'JS'
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
const files = {}
for (let i = 2; i <= 16; i++) files['/etc/pam.d/n' + i] = i < 16 ? `auth include n${i + 1}\nauth substack n${i + 1}\n` : consent + '\nauth sufficient pam_fprintd.so\n'
let reads = 0
const read = p => { reads++; return files[p] === undefined ? null : files[p] }
const started = Date.now()
const face = polkit.faceConsentConfiguredFromPamConfig('auth include n2\nauth substack n2\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
assert(face && reads === 15, 'each of the 15 included stacks is read once', 'face=' + face + ' reads=' + reads)
assert(Date.now() - started < 200, 'the walk takes no time to speak of', 'ms=' + (Date.now() - started))
reads = 0
const walk = polkit.pamWalk('auth include n2\nauth substack n2\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
assert(walk.lines !== null && polkit.faceConsentInLines(walk.lines) && polkit.fingerprintInLines(walk.lines), 'the chain reads, and face and fingerprint both come from its one walk')
assert(reads === 15 && walk.reads === 15, 'that one walk reads each stack once', 'reads=' + reads)
// The seat's own input (x-seat-scripts/agent.js): a branch of include and
// substack at every level, no top path.
for (const depth of [4, 8, 12, 16]) {
  let n = 0
  const branch = i => 'auth include n' + i + '\nauth substack n' + i + '\n'
  const seat = p => { n++; const i = Number(p.split('/n').pop()); return i === depth ? 'auth required pam_unix.so\n' : branch(i + 1) }
  polkit.pamWalk(branch(1), seat, '/etc/pam.d')
  assert(n <= polkit.PAM_READ_LIMIT && n <= depth, 'repeated paths ' + depth + ' deep read each stack once', 'reads=' + n)
}
const wide = {}
let top = ''
for (let i = 0; i < 40; i++) { wide['/etc/pam.d/w' + i] = 'auth required pam_unix.so\n'; top += 'auth include w' + i + '\n' }
reads = 0
const wideWalk = polkit.pamWalk(consent + '\n' + top, p => { reads++; return wide[p] === undefined ? null : wide[p] }, '/etc/pam.d', '/etc/pam.d/polkit-1')
assert(wideWalk.lines === null && reads <= polkit.PAM_READ_LIMIT && polkit.PAM_READ_LIMIT === 32, 'a stack wider than the read bound is not configured, and stops reading at the bound', 'reads=' + reads)
JS
pass "one walk per request reads each stack once and at most PAM_READ_LIMIT stacks"

# Regression (round 10, SX-11): the agent reads polkit-1 and every stack it
# includes again on every request, in the request's start handler, before
# anything reads faceConfigured, so a change in an included stack counts
# from the next request on, in both directions. Run on the agent's own
# refreshPamConfig and readPamStack against a reader that serves a stack
# map the test rewrites between requests.
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const agent = fs.readFileSync(path.join(root, 'shell/plugins/polkit/PolkitAgent.qml'), 'utf8')
const fn = name => { const m = agent.match(new RegExp('\\n  function ' + name + '\\([^]*?\\n  }')); assert(m, 'the agent has ' + name); return m[0] }
const started = (agent.match(/onAuthenticationRequestStarted: \{([^]*?)\n      }/) || [])[1]
assert(started && /root\.refreshPamConfig\(\)\s*root\.beginFlow\(\)/.test(started), 'each request refreshes the stack first, then begins its flow')
assert(!/path: "\/etc\/pam\.d\/polkit-1"/.test(agent), 'no FileView keeps polkit-1 between requests')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent\n'
const files = { '/etc/pam.d/polkit-1': 'auth include child\n', '/etc/pam.d/child': 'auth required pam_unix.so\n' }
let reads = 0, reloads = 0
const order = []
const ctx = vm.createContext({
  PolkitModel: polkit,
  pamConfDir: '/etc/pam.d',
  pamIncludeReader: {
    path: '',
    // FileView reads a FIFO as failed yet loaded, with no text.
    reload() { reloads++; if (this.path === '/etc/pam.d/fifo') this.failed = true },
    text() { reads++; return files[this.path] === undefined ? '' : files[this.path] },
    get loaded() { return files[this.path] !== undefined || this.path === '/etc/pam.d/fifo' },
    failed: false
  },
  faceConfigured: false,
  fingerprintConfigured: false,
  beginFlow() { order.push('begin:' + ctx.faceConfigured) },
  tellFaceauth() { order.push('tell:' + ctx.faceConfigured) }
})
ctx.root = ctx
vm.runInContext(fn('readPamStack') + fn('refreshPamConfig'), ctx)
const request = () => { reads = 0; reloads = 0; vm.runInContext(started, ctx) }
request()
assert(!ctx.faceConfigured && reads === 2 && reloads === 2, 'a request reads polkit-1 and its include afresh', 'reads=' + reads + ' reloads=' + reloads)
files['/etc/pam.d/child'] = consent
request()
assert(ctx.faceConfigured && reads === 2, 'the next request sees a consent line added to the included stack')
files['/etc/pam.d/child'] = 'auth required pam_unix.so\n'
request()
assert(!ctx.faceConfigured, 'and sees it go again')
files['/etc/pam.d/child'] = 'auth sufficient pam_fprintd.so\n'
request()
assert(ctx.fingerprintConfigured && !ctx.faceConfigured, 'a fingerprint line in the included stack counts from the next request')
files['/etc/pam.d/polkit-1'] = consent + 'auth include fifo\n'
request()
assert(!ctx.faceConfigured, 'a read FileView reports failed, a FIFO, counts as not configured although it loads')
files['/etc/pam.d/polkit-1'] = consent
request()
assert(ctx.faceConfigured, 'and the next request, without it, counts again: the failure is not kept')
delete files['/etc/pam.d/polkit-1']
request()
assert(!ctx.fingerprintConfigured && !ctx.faceConfigured, 'no polkit-1 at all counts as neither')
assert(order.join(',') === 'begin:false,tell:false,begin:true,tell:true,begin:false,tell:false,begin:false,tell:false,begin:false,tell:false,begin:true,tell:true,begin:false,tell:false', 'beginFlow and tellFaceauth see this request\'s answer', order.join(','))
JS
pass "the agent reads polkit-1 and its includes again on every request, before the flow begins"

# Regression (round 10, SX-11, 9-C-1), offscreen on the agent's own
# readPamStack, refreshPamConfig and reader (polkit/make-fixture.py), with
# its config directory pointed at a scratch one: the real FileView reads
# a stack again at the same path, a change in an included stack counts
# from the next request in both directions, the 16-deep include-and-
# substack chain takes no time, and a FIFO include returns at once as not
# configured.
if command -v quickshell >/dev/null 2>&1; then
  pk_tmp=$(mktemp -d)
  trap 'rm -rf "$proc_dir" "$pk_tmp"' EXIT
  mkdir -p "$pk_tmp/conf" "$pk_tmp/home" "$pk_tmp/rt"
  chmod 700 "$pk_tmp/rt"
  printf 'auth include child\n' >"$pk_tmp/conf/polkit-1"
  printf 'auth required pam_unix.so\n' >"$pk_tmp/conf/child"
  for i in $(seq 2 15); do printf 'auth include n%d\nauth substack n%d\n' $((i + 1)) $((i + 1)) >"$pk_tmp/conf/n$i"; done
  printf 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent\n' >"$pk_tmp/conf/n16"
  mkfifo "$pk_tmp/conf/fifo"
  mkdir "$pk_tmp/conf/dir"
  python3 "$SHELL_TEST_DIR/polkit/make-fixture.py" "$ROOT" "$pk_tmp/cfg" "$pk_tmp/conf" "$SHELL_TEST_DIR/polkit/scenario.qml.in" ||
    fail "the polkit fixture builds from PolkitAgent.qml"
  env -u WAYLAND_DISPLAY -u DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE -u QT_QPA_PLATFORMTHEME \
    HOME="$pk_tmp/home" XDG_RUNTIME_DIR="$pk_tmp/rt" XDG_CONFIG_HOME="$pk_tmp/home/.config" \
    XDG_CACHE_HOME="$pk_tmp/home/.cache" XDG_STATE_HOME="$pk_tmp/home/.local/state" \
    DBUS_SESSION_BUS_ADDRESS="unix:path=$pk_tmp/no-bus" QT_QPA_PLATFORM=offscreen \
    timeout -s KILL 30 quickshell -p "$pk_tmp/cfg" --no-color >"$pk_tmp/log" 2>&1 || true
  results=$(grep -o 'POLKITTEST .*' "$pk_tmp/log" || true)
  printf '%s\n' "$results" | sed 's/^/# /'
  grep -q 'POLKITTEST DONE' <<<"$results" && (( $(grep -c '^POLKITTEST ok' <<<"$results") == 9 )) && ! grep -q 'POLKITTEST FAIL' <<<"$results" ||
    fail "the agent re-reads every stack per request, at once, in a running Quickshell" "$(sed -n '1,60p' "$pk_tmp/log")"
  pass "the agent re-reads every stack per request, at once, in a running Quickshell"
else
  skip "quickshell not installed; skipping the agent's offscreen re-read"
fi

# Regression (round 11, 10-X-20 / SC-6, SX-12, SC-5): the agent reads
# includes only as libpam reads them. A blank line or a whole-line comment
# (`# include optional modules`, `  # Substack for local users`,
# `#auth include gone`), in polkit-1 or in a stack it includes, names no
# stack: the walk opens nothing for it, and face and fingerprint still
# count. An include named with a `..` part or a trailing `/` makes the walk
# not configured: the kernel takes `..` after any link before it, and
# libpam cannot open a name ending in `/`, so the agent, reading by name,
# would read another stack or one libpam never runs. A control word counts
# only in ASCII letters: `substac\u212A` (a Kelvin sign), which libpam
# fails, is off the allowlist, so the stack is not configured.
run_node_test <<'JS'
const fs = require('fs')
const os = require('os')
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const stock = fs.readFileSync(path.join(root, 'test/shell.d/pam-stack/system-auth'), 'utf8')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
const base = consent + '\nauth sufficient pam_fprintd.so\nauth include system-auth\n'
for (const comment of ['# comment', '# include optional modules', '  # Substack for local users', '#auth include gone', '\t# auth substack /dev/zero', '#', '   ']) {
  for (const child of [false, true]) {
    const asked = []
    const read = p => { asked.push(p); return p === '/etc/pam.d/system-auth' ? (child ? comment + '\n' : '') + stock : null }
    const walk = polkit.pamWalk((child ? '' : comment + '\n') + base, read, '/etc/pam.d', '/etc/pam.d/polkit-1')
    const where = (child ? 'system-auth' : 'polkit-1') + ' with ' + JSON.stringify(comment)
    assert(walk.lines !== null && polkit.faceConsentInLines(walk.lines) && polkit.fingerprintInLines(walk.lines), where + ' reads, and face and fingerprint count', JSON.stringify(walk))
    assert(asked.join(',') === '/etc/pam.d/system-auth', where + ' opens only system-auth', asked.join(','))
  }
}
const files = { '/etc/pam.d/lexical': consent + '\n', '/etc/pam.d/system-auth': stock }
const read = p => Object.prototype.hasOwnProperty.call(files, p) ? files[p] : null
for (const name of ['/etc/pam.d/link/../lexical', '/etc/pam.d/../pam.d/lexical', '..', '/etc/pam.d/lexical/', 'lexical/', '/etc/pam.d/./link/../lexical', '/etc/pam.d/lexical/..', '/']) {
  for (const control of ['include', 'substack']) {
    const top = polkit.pamWalk('auth ' + control + ' ' + name + '\nauth include system-auth\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
    assert(top.lines === null, 'an ' + control + ' of ' + JSON.stringify(name) + ' is not configured', JSON.stringify(top))
    files['/etc/pam.d/child'] = 'auth ' + control + ' ' + name + '\n'
    const deep = polkit.pamWalk(consent + '\nauth include child\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
    assert(deep.lines === null && !polkit.faceConsentInLines(deep.lines), 'and so is one in an included stack (' + control + ' ' + JSON.stringify(name) + ')', JSON.stringify(deep))
  }
}
for (const name of ['lexical', '/etc/pam.d/lexical', '/etc/pam.d//lexical']) {
  assert(polkit.faceConsentConfiguredFromPamConfig('auth include ' + name + '\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1'), 'an include of ' + JSON.stringify(name) + ' still reads')
}
// The seat's own case, on real files: link/.. would be outside/ to the
// kernel, whose lexical is pam_deny; the agent answers not configured
// instead of reading pamd/lexical's consent line.
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'polkit-sx12-'))
try {
  const pamd = path.join(scratch, 'pamd'), outside = path.join(scratch, 'outside')
  fs.mkdirSync(pamd); fs.mkdirSync(path.join(outside, 'inner'), { recursive: true })
  fs.writeFileSync(path.join(pamd, 'lexical'), consent + '\n')
  fs.writeFileSync(path.join(outside, 'lexical'), 'auth required pam_deny.so\n')
  fs.symlinkSync(path.join(outside, 'inner'), path.join(pamd, 'link'))
  const literal = path.join(pamd, 'link') + '/../lexical'
  assert(fs.readFileSync(literal, 'utf8') === 'auth required pam_deny.so\n', 'the kernel reads link/../lexical outside the config directory')
  const walk = polkit.pamWalk('auth include ' + literal + '\n', p => { try { return fs.statSync(p).isFile() ? fs.readFileSync(p, 'utf8') : null } catch (e) { return null } }, pamd, path.join(pamd, 'polkit-1'))
  assert(walk.lines === null && !polkit.faceConsentInLines(walk.lines) && walk.reads === 0, 'the agent reads nothing for it and answers not configured', JSON.stringify(walk))
} finally {
  fs.rmSync(scratch, { recursive: true, force: true })
}
const K = '\u212A'
files['/etc/pam.d/facestack'] = consent + '\n'
for (const control of ['substac' + K, 'SUBSTAC' + K, 'requisite' + K, 'inc\u0131ude']) {
  assert(polkit.pamLineProblem('auth ' + control + ' facestack') !== '', JSON.stringify(control) + ' is off the allowlist')
  assert(!polkit.faceConsentConfiguredFromPamConfig('auth ' + control + ' facestack\nauth include system-auth\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1'), 'a stack with ' + JSON.stringify(control) + ' is not configured')
}
assert(polkit.faceConsentConfiguredFromPamConfig('auth SubStack facestack\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1'), 'an ASCII control in any case still counts')
JS
pass "the agent skips comment lines, refuses .. and a trailing / in an include, and counts a control only in ASCII letters"

# Regression (round 12, SX-12): an include with a `.` part anywhere makes
# the walk not configured. After a file the kernel refuses `.` (ENOTDIR),
# so libpam fails the include, while a reading by name drops it and reads
# the file: the agent said face consent was set up for a stack libpam
# fails. A `.` elsewhere is harmless to the kernel, but refused all the
# same, which is simpler and stricter. A leading `//` still reads, as
# libpam and the kernel open it.
run_node_test <<'JS'
const fs = require('fs')
const os = require('os')
const polkit = requireFromRoot('shell/plugins/polkit/PolkitModel.js')
const stock = fs.readFileSync(path.join(root, 'test/shell.d/pam-stack/system-auth'), 'utf8')
const consent = 'auth [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
const files = { '/etc/pam.d/facestack': consent + '\nauth sufficient pam_fprintd.so\n', '/etc/pam.d/system-auth': stock }
const read = p => Object.prototype.hasOwnProperty.call(files, p) ? files[p] : null
for (const name of ['/etc/pam.d/facestack/.', '/etc/pam.d/facestack/./.', '/etc/pam.d/./facestack', '/./etc/pam.d/facestack', '/etc/./pam.d/facestack', '/etc/pam.d/.', '.']) {
  for (const control of ['include', 'substack']) {
    const top = polkit.pamWalk('auth ' + control + ' ' + name + '\nauth include system-auth\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
    assert(top.lines === null && !polkit.faceConsentInLines(top.lines) && !polkit.fingerprintInLines(top.lines), 'an ' + control + ' of ' + JSON.stringify(name) + ' is not configured', JSON.stringify(top))
    files['/etc/pam.d/child'] = 'auth ' + control + ' ' + name + '\n'
    const deep = polkit.pamWalk('auth include child\nauth include system-auth\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1')
    assert(deep.lines === null && !polkit.faceConsentInLines(deep.lines), 'and so is one in an included stack (' + control + ' ' + JSON.stringify(name) + ')', JSON.stringify(deep))
  }
}
for (const name of ['facestack', '/etc/pam.d/facestack', '//etc/pam.d/facestack', '/etc/pam.d//facestack', '/etc/pam.d/.facestack']) {
  files['/etc/pam.d/.facestack'] = files['/etc/pam.d/facestack']
  assert(polkit.faceConsentConfiguredFromPamConfig('auth include ' + name + '\nauth include system-auth\n', read, '/etc/pam.d', '/etc/pam.d/polkit-1'), 'an include of ' + JSON.stringify(name) + ' still reads')
}
// The seats' own case, on real files: the kernel refuses facestack/. and
// facestack/./. (ENOTDIR), and the agent answers not configured, reading
// nothing for it, where it read facestack's consent line before.
const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'polkit-sx12-dot-'))
try {
  const pamd = path.join(scratch, 'pamd')
  fs.mkdirSync(pamd)
  fs.writeFileSync(path.join(pamd, 'facestack'), consent + '\nauth sufficient pam_fprintd.so\n')
  const readReal = p => { try { return fs.statSync(p).isFile() ? fs.readFileSync(p, 'utf8') : null } catch (e) { return null } }
  for (const suffix of ['/.', '/./.']) {
    const name = path.join(pamd, 'facestack') + suffix
    let code = 'opens'
    try { fs.readFileSync(name, 'utf8') } catch (e) { code = e.code }
    assert(code === 'ENOTDIR', 'the kernel refuses ' + JSON.stringify('facestack' + suffix), code)
    const walk = polkit.pamWalk('auth include ' + name + '\nauth required pam_deny.so\n', readReal, pamd, path.join(pamd, 'polkit-1'))
    assert(walk.lines === null && !polkit.faceConsentInLines(walk.lines) && !polkit.fingerprintInLines(walk.lines) && walk.reads === 0, 'the agent reads nothing for ' + JSON.stringify('facestack' + suffix) + ' and answers not configured', JSON.stringify(walk))
  }
  const plain = polkit.pamWalk('auth include ' + path.join(pamd, 'facestack') + '\nauth required pam_deny.so\n', readReal, pamd, path.join(pamd, 'polkit-1'))
  assert(polkit.faceConsentInLines(plain.lines), 'the plain path still reads, and face consent counts', JSON.stringify(plain))
} finally {
  fs.rmSync(scratch, { recursive: true, force: true })
}
JS
pass "the agent refuses a . part anywhere in an include, as libpam fails one after a file, and still reads a leading //"

# r14-polkit-start
run_node_test <<'JS'
const fs = require('fs')
const vm = require('vm')
// Read the private helpers as the shell does, without the CommonJS exports.
const polkit = {}
vm.runInNewContext(fs.readFileSync(path.join(root, 'shell/plugins/polkit/PolkitModel.js'), 'utf8'), polkit)
for (const prefix of ['\u00a0', '\u2000', '\v']) {
  const words = polkit.pamAuthWords('auth sufficient ' + prefix + 'pam_faceauth.so socket=/run/faceauth/sock consent')
  assertEqual(words[0], prefix + 'pam_faceauth.so', 'the module retains character ' + prefix.charCodeAt(0))
  assert(!polkit.pamModuleIs(words[0], 'pam_faceauth.so'), 'the prefixed name is a different module')
}
assertDeepEqual(polkit.pamAuthWords('auth\tsufficient  pam_faceauth.so socket=/run/faceauth/sock consent'),
  ['pam_faceauth.so', 'socket=/run/faceauth/sock', 'consent'], 'spaces and tabs separate PAM fields')
JS
# r14-polkit-end
