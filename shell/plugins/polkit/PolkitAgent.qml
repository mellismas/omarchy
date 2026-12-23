import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Polkit
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "PolkitModel.js" as PolkitModel

Item {
  id: root

  property string fontFamily: Style.font.menuFamily
  // Bound to the central [polkit] section in shell.toml via Commons.Color.qml.
  property color accent: Commons.Color.polkit.accent
  property color background: Commons.Color.polkit.background
  property color foreground: Commons.Color.polkit.text
  property color border: Commons.Color.polkit.border
  property color borderError: Commons.Color.polkit.borderError
  property var borderSpec: Border.surfaceSpec("polkit", errorFlash ? "border-error" : "border", errorFlash ? borderError : border, Math.max(1, Style.space(2)), "border-alpha")
  property color scrim: Commons.Color.polkit.scrim
  readonly property int cornerRadius: Style.cornerRadius
  property int contentMargin: Style.spacing.panelPadding
  property int fieldHeight: Math.max(Style.space(42), Style.spacing.controlHeight)

  // Set immediately on polkit auth success or cancel so the overlay drops its
  // exclusive keyboard focus and pointer grab without waiting for polkitd to
  // finish tearing down the D-Bus flow.
  property bool dismissed: false
  property bool submitted: false
  property bool cancelRevealed: false
  property string currentMessage: ""
  // What a command asked its next prompt to say, as it knows what it's for
  // and pkexec names only the program: one prompt, for that program, within
  // a minute. Taken by the prompt it fits, which keeps it as currentLabel.
  property var expected: null
  property string currentLabel: ""
  // The coding agent a prompt comes from ({ mark, name, light }), whose icon
  // in the agents plugin takes the padlock's place. Looked up per prompt, and
  // the padlock waits for the answer so it doesn't flash before the mark.
  property var currentAgent: null
  property bool requesterPending: false
  property int requestSerial: 0
  readonly property url agentMarkSource: {
    if (!currentAgent) return ""
    var suffix = currentAgent.light && Util.luminance(background) >= 0.5 ? "-light.svg" : ".svg"
    return Qt.resolvedUrl("../agents/assets/" + currentAgent.mark + suffix)
  }
  property string currentPrompt: ""
  property string currentSupplementary: ""
  property bool responseRequired: false
  property bool responseVisible: false
  property bool failed: false
  property bool errorFlash: false
  // pam_fprintd appears in the polkit PAM stack (a sensor is enrolled).
  property bool fingerprintConfigured: false
  // pam_faceauth with consent is in the stack: the face daemon's own window
  // handles the request, and this dialog only appears once PAM wants a password.
  property bool faceConfigured: false
  // Lid shut right now — the reader is physically unreachable, so we fall back
  // to the password even when a sensor is enrolled. Refreshed per request.
  property bool laptopClosed: false
  property int shakeOffset: 0
  // The encrypted drive being asked for (omarchy-drive-unlock), not polkit:
  // the card unlocks it with the password itself, so a wrong one is asked again.
  property string driveDevice: ""
  property string driveLabel: ""
  // Drives waiting their turn, as { device, label }: one card at a time.
  property var driveQueue: []

  // The stack runs fingerprint before face, so with a reader in reach PAM
  // waits on it first, and the face step has begun only once pam_faceauth
  // asks its cookie question. Until then the reader's prompt is the one shown.
  property bool faceAsked: false
  readonly property bool fingerprintPending: fingerprintConfigured && !laptopClosed && !faceAsked
  readonly property bool faceMode: faceConfigured && agentActive && !fingerprintPending && !responseRequired && !submitted && !errorFlash
  // Set when a face refusal is being turned into a cancel: polkit asks for a
  // password in the instant before the cancel lands, and the dialog must not
  // flash for that.
  property bool refusing: false
  readonly property bool dialogVisible: (agentActive && !dismissed && !faceMode && !refusing) || driveDevice !== ""

  onSubmittedChanged: if (submitted) hideCancel()

  PointerMoveGate {
    id: pointerGate
    threshold: 8
  }

  function hideCancel() {
    cancelRevealed = false
    pointerGate.reset()
  }
  // We show one method at a time. Fingerprint owns the dialog while PAM is
  // waiting on the reader (lid open, sensor enrolled); the moment PAM asks for
  // a password — including immediately when the lid is shut and the clamshell
  // gate skips pam_fprintd — we switch to the password field instead.
  readonly property bool fingerprintMode: fingerprintConfigured && !laptopClosed && dialogVisible && !faceMode && !responseRequired && !submitted && !errorFlash
  readonly property int cardHeight: panel.height > 0 ? Math.min(fieldHeight + contentMargin * 2, panel.height - Style.gapsOut * 2) : fieldHeight + contentMargin * 2
  // Password mode is a wide field; fingerprint mode collapses to a square that
  // just frames the centered sensor icon.
  readonly property int cardWidth: fingerprintMode ? cardHeight : Math.min(Style.space(312), Math.max(Style.space(260), panel.width - Style.gapsOut * 2))

  // A pkexec prompt always shows what it runs on a dimmer second line under
  // either the caller's reason or the default authorization heading.
  function authorizationLabel(message) {
    var label = PolkitModel.singleLine(currentLabel)
    if (label !== "") return label
    var text = message ? PolkitModel.authorizationLabel(message, I18n.t, currentAgent ? currentAgent.name : "") : ""
    return text !== "" ? text : I18n.t("polkit.authenticationNeeded")
  }

  // The command a pkexec prompt runs, shown on the second line under the heading.
  readonly property string labelProgram: PolkitModel.singleLine(PolkitModel.promptProgram(currentMessage))

  ShellIpc {
    target: "omarchy.polkit"
    function expect(program: string, label: string): string {
      root.expected = { program: program, label: label, until: Date.now() + 60000 }
      return "ok"
    }
    function unlockDrive(device: string, label: string): string {
      root.queueDrive(device, label)
      return "ok"
    }
  }

  // Where polkit's stack lives, and where a bare include name is looked up.
  readonly property string pamConfDir: "/etc/pam.d"

  // A stack's text, read at once and afresh (a path read before is read
  // again, never served from the last request), or null when it cannot be
  // read. A FIFO or a directory is not a file to FileView: it reports the
  // read as failed but still counts as loaded, with no text, so the failure
  // is what tells it apart from an empty stack. With blockAllReads the
  // failure lands inside reload().
  function readPamStack(path) {
    pamIncludeReader.path = path
    pamIncludeReader.failed = false
    pamIncludeReader.reload()
    var text = pamIncludeReader.text()
    return pamIncludeReader.loaded && !pamIncludeReader.failed ? text : null
  }

  // The stack as Linux-PAM runs it, read again on every request, so a change
  // in polkit-1 or in any stack it includes counts from the next request on:
  // one walk (PolkitModel.pamStackLines) reads polkit-1, then each stack it
  // includes or substacks once, at most PolkitModel.PAM_READ_LIMIT of them
  // and PolkitModel.PAM_INCLUDE_DEPTH deep, and both face and fingerprint
  // are answered from it. A stack off the shell's allowlist, one that cannot
  // be read, a loop, or a stack too deep or too wide counts as neither: the
  // agent's own password card shows, and no cookie goes to the face daemon
  // on a guess.
  function refreshPamConfig() {
    var top = root.pamConfDir + "/polkit-1"
    var lines = PolkitModel.pamStackLines(root.readPamStack(top), root.readPamStack, root.pamConfDir, top)
    fingerprintConfigured = PolkitModel.fingerprintInLines(lines)
    faceConfigured = PolkitModel.faceConsentInLines(lines)
  }

  function refreshLidState() {
    if (!laptopClosedProc.running) laptopClosedProc.running = true
  }

  function clearRequester() {
    currentAgent = null
    requesterPending = false
    requesterTimeout.stop()
    // A lookup still running is for a prompt that's gone, not for what comes
    // next, a drive's card included.
    requestSerial++
  }

  function resetSnapshot() {
    currentMessage = ""
    currentLabel = ""
    clearRequester()
    currentPrompt = ""
    currentSupplementary = ""
    responseRequired = false
    responseVisible = false
    failed = false
    errorFlash = false
    submitted = false
    hideCancel()
    passwordInput.text = ""
  }

  function syncFromFlow() {
    var flow = polkitAgent ? polkitAgent.flow : null
    if (!flow) return

    // pam_faceauth asks, through polkit's own helper, for the cookie of the
    // request it serves, so the face card names this request and no other.
    // Answered at once with the question's challenge and never shown, even
    // when it carries no challenge; with face not configured the agent
    // never said it answers, so no cookie is given.
    if (flow.isResponseRequired && PolkitModel.isFaceauthCookiePrompt(flow.inputPrompt)) {
      faceAsked = root.faceConfigured
      flow.submit(PolkitModel.faceauthCookieAnswer(flow.inputPrompt, root.faceConfigured ? flow.cookie : ""))
      return
    }

    currentMessage = String(flow.message || "")
    currentPrompt = String(flow.inputPrompt || "")
    currentSupplementary = String(flow.supplementaryMessage || "")
    responseRequired = !!flow.isResponseRequired
    responseVisible = !!flow.responseVisible
    failed = !!flow.failed

    if (responseRequired) submitted = false
  }

  property bool detailsWarned: false

  // The face daemon's consent window names the request; polkit's helper
  // carries nothing about it, so the agent, which heard the action and the
  // message from polkitd, tells the daemon as the request starts. It must
  // do so over its own connection, not through a child process: the daemon
  // serves a context only to a request whose helper systemd says was
  // connected by the very process that sent it, so a description planted
  // by some other process of the user's never labels a request.
  function tellFaceauth() {
    var flow = polkitAgent ? polkitAgent.flow : null
    if (!flow) { console.log("omarchy polkit: no flow to tell faceauth about"); return }
    if (!faceConfigured) { console.log("omarchy polkit: face not configured, not telling faceauth"); return }
    console.log("omarchy polkit: telling faceauth about " + flow.actionId)
    // Said once per shell, not per request: a stock Quickshell without the
    // details property works, just with the requester unverified on the card.
    if (flow.details === undefined && !root.detailsWarned) {
      root.detailsWarned = true
      console.warn("omarchy polkit: this Quickshell does not expose polkit request details; the face card will show the requester unverified")
    }
    // polkitd attaches the pid of the process that asked it (from that
    // process's D-Bus credentials) and of the process the authorization is
    // for. A Quickshell that exposes the request's details passes them on;
    // the daemon reads the requester from /proc itself and shows it as
    // verified. Without them the card shows polkit's text, unverified.
    var details = flow.details || {}
    var context = {
      user: String(Quickshell.env("USER") || ""),
      context_action: String(flow.actionId || ""),
      context_message: String(flow.message || ""),
      context_cookie: String(flow.cookie || ""),
      // pam_faceauth may ask for that cookie through polkit's helper
      // (syncFromFlow answers it), which ties this context to the request.
      // Named by the prompt's own text, so the daemon asks only a shell that
      // answers exactly that prompt.
      context_cookie_prompt: PolkitModel.FACEAUTH_COOKIE_PROMPT
    }
    var callerPid = parseInt(String(details["polkit.caller-pid"] || ""), 10)
    var subjectPid = parseInt(String(details["polkit.subject-pid"] || ""), 10)
    if (callerPid > 0) context.context_caller_pid = callerPid
    if (subjectPid > 0) context.context_subject_pid = subjectPid
    contextSocket.pending = JSON.stringify(context) + "\n"
    contextSocket.connected = false
    contextSocket.connected = true
  }

  Socket {
    id: contextSocket
    path: "/run/faceauth/sock"
    property string pending: ""
    onConnectionStateChanged: {
      if (!connected || pending.length === 0) return
      write(pending)
      flush()
      pending = ""
    }
    parser: SplitParser {
      onRead: line => { console.log("omarchy polkit: faceauth answered " + line); contextSocket.connected = false }
    }
    onError: error => console.log("omarchy polkit: faceauth socket error " + error)
  }

  function queueDrive(device, label) {
    if (device === driveDevice || driveQueue.some(function(d) { return d.device === device })) return
    driveQueue = driveQueue.concat([{ device: device, label: label }])
    nextDrive()
  }

  function nextDrive() {
    if (driveDevice !== "" || (agentActive && !dismissed) || driveQueue.length === 0) return
    var next = driveQueue[0]
    driveQueue = driveQueue.slice(1)
    beginDrive(next.device, next.label)
  }

  function beginDrive(device, label) {
    resetSnapshot()
    driveDevice = device
    driveLabel = label
    currentLabel = I18n.t("polkit.unlockDrive").replace("%1", label)
    responseRequired = true
    Qt.callLater(refocus)
  }

  function driveChecked(device, exitCode, error) {
    if (exitCode === 0) driveQueue = driveQueue.filter(function(d) { return d.device !== device })
    // An answer for a drive no longer asked for (cancelled, or set aside for polkit).
    if (device !== driveDevice) return
    if (exitCode !== 0 && /Incorrect passphrase|No passphrase/.test(error)) {
      triggerFailureFeedback()
      return
    }
    if (exitCode !== 0) console.warn("omarchy drive unlock failed: " + error.trim())
    driveDevice = ""
    resetSnapshot()
    nextDrive()
  }

  function beginFlow() {
    // Polkit's own request takes the card; a drive being asked for waits first in line.
    if (driveDevice !== "") {
      driveQueue = [{ device: driveDevice, label: driveLabel }].concat(driveQueue)
      driveDevice = ""
    }
    // A new request starts fresh even if the previous flow is still tearing down.
    dismissed = false
    refusing = false
    faceAsked = false
    submitted = false
    // A failure still flashing from the request before is not this one's.
    errorTimer.stop()
    errorFlash = false
    hideCancel()
    passwordInput.text = ""
    refreshLidState()
    syncFromFlow()
    // Each request takes the label it was expected with, or none, so one
    // arriving while the last dialog closes doesn't keep the last label. It is
    // taken here and not in syncFromFlow, which runs first: Quickshell sets the
    // flow, and with it isActive, before it says the request started.
    currentLabel = PolkitModel.expectedLabel(currentMessage, expected, Date.now())
    if (currentLabel !== "") expected = null
    findRequester()
    Qt.callLater(refocus)
  }

  // Only a pkexec prompt names the command line its process can be found by.
  // A lookup that hangs gives the padlock back after a second.
  function findRequester() {
    clearRequester()
    requesterPending = PolkitModel.promptProgram(currentMessage) !== ""
    if (!requesterPending) return
    requesterTimeout.restart()
    lookUpRequester()
  }

  // One lookup runs at a time: a prompt that starts while the last one's
  // still runs gets its own when that ends.
  function lookUpRequester() {
    if (requesterProc.running) return
    requesterProc.forSerial = requestSerial
    requesterProc.command = ["python3", Quickshell.env("OMARCHY_PATH") + "/shell/plugins/polkit/requester.py", PolkitModel.promptProgram(currentMessage)]
    requesterProc.running = true
  }

  function dismissPolkit() {
    dismissed = true
    // A queued drive may already have taken the card if cancelRequest() ran first.
    if (driveDevice === "") {
      resetSnapshot()
      nextDrive()
    }
  }

  function refocus() {
    if (!dialogVisible) return
    // In fingerprint mode there is no field to type into — park focus on the
    // key catcher so Escape still cancels; otherwise focus the password field.
    if (fingerprintMode) keyCatcher.forceActiveFocus()
    else passwordInput.forceActiveFocus()
  }

  function submitResponse() {
    if (driveDevice !== "") {
      if (submitted) return
      submitted = true
      errorFlash = false
      driveUnlock.secret = passwordInput.text
      driveUnlock.device = driveDevice
      driveUnlock.command = ["udisksctl", "unlock", "--no-user-interaction", "--block-device", driveDevice, "--key-file", "/dev/stdin"]
      driveUnlock.stdinEnabled = true
      driveUnlock.running = true
      passwordInput.text = ""
      keyCatcher.forceActiveFocus()
      return
    }
    var flow = polkitAgent ? polkitAgent.flow : null
    if (!flow || !flow.isResponseRequired) return
    submitted = true
    errorFlash = false
    flow.submit(passwordInput.text)
    passwordInput.text = ""
    keyCatcher.forceActiveFocus()
  }

  function cancelRequest() {
    var flow = polkitAgent ? polkitAgent.flow : null
    var hadDrive = driveDevice !== ""
    driveDevice = ""
    if (!hadDrive && agentActive) dismissed = true
    resetSnapshot()
    if (!hadDrive && flow) flow.cancelAuthenticationRequest()
    nextDrive()
  }

  // The deferred cancel of a face refusal ends the flow that was refused and
  // nothing else: a new request, or a drive that took the card while the
  // refused flow ended on its own, is not this refusal's to cancel.
  function cancelRefusal(flow) {
    if (!refusing || driveDevice !== "" || !polkitAgent || polkitAgent.flow !== flow) return
    cancelRequest()
  }

  function triggerFailureFeedback() {
    submitted = false
    errorFlash = true
    passwordInput.text = ""
    errorTimer.restart()
    shakeAnimation.restart()
    Qt.callLater(refocus)
  }

  Timer {
    id: errorTimer
    interval: 1200
    repeat: false
    onTriggered: root.errorFlash = false
  }

  SequentialAnimation {
    id: shakeAnimation
    NumberAnimation { target: root; property: "shakeOffset"; to: -8; duration: Style.duration(35); easing.type: Easing.OutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 8; duration: Style.duration(50); easing.type: Easing.InOutQuad }
    NumberAnimation { target: root; property: "shakeOffset"; to: 0; duration: Style.duration(55); easing.type: Easing.OutQuad }
  }
  // Reads polkit-1 and the stacks it includes, at once, one at a time.
  FileView {
    id: pamIncludeReader
    property bool failed: false
    blockAllReads: true
    printErrors: false
    onLoadFailed: failed = true
  }

  Process {
    id: requesterProc
    property int forSerial: 0
    stdout: StdioCollector { id: requesterOut; waitForEnd: true }
    onExited: {
      if (forSerial === root.requestSerial) {
        requesterTimeout.stop()
        // Kept while the request stands, even with the card hidden for the
        // face window, so a fall back to the password still names the agent.
        if (root.agentActive && !root.dismissed) root.currentAgent = PolkitModel.parseRequester(requesterOut.text)
        root.requesterPending = false
      } else if (root.requesterPending) {
        Qt.callLater(root.lookUpRequester)
      }
    }
  }

  Timer {
    id: requesterTimeout
    interval: 1000
    repeat: false
    onTriggered: {
      root.requestSerial++
      root.requesterPending = false
    }
  }

  Process {
    id: laptopClosedProc
    command: ["bash", "-c", "omarchy-hw-laptop-closed && echo closed || echo open"]
    stdout: StdioCollector { id: laptopClosedOut; waitForEnd: true }
    onExited: root.laptopClosed = String(laptopClosedOut.text || "").trim() === "closed"
  }

  // The password goes over stdin, never argv, and closing stdin ends it.
  Process {
    id: driveUnlock
    property string secret: ""
    property string device: ""
    stderr: StdioCollector { id: driveUnlockError; waitForEnd: true }
    onStarted: {
      write(secret)
      secret = ""
      stdinEnabled = false
    }
    onExited: function(exitCode) { root.driveChecked(device, exitCode, String(driveUnlockError.text || "")) }
  }

  // The agent lives in a Loader so it can be made again: Quickshell asks
  // polkit for the agent slot once, when the object is created, and never
  // again. A shell relaunched by its crash handler asks while the crashed
  // instance is still being dumped and still holds the slot, loses, and
  // from then on every pkexec fails for want of an agent. So while the
  // agent is not registered, make a fresh one every few seconds.
  readonly property var polkitAgent: agentLoader.item
  readonly property bool agentActive: !!polkitAgent && polkitAgent.isActive
  readonly property bool agentRegistered: !!polkitAgent && polkitAgent.isRegistered

  Loader {
    id: agentLoader
    active: true
    sourceComponent: PolkitAgent {
      path: "/org/omarchy/PolkitAgent"

      onAuthenticationRequestStarted: {
        root.refreshPamConfig()
        root.beginFlow()
        root.tellFaceauth()
      }
      onIsActiveChanged: {
        if (isActive) root.syncFromFlow()
        else {
          root.dismissed = false
          root.refusing = false
          if (root.driveDevice === "") {
            root.resetSnapshot()
            root.nextDrive()
          }
        }
      }
      onIsRegisteredChanged: {
        if (isRegistered) console.log("omarchy polkit agent registered")
        else console.warn("omarchy polkit agent is not registered; another agent may be running, retrying")
      }
    }
  }

  // The old agent is only deleted once control returns to the event loop, and
  // while it lives it holds Quickshell's one agent slot, so an agent made in
  // the same handler never registers. The new one is made on the next turn,
  // after the old one is gone.
  Timer {
    id: registerRetry
    interval: 3000
    repeat: true
    running: !root.agentRegistered && !root.agentActive
    onTriggered: {
      if (root.agentRegistered) return
      agentLoader.active = false
      Qt.callLater(root.reloadAgent)
    }
  }

  function reloadAgent() {
    agentLoader.active = true
  }

  Connections {
    target: polkitAgent ? polkitAgent.flow : null

    function onIsResponseRequiredChanged() {
      root.syncFromFlow()
      if (!polkitAgent || !polkitAgent.flow || !polkitAgent.flow.isResponseRequired) passwordInput.text = ""
      Qt.callLater(root.refocus)
    }

    function onInputPromptChanged() { root.syncFromFlow() }
    function onResponseVisibleChanged() { root.syncFromFlow() }
    function onSupplementaryMessageChanged() { root.syncFromFlow() }
    function onFailedChanged() { root.syncFromFlow() }

    function onAuthenticationFailed() {
      // In face mode a failure with no password submitted from here can only
      // be the face window's refusal (a head shake, a dismissal): the answer
      // is no. Polkit would start the helper again and ask forever, so the
      // agent cancels the request instead, exactly as Escape does. Deferred:
      // the flow restarts its session right after this signal, and the cancel
      // has to land on that session for the request to end.
      if (root.faceConfigured && !root.submitted) {
        console.log("omarchy polkit: face consent refused, cancelling the request")
        root.refusing = true
        var refused = root.polkitAgent.flow
        Qt.callLater(function() { root.cancelRefusal(refused) })
        return
      }
      // PAM starts the stack over, the reader first.
      root.faceAsked = false
      root.syncFromFlow()
      root.triggerFailureFeedback()
    }

    function onAuthenticationSucceeded() {
      root.dismissPolkit()
    }

    function onAuthenticationRequestCancelled() {
      root.dismissPolkit()
    }
  }

  PanelWindow {
    id: panel
    // Right-to-left languages read this window mirrored.
    Binding { target: panel.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
    Binding { target: panel.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

    visible: root.dialogVisible
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-polkit"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    HoverHandler {
      onPointChanged: {
        if (hovered && !root.cancelRevealed && pointerGate.moved(panel.contentItem, point.position)) {
          root.cancelRevealed = true
        }
      }
    }

    Rectangle {
      anchors.fill: parent
      color: root.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: {
        root.cancelRevealed = true
        root.refocus()
      }
    }

    BorderSurface {
      id: card
      width: root.cardWidth
      height: root.cardHeight
      radius: root.cornerRadius
      anchors.centerIn: parent
      anchors.horizontalCenterOffset: root.shakeOffset
      color: root.background
      borderSpec: root.borderSpec
      padding: root.contentMargin

      MouseArea { anchors.fill: parent; onClicked: root.refocus() }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.priority: Keys.BeforeItem
        Keys.onPressed: function(event) {
          if (event.key === Qt.Key_Escape) {
            root.cancelRequest()
            event.accepted = true
          } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
            if (root.responseRequired) root.submitResponse()
            event.accepted = true
          }
        }
      }

      // Fingerprint mode shows just the sensor icon, centered and alone \u2014 no
      // padlock, no field, no prompt text.
      OpticalGlyph {
        anchors.centerIn: parent
        width: Math.round(root.fieldHeight * 0.7)
        height: width
        visible: root.fingerprintMode
        text: "\udb80\ude37"
        fontFamily: root.fontFamily
        fontSize: Math.round(root.fieldHeight * 0.7)
        color: root.errorFlash ? Commons.Color.polkit.textError : root.accent
      }

      Row {
        id: cardRow
        visible: !root.fingerprintMode
        anchors.fill: parent
        anchors.topMargin: card.contentTopInset
        anchors.rightMargin: card.contentRightInset
        anchors.bottomMargin: card.contentBottomInset
        anchors.leftMargin: card.contentLeftInset
        spacing: Style.space(14)

        Item {
          width: Style.space(26)
          height: root.fieldHeight

          Image {
            id: agentMark
            anchors.centerIn: parent
            width: Style.font.iconLarge
            height: width
            source: root.agentMarkSource
            sourceSize.width: width * 2
            sourceSize.height: height * 2
            fillMode: Image.PreserveAspectFit
            visible: status === Image.Ready
          }

          Text {
            anchors.fill: parent
            visible: !agentMark.visible && !root.requesterPending
            text: "\uf023"
            color: root.errorFlash ? Commons.Color.polkit.textError : root.accent
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            horizontalAlignment: Text.AlignHCenter
            verticalAlignment: Text.AlignVCenter
          }
        }

        Item {
          width: parent.width - Style.space(40)
          height: root.fieldHeight

          TextInput {
            id: passwordInput
            anchors.fill: parent
            verticalAlignment: TextInput.AlignVCenter
            activeFocusOnPress: true
            selectByMouse: true
            clip: true
            selectionColor: Util.alpha(root.accent, 0.45)
            selectedTextColor: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            echoMode: root.responseVisible ? TextInput.Normal : TextInput.Password
            passwordCharacter: "\u2022"
            color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
            cursorVisible: activeFocus && !root.submitted && !root.errorFlash
            readOnly: root.submitted || root.errorFlash
            enabled: root.dialogVisible
            onAccepted: root.submitResponse()
            onTextEdited: root.hideCancel()
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) {
                root.cancelRequest()
                event.accepted = true
              }
            }

            HoverHandler {
              enabled: !passwordInput.readOnly
              cursorShape: Qt.IBeamCursor
            }
          }

          Text {
            textFormat: Text.PlainText
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: root.errorFlash ? I18n.t("polkit.wrong") : (root.submitted ? I18n.t("polkit.checking") : I18n.t("polkit.enterPassword"))
            color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
            opacity: root.errorFlash ? 1 : 0.36
            font.family: root.fontFamily
            font.pixelSize: Style.font.iconLarge
            elide: Text.ElideRight
            visible: passwordInput.text.length === 0
          }

          Rectangle {
            width: Math.max(1, Style.space(2))
            height: Style.space(24)
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            color: root.errorFlash ? Commons.Color.polkit.textError : root.foreground
            visible: passwordInput.visible && passwordInput.activeFocus && passwordInput.text.length === 0 && !root.submitted && !root.errorFlash
          }
        }
      }
    }

    Rectangle {
      // Waits for the agent with the mark when its line names it, unless a
      // label is already known.
      visible: !root.requesterPending || PolkitModel.singleLine(root.currentLabel) !== ""
      // Measured apart from the lines, whose width follows this one.
      width: {
        var labelWidth = Math.max(labelMetrics.advanceWidth, labelMetrics.boundingRect.width)
        var programWidth = root.labelProgram !== "" ? Math.max(programMetrics.advanceWidth, programMetrics.boundingRect.width) : 0
        var naturalWidth = Math.ceil(Math.max(labelWidth, programWidth)) + Style.space(24)
        return panel.width > 0 ? Math.min(naturalWidth, Math.max(0, panel.width - Style.gapsOut * 2)) : naturalWidth
      }
      height: Math.max(Style.space(28), justificationLines.implicitHeight + Style.space(root.labelProgram !== "" ? 16 : 10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.bottom: card.top
      anchors.bottomMargin: Style.space(10)
      radius: root.cornerRadius
      color: root.background
      clip: true

      TextMetrics { id: labelMetrics; font: justificationText.font; text: justificationText.text }
      TextMetrics { id: programMetrics; font: programText.font; text: programText.text }

      Column {
        id: justificationLines
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        anchors.leftMargin: Style.space(12)
        anchors.rightMargin: Style.space(12)
        spacing: Style.space(3)

        Text {
          id: justificationText
          textFormat: Text.PlainText
          width: parent.width
          maximumLineCount: 1
          text: root.authorizationLabel(root.currentMessage)
          color: root.foreground
          font.family: root.fontFamily
          font.pixelSize: root.labelProgram !== "" ? Style.font.body : Style.font.bodySmall
          horizontalAlignment: Text.AlignHCenter
          elide: root.labelProgram !== "" ? Text.ElideRight : Text.ElideMiddle
        }

        Text {
          id: programText
          textFormat: Text.PlainText
          width: parent.width
          maximumLineCount: 1
          visible: text !== ""
          text: root.labelProgram
          color: root.foreground
          opacity: 0.6
          font.family: root.fontFamily
          font.pixelSize: Style.font.bodySmall
          horizontalAlignment: Text.AlignHCenter
          elide: Text.ElideMiddle
        }
      }
    }

    Rectangle {
      id: cancelPill
      property real shown: root.cancelRevealed ? 1 : 0
      Behavior on shown {
        id: cancelShowing
        enabled: root.dialogVisible
        NumberAnimation {
          duration: Style.duration(cancelShowing.targetValue > 0 ? 180 : 120)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }
      visible: shown > 0
      opacity: shown
      width: Math.ceil(cancelText.implicitWidth) + Style.space(24)
      height: Math.max(Style.space(28), Math.ceil(cancelText.implicitHeight) + Style.space(10))
      anchors.horizontalCenter: card.horizontalCenter
      anchors.top: card.bottom
      anchors.topMargin: Style.space(10)
      radius: root.cornerRadius
      color: cancelMouse.containsMouse ? Qt.tint(root.background, Style.hoverFillFor(root.foreground, root.accent)) : root.background
      transform: Translate { y: -Style.space(4) * (1 - cancelPill.shown) }

      Behavior on color { ColorAnimation { duration: Style.duration(120); easing.type: Easing.InOutQuad } }

      Text {
        id: cancelText
        textFormat: Text.PlainText
        anchors.centerIn: parent
        text: I18n.t("common.cancel")
        color: root.foreground
        opacity: cancelMouse.containsMouse ? 1.0 : 0.72
        font.family: root.fontFamily
        font.pixelSize: Style.font.bodySmall
        Behavior on opacity { NumberAnimation { duration: Style.duration(120); easing.type: Easing.InOutQuad } }
      }

      MouseArea {
        id: cancelMouse
        anchors.fill: parent
        enabled: root.cancelRevealed
        hoverEnabled: true
        cursorShape: Qt.PointingHandCursor
        onClicked: root.cancelRequest()
      }
    }
  }
}
