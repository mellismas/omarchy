import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Services.Pam
import Quickshell.Services.UPower
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import "FingerprintModel.js" as FingerprintModel
import "LockFaceModel.js" as LockFaceModel

Item {
  id: root

  property var shell: null
  property var publishSessionLocked: null
  property string omarchyPath: ""

  readonly property string home: Quickshell.env("HOME")
  readonly property string stateHome: home + "/.local/state"
  readonly property string userName: Quickshell.env("USER") || Quickshell.env("LOGNAME")
  readonly property string currentBackgroundLink: stateHome + "/omarchy/current/background"

  property bool lockRequested: false
  property bool pendingSessionLock: false
  property bool authenticatingPassword: false
  property bool fingerprintAuthenticating: false
  property bool faceAuthenticating: false
  property bool passwordPamConfigured: false
  property bool fingerprintConfigured: false
  property int fingerprintUnreachedStreak: 0
  property bool fingerprintAttemptReachedDevice: false
  property bool fingerprintAttemptFastError: false
  property double fingerprintAttemptPromptedAtMs: 0
  property double fingerprintLastNudgeMs: 0
  property double fingerprintLastSettleMs: 0
  property double fingerprintResumedAtMs: 0
  property int fingerprintProbeStreak: 0
  // While the lock has the displays off no new attempt starts, so the reader
  // isn't held awake all night; any wake starts it again.
  property bool fingerprintPaused: false
  // The sleep watch is stopped while paused, so a sleep seen after the
  // pre-suspend lock request is marked here instead.
  property bool fingerprintSleptWhilePaused: false
  // When the armed retry is due, so time spent blank counts toward it.
  property double fingerprintRetryDueMs: 0
  // The backoff the armed retry was set to; a wake shortens the timer to the
  // remaining wait, so the input guard reads the tier from here instead.
  property int fingerprintRetryBackoffMs: 0
  // Outputs the lock last saw, so only a display arriving counts as a wake.
  property int knownScreenCount: 0
  property bool faceConfigured: false
  property bool fido2Configured: false
  // The face daemon runs the key lane for this user (its key_lane answer,
  // asked without the camera): with the daemon down from the start of the
  // lock or the lane withheld, no lane and no hint, whatever the PAM file
  // says. Once offered, the lane stays for the whole lock: only the
  // daemon's own "not available" withdraws it.
  property bool keyUnlockAvailable: false
  // faceauth is not running: `faceauth key-lane` found no daemon (its
  // socket missing, or nothing listening on it). Face and key are hidden
  // and the lock says to use the password, until the next well-formed
  // answer. A busy or unreadable answer changes nothing.
  property bool faceauthDown: false
  readonly property bool fido2Available: fido2Configured && keyUnlockAvailable && !faceauthDown
  property bool fido2Authenticating: false
  property bool previewVisible: false
  property string enteredPassword: ""
  property string pendingPassword: ""
  property string failureMessage: ""
  property int failedAttempts: 0
  property string backgroundPath: ""
  property string videoPosterPath: ""
  property int backgroundVersion: 0
  // The wallpaper file's mtime and size. The lock caches its wallpaper by
  // version, so a file overwritten in place must bump the version too.
  property string backgroundSignature: ""
  property string lastEvent: "init"
  property string lastEventAt: ""
  // What the lock last asked the panels to do. The face and key lanes park
  // while it is dark: nobody is in front of a blank panel to scan.
  property bool displaysBlank: false
  readonly property bool videoBackground: Util.isVideoPath(backgroundPath)
  property bool strandedLock: false
  property bool strandedLockResolved: false

  // How long the panel stays lit after a lock. A lock the presence watch took
  // keeps it lit for ten minutes: the owner may be a few feet away and wants
  // to see the screen waiting for them.
  readonly property int blankDelayDefaultMs: 5000
  readonly property int blankDelayPresenceMs: 600000
  property int blankDelayMs: 5000
  // A lock gets one presence-lit window. The daemon asks for it once, when
  // the owner walks away; every later `lockPresence` on the same lock keeps
  // the ordinary blank timer, so no process of this uid can hold the panel
  // lit (and the face scan, camera and illuminator with it) by repeating the
  // call. Cleared when the lock ends.
  property bool presenceLitUsed: false
  // The face cascade (LockFaceModel.js): a short probe on a cadence, dark
  // panel or lit, and a full scan only for a face near enough to judge,
  // likely the owner's and turned to the screen. The daemon sends its cadence table with each probe
  // reply; the power state picks the entry, read the way the lock wallpaper
  // reads it for power saving.
  property var faceCadence: LockFaceModel.defaultCadence()
  readonly property var batteryService: shell && shell.services ? shell.firstPartyServiceFor("omarchy.battery") : null
  readonly property string powerProfile: batteryService ? batteryService.activePowerProfile : ""
  readonly property real faceProbeSeconds: LockFaceModel.cadenceSeconds(faceCadence, UPower.onBattery, powerProfile)
  readonly property string faceState: !faceConfigured ? "" : (faceAuthenticating ? "scanning" : (displaysBlank ? "probing" : "idle"))
  readonly property bool locked: lockRequested || sessionLock.locked || sessionLock.secure
  readonly property bool sessionLocked: locked || strandedLock
  function syncSessionLocked() {
    if (typeof publishSessionLocked === "function") publishSessionLocked(currentlyLocked() || strandedLock)
  }
  onSessionLockedChanged: syncSessionLocked()
  onLockRequestedChanged: syncSessionLocked()
  onPublishSessionLockedChanged: syncSessionLocked()

  // Decisions read the lock state afresh. A property binding that missed a change
  // notification once reported locked after an unlock, and a lock request before
  // suspend then took that for done and never locked the session.
  function currentlyLocked() {
    return lockRequested || sessionLock.locked || sessionLock.secure
  }
  readonly property bool authenticating: authenticatingPassword || fingerprintAuthenticating || faceAuthenticating
  // A prompt clears the unavailable notice before the attempt finishes.
  readonly property bool fingerprintUnavailable: FingerprintModel.isUnavailable(fingerprintProbeStreak) || (fingerprintConfigured && (!fingerprintAttemptReachedDevice || fingerprintAttemptFastError) && FingerprintModel.isUnavailable(fingerprintUnreachedStreak))

  function realScreenCount() {
    var screens = Quickshell.screens || []
    var count = 0

    for (var i = 0; i < screens.length; i++) {
      var screen = screens[i]
      if (screen && screen.name && screen.width > 0 && screen.height > 0) count += 1
    }

    return count
  }

  function hasRealScreen() {
    return realScreenCount() > 0
  }

  function queueSessionLock() {
    pendingSessionLock = true
    if (!sessionLockStabilizeTimer.running) logEvent("lock-pending: screen-stabilizing")
    sessionLockStabilizeTimer.restart()
    if (!pendingSessionLockTimer.running) pendingSessionLockTimer.start()
  }

  function requestSessionLock() {
    if (!lockRequested || sessionLock.locked || sessionLock.secure) return
    if (sessionLockStabilizeTimer.running) return

    if (!hasRealScreen()) {
      if (!pendingSessionLock || lastEvent !== "lock-pending: no-real-screen") logEvent("lock-pending: no-real-screen")
      pendingSessionLock = true
      if (!pendingSessionLockTimer.running) pendingSessionLockTimer.start()
      return
    }

    pendingSessionLock = false
    pendingSessionLockTimer.stop()
    sessionLock.locked = true
  }

  // ext-session-lock outlives its client, and a restart carries no lock over, so
  // a session locked this early may be an orphan behind Hyprland's failsafe. It
  // may also be another shell's live lock, which Hyprland would let this one
  // take over and then strand on exit, so the helper answers undetermined while
  // another locker runs. Outputs are often still absent here, so ask until the
  // answer means something.
  function checkStrandedLock() {
    if (strandedLockResolved || strandedLockCheckProc.running) return

    // A lock this shell took is nobody's orphan.
    if (currentlyLocked()) {
      strandedLockResolved = true
      return
    }

    strandedLockCheckProc.running = true
  }

  function recoverStrandedLock() {
    if (!strandedLock || currentlyLocked() || !passwordPamConfigured) return

    strandedLock = false
    logEvent("lock-stranded: recovering")
    beginLock()
  }

  function refreshBackground() {
    if (!readlinkProc.running) readlinkProc.running = true
  }

  function refreshPoster() {
    if (!root.videoBackground) {
      root.videoPosterPath = ""
      return
    }
    if (posterProc.running) return
    posterProc.sourcePath = root.backgroundPath
    posterProc.running = true
  }

  function refreshFingerprintStatus() {
    if (!fingerprintCheckProc.running) fingerprintCheckProc.running = true
  }

  // Only definitive enrollment results may disable authentication.
  function applyFingerprintProbe(text) {
    var status = FingerprintModel.classifyProbe(text)
    if (status === "unknown") {
      if (fingerprintConfigured) return
      fingerprintProbeStreak += 1
      if (lockRequested) {
        fingerprintRecheckTimer.interval = FingerprintModel.retryDelayMs(fingerprintProbeStreak)
        fingerprintRecheckTimer.restart()
      }
      return
    }
    fingerprintProbeStreak = 0
    fingerprintRecheckTimer.stop()
    fingerprintConfigured = status === "yes"
    if (lockRequested && fingerprintConfigured) {
      // A pending retry already owns the next attempt.
      if (!fingerprintRetryTimer.running) startFingerprint()
    } else if (!fingerprintConfigured) {
      // abort() delivers no completion signal, so close the attempt here
      // too; settle returns before arming a retry while unconfigured.
      if (fingerprintPam.active) fingerprintPam.abort()
      settleFingerprintAttempt()
      fingerprintRetryTimer.stop()
    }
  }

  function logEvent(event) {
    lastEvent = event
    lastEventAt = new Date().toISOString()
    console.log("omarchy lock " + lastEventAt + " " + event)
  }

  // The face lane logs to the console only. `lastEvent` is read back by the
  // `lock status` IPC, which answers any process of this uid, and a probe
  // verdict there ("attentive, waking", "present but not attentive") would
  // tell such a process whether the owner is at the machine and looking at
  // it while it is locked. The coarse `authenticating` flag is all it gets.
  function logFaceEvent(event) {
    console.log("omarchy lock " + new Date().toISOString() + " " + event)
  }

  function resetAuthenticationState() {
    enteredPassword = ""
    pendingPassword = ""
    failureMessage = ""
    failedAttempts = 0
    authenticatingPassword = false
    fingerprintAuthenticating = false
    fingerprintUnreachedStreak = 0
    fingerprintAttemptFastError = false
    fingerprintAttemptPromptedAtMs = 0
    fingerprintLastNudgeMs = 0
    fingerprintLastSettleMs = 0
    fingerprintResumedAtMs = 0
    fingerprintProbeStreak = 0
    fingerprintPaused = false
    fingerprintSleptWhilePaused = false
    fingerprintRecheckTimer.stop()
    fingerprintRetryTimer.stop()
    fingerprintReachTimer.stop()
    fingerprintResumeTimer.stop()
    faceAuthenticating = false
    faceRetryTimer.stop()
    fido2Authenticating = false
    fido2RetryTimer.stop()
    // Each lock learns afresh from its own probes whether the key lane is
    // there, so a daemon gone since the last lock shows no lane.
    keyUnlockAvailable = false
    keyLaneRetried = false
    faceauthDown = false
    if (passwordPam.active) passwordPam.abort()
    if (fingerprintPam.active) fingerprintPam.abort()
    if (facePam.active) facePam.abort()
    if (fido2Pam.active) fido2Pam.abort()
  }

  function beginLock() {
    if (!passwordPamConfigured) {
      logEvent("lock-denied: missing-pam")
      return false
    }

    resetAuthenticationState()
    presenceLitUsed = false
    lockRequested = true
    armBlankTimer()
    logEvent("lock-requested")
    // Before the lock is up: the reserved channel tells the daemon the lock
    // screen is coming, which takes the face window off the key, and holds
    // that for the whole lock (round 7).
    openLockChannel()
    queryKeyLane()
    queueSessionLock()

    Qt.callLater(function() {
      root.refreshBackground()
      root.refreshFingerprintStatus()
    })

    return true
  }

  function finishUnlock() {
    if (!root.currentlyLocked()) return

    closeLockChannel()
    lockRequested = false
    pendingSessionLock = false
    sessionLockStabilizeTimer.stop()
    pendingSessionLockTimer.stop()
    resetAuthenticationState()
    idleBlankTimer.stop()
    blankDelayMs = blankDelayDefaultMs
    presenceLitUsed = false
    sessionLock.locked = false
    syncSessionLocked()
    logEvent("unlocked")
    runWake()
  }

  // A resume asks for its own run-up; otherwise the lock's delay applies (the
  // walk-away window, or the ordinary few seconds). Both resume callers run
  // only once that window is spent, so a resume never grants a fresh one.
  function armBlankTimer(delayMs) {
    var now = Date.now()
    var targetMs = delayMs || blankDelayMs
    if (idleBlankTimer.running && idleBlankTimer.armedAt > 0) {
      var elapsedMs = now - idleBlankTimer.armedAt
      if (elapsedMs > idleBlankTimer.interval + 2000) targetMs = Math.max(targetMs, idleBlankTimer.resumeMs)
      else if (elapsedMs >= 0 && idleBlankTimer.interval - elapsedMs > targetMs) return
    }
    idleBlankTimer.interval = targetMs
    idleBlankTimer.armedAt = now
    idleBlankTimer.restart()
  }

  function runWake(delayMs) {
    if (lockRequested && fingerprintPaused && fingerprintResumeTimer.running
        && FingerprintModel.spannedSleep(Date.now() - fingerprintResumeTimer.lastTickMs, fingerprintResumeTimer.interval)) {
      fingerprintResumeTimer.stop()
      fingerprintSleptWhilePaused = true
      delayMs = Math.max(delayMs || 0, idleBlankTimer.resumeMs)
    }
    root.displaysBlank = false
    if (!wakeProcess.running) wakeProcess.running = true
    if (lockRequested) armBlankTimer(delayMs)
    resumeFingerprint()
    nudgeFingerprint()
    // A key, a click or a move on the lock view lands here: a hands-on wake
    // scans at once, without waiting for the probe or its verdict.
    startFace()
  }

  // An attempt already running is left to finish under its own timeouts, so
  // a slow claim still completes; only the next one waits for a wake.
  function pauseFingerprint() {
    if (fingerprintPaused) return
    fingerprintPaused = true
    fingerprintRetryTimer.stop()
  }

  // The retry keeps whatever backoff was armed, counting the time spent blank,
  // so a failing reader still gets its idle window; after a sleep it recovers
  // at once, as the sleep watch does.
  function resumeFingerprint() {
    if (!fingerprintPaused) return
    fingerprintPaused = false
    if (fingerprintSleptWhilePaused) {
      fingerprintSleptWhilePaused = false
      noteFingerprintResumed()
      fingerprintRetryBackoffMs = FingerprintModel.MATCH_RETRY_MS
      fingerprintRetryTimer.interval = FingerprintModel.MATCH_RETRY_MS
    } else {
      fingerprintRetryTimer.interval = Math.max(FingerprintModel.MATCH_RETRY_MS, fingerprintRetryDueMs - Date.now())
    }
    if (lockRequested && fingerprintConfigured && !fingerprintAuthenticating) fingerprintRetryTimer.restart()
  }

  // A resume brings no input to wake the lock, so after a lock request the
  // panel and the reader come back once a sleep is seen; the blank countdown
  // then takes both away again if nothing else happens. The idle service
  // repeats the same request without sleeping, so the sleep has to be seen.
  function noteSleepRequested() {
    if (!lockRequested || !fingerprintPaused) return
    // logind holds a suspend for its inhibitor delay, at most 15 seconds here.
    fingerprintResumeTimer.ticksLeft = 20
    fingerprintResumeTimer.lastTickMs = Date.now()
    fingerprintResumeTimer.restart()
  }

  // User activity advances retries without recreating a busy retry loop.
  function nudgeFingerprint() {
    if (!lockRequested) return
    if (!fingerprintConfigured && fingerprintRecheckTimer.running) {
      var now = Date.now()
      if (FingerprintModel.shouldNudge(now, fingerprintLastNudgeMs, now - FingerprintModel.IDLE_CLEAR_MS, fingerprintRecheckTimer.interval)) {
        fingerprintLastNudgeMs = now
        fingerprintRecheckTimer.interval = FingerprintModel.MATCH_RETRY_MS
        fingerprintRecheckTimer.restart()
      }
      return
    }
    if (!fingerprintConfigured) return
    if (fingerprintPam.active || fingerprintAuthenticating) return
    if (!fingerprintRetryTimer.running) return
    var now = Date.now()
    if (!FingerprintModel.shouldNudge(now, fingerprintLastNudgeMs, fingerprintLastSettleMs, fingerprintRetryBackoffMs)) return
    fingerprintLastNudgeMs = now
    armFingerprintRetry(FingerprintModel.MATCH_RETRY_MS)
  }


  function armFingerprintRetry(delayMs) {
    fingerprintRetryTimer.interval = delayMs
    fingerprintRetryBackoffMs = delayMs
    fingerprintRetryDueMs = Date.now() + delayMs
    if (!fingerprintPaused) fingerprintRetryTimer.restart()
  }

  // Reset pre-sleep failures while the resume hook restarts fprintd.
  function noteFingerprintResumed() {
    var now = Date.now()
    if (FingerprintModel.inResumeGrace(now, fingerprintResumedAtMs)) return
    logEvent("fingerprint-resume: streak=" + fingerprintUnreachedStreak)
    fingerprintResumedAtMs = now
    fingerprintUnreachedStreak = 0
  }

  // A suspended PAM conversation may be orphaned by the daemon restart.
  function restartFingerprintAfterSleep() {
    noteFingerprintResumed()
    if (fingerprintAuthenticating || fingerprintPam.active) {
      if (fingerprintPam.active) fingerprintPam.abort()
      settleFingerprintAttempt()
      return
    }
    if (!fingerprintRetryTimer.running) return
    armFingerprintRetry(FingerprintModel.MATCH_RETRY_MS)
  }

  function runBlank() {
    root.displaysBlank = true
    pauseFingerprint()
    // A face scan drives the IR camera and its illuminator while armed; a
    // blanked panel means nobody is in front of it, so stop until wake.
    faceRetryTimer.stop()
    faceAuthenticating = false
    if (facePam.active) facePam.abort()
    if (!blankProcess.running) blankProcess.running = true
  }

  function submitPassword(value) {
    var password = String(value || "")
    if (!lockRequested || authenticatingPassword || password.length === 0) return

    runWake()
    pendingPassword = password
    failureMessage = ""
    authenticatingPassword = true

    if (!passwordPam.start()) {
      handlePasswordFailure()
      return
    }

    Qt.callLater(respondToPasswordPrompt)
  }

  function respondToPasswordPrompt() {
    if (!authenticatingPassword || !passwordPam.active || !passwordPam.responseRequired) return
    passwordPam.respond(pendingPassword)
  }

  // onError and onCompleted can both fire; settle each password attempt once
  // and always clear pendingPassword even if the lock was already dismissed.
  function handlePasswordFailure() {
    if (!authenticatingPassword) return

    authenticatingPassword = false
    pendingPassword = ""
    if (!lockRequested) return

    enteredPassword = ""
    failedAttempts += 1
    failureMessage = I18n.t("lock.authenticationFailed").arg(I18n.formatNumber(failedAttempts))
    runWake()
  }

  function startFingerprint() {
    if (!lockRequested || !sessionLock.secure || !fingerprintConfigured || fingerprintPaused) return
    if (fingerprintPam.active || fingerprintAuthenticating) return

    fingerprintAuthenticating = true
    fingerprintAttemptReachedDevice = false
    fingerprintAttemptFastError = false
    fingerprintAttemptPromptedAtMs = 0
    if (!fingerprintPam.start()) {
      // Pace a failed start while checking whether its PAM configuration was
      // removed; a definitive "no" stops retries and hides the indicator.
      settleFingerprintAttempt()
      refreshFingerprintStatus()
      return
    }
    // Bound claims that never prompt; a normal verify waits for a finger
    // under pam_fprintd's own timeout after reaching the reader.
    fingerprintReachTimer.restart()
  }

  // A prompt proves the claim landed, so stop waiting for reachability.
  function noteFingerprintReachedDevice() {
    if (fingerprintAttemptReachedDevice) return
    fingerprintAttemptReachedDevice = true
    fingerprintAttemptPromptedAtMs = Date.now()
    fingerprintReachTimer.stop()
  }

  // abort() gives no completion signal; settle the attempt here.
  function timeoutFingerprintReach() {
    logEvent("fingerprint-reach-timeout")
    if (fingerprintPam.active) fingerprintPam.abort()
    settleFingerprintAttempt()
  }

  // onError and onCompleted can both fire; settle each attempt once.
  function settleFingerprintAttempt(deviceError) {
    if (!fingerprintAuthenticating) return
    fingerprintAuthenticating = false
    fingerprintReachTimer.stop()
    if (!lockRequested || !fingerprintConfigured) return

    // An error can arrive before the sleep watcher notices the wall-clock gap.
    var now = Date.now()
    fingerprintAttemptFastError = !!deviceError && fingerprintAttemptReachedDevice && now - fingerprintAttemptPromptedAtMs < FingerprintModel.FAST_ERROR_MS
    var usableAttempt = fingerprintAttemptReachedDevice && !fingerprintAttemptFastError
    if (!usableAttempt && fingerprintSleepWatch.running
        && FingerprintModel.spannedSleep(now - fingerprintSleepWatch.lastTickMs, fingerprintSleepWatch.interval)) {
      noteFingerprintResumed()
    }

    // Reached attempts are the steady state (one per swipe window), so only
    // the misses and the recovery from them leave a trace.
    var previousStreak = fingerprintUnreachedStreak
    var inGrace = FingerprintModel.inResumeGrace(now, fingerprintResumedAtMs)
    fingerprintUnreachedStreak = FingerprintModel.nextStreak(previousStreak, usableAttempt, inGrace)
    if (!usableAttempt) {
      var crossed = !FingerprintModel.isUnavailable(previousStreak) && FingerprintModel.isUnavailable(fingerprintUnreachedStreak)
      logEvent((crossed ? "fingerprint-unavailable" : "fingerprint-unreached") + ": streak=" + fingerprintUnreachedStreak)
    } else if (previousStreak > 0) {
      logEvent("fingerprint-recovered: streak=" + previousStreak)
    }
    fingerprintLastSettleMs = now
    armFingerprintRetry(FingerprintModel.retryDelayMs(fingerprintUnreachedStreak))
  }

  function handleFingerprintFinished(result) {
    if (result === PamResult.Success && lockRequested) {
      // A match after a run of misses is the recovery too; the unlock resets
      // the streak without settling, so log it here or it leaves no trace.
      if (fingerprintUnreachedStreak > 0) logEvent("fingerprint-recovered: streak=" + fingerprintUnreachedStreak)
      finishUnlock()
    } else {
      settleFingerprintAttempt(result === PamResult.Error)
    }
  }

  // Face authentication: a third PAM stack, omarchy-lock-face, on its own lane
  // like the fingerprint one. Typing a password preempts nothing here because
  // the daemon answers within its own timeout; the stacks run independently.
  // When the daemon answers at once (a cooldown hold, a busy camera, an
  // error) an attempt costs twenty milliseconds, and any path that starts
  // the next one on completion would spin. No scan starts within a second
  // of the last start; the retry timer takes it instead. A scan starts from
  // a probe that found the owner's face likely and turned to the screen, or
  // from a hands-on wake.
  property double lastFaceStartAt: 0

  function startFace() {
    if (!lockRequested || !sessionLock.secure || !faceConfigured || faceauthDown) return
    if (displaysBlank) return
    if (facePam.active || faceAuthenticating) return
    if (Date.now() - lastFaceStartAt < 1000) {
      faceRetryTimer.restart()
      return
    }
    lastFaceStartAt = Date.now()

    faceAuthenticating = true
    if (!facePam.start()) {
      faceAuthenticating = false
      logFaceEvent("face-start-failed")
      return
    }
    logFaceEvent("face-started")
  }

  // FIDO2: a fourth PAM stack, omarchy-lock-fido2, on its own lane like the
  // fingerprint and face ones, so a touch of a registered key unlocks. The
  // stack is the face daemon's key-unlock line, never pam_u2f: the daemon
  // runs the key check itself, only while the session is locked, and keeps
  // its consent window off the key meanwhile, so a touch here can only
  // unlock. FIDO2 setup writes the service (with face set up) and both
  // removals delete it; the lane runs only while it exists and the daemon's
  // probe says the lane is there. The daemon's check waits for a touch up
  // to its own deadline and answers at once when it cannot run; either way
  // the lane asks again two seconds after an attempt ends, for as long as
  // the session is locked and its displays are lit.
  function startFido2() {
    if (!lockRequested || !sessionLock.secure || !fido2Available) return
    if (displaysBlank) return
    if (fido2Pam.active || fido2Authenticating) return

    fido2Authenticating = true
    if (!fido2Pam.start()) {
      fido2Authenticating = false
      fido2RetryTimer.restart()
    }
  }

  // The key is asked only while the lock's displays are lit (round 19,
  // live test 2), as the face scan is: a dark lock is nobody at the
  // keyboard, and a key asked all night blinks all night and logs a check
  // every half minute. Blanking ends the attempt, so the daemon stops its
  // check and cancels the key's wait; a wake (a key, a click, a move, or
  // the face probe finding the owner) asks again at once.
  function pauseFido2() {
    fido2RetryTimer.stop()
    fido2Authenticating = false
    if (fido2Pam.active) fido2Pam.abort()
  }

  onDisplaysBlankChanged: {
    if (displaysBlank) root.pauseFido2()
    else root.startFido2()
  }

  // The lock screen's reserved channel to faceauthd (round 7): one
  // long-lived connection, outside the daemon's connection limits, held for
  // the whole lock. While it is open the user's key approvals are latched,
  // so a touch while locked can only unlock. The unlock writes "unlocked",
  // the graceful close; any other end is a drop, which keeps them latched
  // until a later lock closes gracefully. Nothing here kills it.
  function openLockChannel() {
    if (!lockRequested || !(faceConfigured || fido2Configured)) return
    if (!lockChannelProc.running) lockChannelProc.running = true
  }

  // The channel is reconciled, not only opened as the lock begins
  // (round 8): whenever the configuration loads or changes while locked,
  // and every two seconds while the lock stands, with the key lane
  // question (lockChannelReconcileTimer), so a lock that began before the
  // PAM services were read still gets its channel. openLockChannel opens
  // at most one.
  onFaceConfiguredChanged: root.openLockChannel()
  onFido2ConfiguredChanged: root.openLockChannel()

  function closeLockChannel() {
    lockChannelRetryTimer.stop()
    if (lockChannelProc.running) lockChannelProc.write("unlocked\n")
  }

  // A channel that ended while the lock stands (the daemon restarted, or it
  // could not open) is opened again a second later.
  function handleLockChannelExit() {
    if (lockRequested) lockChannelRetryTimer.restart()
  }

  // Ask the daemon whether the key lane is there, without the camera, at
  // the lock and every two seconds while it stands, whatever the answer:
  // it shows the lane. The reserved channel above keeps the key off
  // approvals (round 7).
  function queryKeyLane() {
    if (!lockRequested || !(faceConfigured || fido2Configured)) return
    if (!keyLaneProc.running) keyLaneProc.running = true
  }

  // A well-formed answer sets the lane; "not running" (no daemon at all)
  // hides face and key until the next well-formed answer; anything else (no
  // reply, a busy or failing daemon) leaves both as they are, and is asked
  // again at once, once, rather than at the next tick: every question
  // latches the daemon's hold, so a dropped one would otherwise leave the
  // latch a tick short.
  property bool keyLaneRetried: false

  function handleKeyLaneReply(text) {
    var available = LockFaceModel.parseKeyLane(text)
    if (available === null) {
      if (!keyLaneRetried) {
        keyLaneRetried = true
        Qt.callLater(queryKeyLane)
      }
      return
    }
    keyLaneRetried = false
    if (available === "down") {
      keyUnlockAvailable = false
      if (!faceauthDown) logEvent("key-lane=not-running")
      faceauthDown = true
      return
    }
    if (faceauthDown) logEvent("key-lane=running")
    faceauthDown = false
    if (available === keyUnlockAvailable) return
    keyUnlockAvailable = available
    logEvent("key-lane=" + available)
    startFido2()
  }

  // onError and onCompleted can both fire; settle each attempt once.
  function settleFido2(result) {
    if (!fido2Authenticating) return
    fido2Authenticating = false
    if (!lockRequested) return
    if (result === PamResult.Success) finishUnlock()
    else fido2RetryTimer.restart()
  }

  function handleFaceFinished(result) {
    faceAuthenticating = false
    logFaceEvent("face-finished: " + (result === PamResult.Success ? "success" : "result=" + result))

    if (!lockRequested) return
    // A miss goes back to the probe, which starts over now that no scan
    // runs: the next look is a full cadence away and nothing rescans at once.
    if (result === PamResult.Success) {
      finishUnlock()
    }
  }

  // One probe reply, dark panel or lit. Only a face near enough to judge,
  // likely the owner's and turned to the screen starts the full scan, waking
  // a dark panel for it; no face, one too far away, one unlikely to be the
  // owner's or one turned away changes nothing and waits for the next probe.
  function handleProbeReply(text) {
    var reply = LockFaceModel.parseProbe(text)
    if (reply.cadence) faceCadence = reply.cadence
    if (!lockRequested || faceAuthenticating) return
    var action = LockFaceModel.probeAction(reply)
    if (action !== "scan") {
      if (action !== "no-face") logFaceEvent("face-probe: " + action + " (" + Math.round(reply.facePx) + " px), staying " + (displaysBlank ? "dark" : "idle"))
      return
    }
    logFaceEvent("face-probe: likely and attentive, " + (displaysBlank ? "waking to scan" : "scanning"))
    if (displaysBlank) runWake()
    else startFace()
  }

  function probeFace() {
    if (!lockRequested || !faceConfigured || faceauthDown || previewVisible || faceAuthenticating) return
    if (!faceProbeProc.running) faceProbeProc.running = true
  }

  WlSessionLock {
    id: sessionLock

    locked: false

    onSecureStateChanged: {
      root.logEvent("secure=" + secure)
      if (secure) {
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
        root.startFingerprint()
        root.startFido2()
        root.probeFace()
      }
    }

    onLockStateChanged: {
      root.logEvent("session-locked=" + locked)

      if (locked) {
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
      }

      if (!locked && root.lockRequested) {
        root.closeLockChannel()
        root.lockRequested = false
        root.pendingSessionLock = false
        sessionLockStabilizeTimer.stop()
        pendingSessionLockTimer.stop()
        root.resetAuthenticationState()
        root.runWake()
      }
    }

    WlSessionLockSurface {
      id: lockSurface
      // Right-to-left languages read this window mirrored.
      Binding { target: lockSurface.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
      Binding { target: lockSurface.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

      color: Commons.Color.background

      LockView {
        id: lockView
        anchors.fill: parent
        readonly property var wallpaperRequest: root.lockWallpaperRequest(lockSurface.screen, width, height)
        backgroundPath: root.backgroundPath
        videoPosterPath: root.videoPosterPath
        backgroundVersion: wallpaperRequest.version
        backgroundVersionPrefix: wallpaperRequest.versionPrefix
        wallpaperDecodeSize: Qt.size(wallpaperRequest.width, wallpaperRequest.height)
        fingerprintConfigured: root.fingerprintConfigured || root.fingerprintUnavailable
        fingerprintUnavailable: root.fingerprintUnavailable
        faceConfigured: root.faceConfigured && !root.faceauthDown
        faceState: root.faceState
        fido2Available: root.fido2Available
        keyLaneDark: root.displaysBlank
        faceauthDown: root.faceauthDown
        authenticatingPassword: root.authenticatingPassword
        failureMessage: root.failureMessage
        failedAttempts: root.failedAttempts
        inputEnabled: root.lockRequested
        loadBackground: root.locked
        passwordText: root.enteredPassword
        onPasswordTextEdited: function(password) { root.enteredPassword = password }
        onSubmitPassword: function(password) { root.submitPassword(password) }
        onClearFailureRequested: root.failureMessage = ""
        onWakeRequested: root.runWake()
      }

    }
  }

  PanelWindow {
    id: previewWindow
    // Right-to-left languages read this window mirrored.
    Binding { target: previewWindow.contentItem; property: "LayoutMirroring.enabled"; value: Commons.I18n.rightToLeft }
    Binding { target: previewWindow.contentItem; property: "LayoutMirroring.childrenInherit"; value: true }

    visible: root.previewVisible
    anchors { top: true; bottom: true; left: true; right: true }
    color: "transparent"
    WlrLayershell.namespace: "omarchy-lock-preview"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: WlrKeyboardFocus.Exclusive
    exclusionMode: ExclusionMode.Ignore

    LockView {
      anchors.fill: parent
      readonly property var wallpaperRequest: root.lockWallpaperRequest(previewWindow.screen, width, height)
      backgroundPath: root.backgroundPath
      videoPosterPath: root.videoPosterPath
      backgroundVersion: wallpaperRequest.version
      backgroundVersionPrefix: wallpaperRequest.versionPrefix
      wallpaperDecodeSize: Qt.size(wallpaperRequest.width, wallpaperRequest.height)
      fingerprintConfigured: root.fingerprintConfigured || root.fingerprintUnavailable
      fingerprintUnavailable: root.fingerprintUnavailable
      faceConfigured: root.faceConfigured && !root.faceauthDown
      faceState: root.faceState
      fido2Available: root.fido2Available
      keyLaneDark: root.displaysBlank
      faceauthDown: root.faceauthDown
      authenticatingPassword: false
      failureMessage: ""
      failedAttempts: 0
      inputEnabled: false
      loadBackground: root.previewVisible
      passwordText: ""
    }

    MouseArea {
      anchors.fill: parent
      acceptedButtons: Qt.LeftButton | Qt.RightButton
      onClicked: root.previewVisible = false
    }
  }

  PamContext {
    id: passwordPam
    config: "omarchy-lock-password"
    user: root.userName

    onResponseRequiredChanged: root.respondToPasswordPrompt()
    onPamMessage: root.respondToPasswordPrompt()

    onCompleted: function(result) {
      if (!root.authenticatingPassword) return
      if (!root.lockRequested) {
        root.authenticatingPassword = false
        root.pendingPassword = ""
        return
      }
      if (result === PamResult.Success) {
        root.authenticatingPassword = false
        root.pendingPassword = ""
        root.finishUnlock()
      } else {
        root.handlePasswordFailure()
      }
    }

    onError: function(error) {
      root.handlePasswordFailure()
    }
  }

  PamContext {
    id: fingerprintPam
    config: "omarchy-lock-fingerprint"
    user: root.userName

    onPamMessage: {
      if (!messageIsError) root.noteFingerprintReachedDevice()
    }

    onCompleted: function(result) {
      root.handleFingerprintFinished(result)
    }

    onError: function(error) {
      root.settleFingerprintAttempt(true)
    }
  }

  // The desktop background service already decodes and caches still wallpapers
  // per output at physical screen size. Sharing that cache entry per output
  // avoids decoding the wallpaper twice at startup and on theme changes, and
  // avoids holding a second copy in RAM. Video posters, in-place overwrites,
  // outputs without a desktop panel, and sessions without the background
  // service keep the hidden preload so suspend-after-lock still draws frame 1.
  readonly property var backgroundService: {
    var _ = root.shell ? root.shell.services : null
    return root.shell ? root.shell.serviceFor("omarchy.background") : null
  }
  readonly property string lockWallpaperPath: videoBackground ? videoPosterPath : backgroundPath
  readonly property string lockWallpaperUrl: lockWallpaperPath && !Util.isVideoPath(lockWallpaperPath)
    ? Util.fileUrl(lockWallpaperPath) + "?lockv=" + backgroundVersion
    : ""

  Connections {
    target: root.backgroundService
    function onDisplayedBackgroundChanged() {
      root.refreshBackground()
    }
  }

  function desktopStillEntry(screen) {
    if (!screen || videoBackground || !backgroundPath) return null
    if (!backgroundService || typeof backgroundService.stillCacheEntry !== "function") return null
    return backgroundService.stillCacheEntry(screen, backgroundPath, backgroundSignature)
  }

  function desktopStillPending(screen) {
    if (!screen || lockRequested || videoBackground || !backgroundPath) return false
    if (!backgroundService || typeof backgroundService.stillPending !== "function") return false
    if (readlinkProc.running) return true
    return backgroundService.stillPending(screen, backgroundPath, backgroundSignature)
  }

  function lockWallpaperRequest(screen, fallbackWidth, fallbackHeight) {
    var entry = desktopStillEntry(screen)
    if (entry) {
      return {
        version: entry.version,
        versionPrefix: "v",
        width: entry.width,
        height: entry.height,
        shared: true
      }
    }
    return {
      version: backgroundVersion,
      versionPrefix: "lockv",
      width: fallbackWidth,
      height: fallbackHeight,
      shared: false
    }
  }

  Variants {
    model: Quickshell.screens

    Image {
      required property var modelData
      // Skip the hidden preload on outputs where the desktop background panel
      // already owns this still (or is probing its native dimensions at startup).
      readonly property bool desktopOwnsOutput: root.desktopStillEntry(modelData) !== null || root.desktopStillPending(modelData)
      visible: false
      source: desktopOwnsOutput ? "" : root.lockWallpaperUrl
      sourceSize.width: modelData.width
      sourceSize.height: modelData.height
      fillMode: Image.PreserveAspectCrop
      asynchronous: true
      cache: true
    }
  }

  Timer {
    id: fingerprintRetryTimer
    interval: FingerprintModel.MATCH_RETRY_MS
    repeat: false
    onTriggered: root.startFingerprint()
  }

  // Detect resume both during an active attempt and during backoff.
  Timer {
    id: fingerprintSleepWatch
    interval: 1000
    repeat: true
    running: root.lockRequested && root.fingerprintConfigured && (!root.fingerprintPaused || root.fingerprintAuthenticating)
    property double lastTickMs: 0
    onRunningChanged: lastTickMs = Date.now()
    onTriggered: {
      var now = Date.now()
      var slept = FingerprintModel.spannedSleep(now - lastTickMs, interval)
      lastTickMs = now
      if (slept) root.restartFingerprintAfterSleep()
    }
  }

  // Timers stand still through a suspend, so the first tick after a resume
  // sees the wall clock jump. Runs only for the seconds after a lock request
  // that a suspend can take to begin.
  Timer {
    id: fingerprintResumeTimer
    interval: 1000
    repeat: true
    property int ticksLeft: 0
    property double lastTickMs: 0
    onTriggered: {
      var now = Date.now()
      var slept = FingerprintModel.spannedSleep(now - lastTickMs, interval)
      lastTickMs = now
      if (slept && root.lockRequested && root.fingerprintPaused) {
        stop()
        root.fingerprintSleptWhilePaused = true
        // A panel blanked before the sleep stays dark through the resume, and
        // opening the lid is no input that would light it. Lighting it is a
        // wake, and runWake clears displaysBlank, so the face and key lanes
        // stop parking as if it were dark.
        root.runWake(idleBlankTimer.resumeMs)
      } else if (slept || !root.fingerprintPaused || --ticksLeft <= 0) {
        stop()
      }
    }
  }

  Timer {
    id: fingerprintReachTimer
    interval: FingerprintModel.REACH_TIMEOUT_MS
    repeat: false
    onTriggered: root.timeoutFingerprintReach()
  }

  PamContext {
    id: fido2Pam
    config: "omarchy-lock-fido2"
    user: root.userName

    // The lane answers no question; the daemon's line asks none, so a
    // prompt means the stack is not the one setup wrote, and it ends the
    // attempt (abort() gives no completion signal, so it is settled here).
    onResponseRequiredChanged: {
      if (!responseRequired) return
      abort()
      root.settleFido2(PamResult.Failed)
    }

    onCompleted: function(result) {
      root.settleFido2(result)
    }

    onError: function(error) {
      root.settleFido2(PamResult.Failed)
    }
  }

  Timer {
    id: fido2RetryTimer
    interval: 2000
    repeat: false
    onTriggered: root.startFido2()
  }

  Process {
    id: lockChannelProc
    command: ["/usr/bin/faceauth", "lock-channel", "--user", root.userName]
    stdinEnabled: true
    onExited: root.handleLockChannelExit()
  }

  Timer {
    id: lockChannelReconcileTimer
    interval: 2000
    repeat: true
    running: root.lockRequested
    onTriggered: root.openLockChannel()
  }

  // The daemon's answer on the key lane, asked without the camera.
  Process {
    id: keyLaneProc
    command: ["/usr/bin/faceauth", "key-lane", "--user", root.userName]
    stdout: StdioCollector {
      id: keyLaneStdout
      waitForEnd: true
    }
    onExited: root.handleKeyLaneReply(keyLaneStdout.text)
  }

  Timer {
    id: keyLaneTimer
    interval: 2000
    repeat: true
    running: root.lockRequested
    onTriggered: root.queryKeyLane()
  }

  // FIDO2 setup writes this PAM service (only with face set up) and both
  // removals delete it: its presence is half of the lane's "available"
  // check, the daemon's key_lane answer the other half.
  FileView {
    path: "/etc/pam.d/omarchy-lock-fido2"
    watchChanges: true
    printErrors: false
    onLoaded: {
      root.fido2Configured = true
      root.startFido2()
    }
    onLoadFailed: root.fido2Configured = false
    onFileChanged: reload()
  }

  PamContext {
    id: facePam
    config: "omarchy-lock-face"
    user: root.userName

    onCompleted: function(result) {
      root.handleFaceFinished(result)
    }

    onError: function(error) {
      root.faceAuthenticating = false
      root.logFaceEvent("face-error: " + error)
    }
  }

  // The probe: one short look every faceProbeSeconds while locked, dark
  // panel or lit. It stops while a scan runs and starts over when the scan
  // ends, so a miss waits a full cadence for the next look. The first look
  // comes when the lock turns secure.
  Timer {
    id: faceProbeTimer
    interval: Math.round(root.faceProbeSeconds * 1000)
    repeat: true
    running: root.lockRequested && root.faceConfigured && !root.faceauthDown && !root.previewVisible && !root.faceAuthenticating
    onTriggered: root.probeFace()
  }

  Process {
    id: faceProbeProc
    command: ["/usr/bin/faceauth", "probe", "--user", root.userName]
    stdout: StdioCollector {
      id: faceProbeStdout
      waitForEnd: true
    }
    onExited: root.handleProbeReply(faceProbeStdout.text)
  }

  // Setup writes this PAM service only once a face is enrolled, so its presence
  // is the "configured" check (the templates themselves are root-only).
  FileView {
    path: "/etc/pam.d/omarchy-lock-face"
    watchChanges: true
    printErrors: false
    onLoaded: root.faceConfigured = true
    onLoadFailed: root.faceConfigured = false
    onFileChanged: reload()
  }

  Process {
    id: readlinkProc
    command: ["bash", "-c", "path=$(readlink -f -- \"$1\") && printf '%s\\n%s\\n' \"$path\" \"$(stat -Lc '%y:%s:%i' -- \"$path\" 2>/dev/null)\"", "_", root.currentBackgroundLink]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text || "").split("\n")
        var next = String(lines[0] || "").trim()
        var signature = String(lines[1] || "").trim()
        if (next !== root.backgroundPath) {
          root.videoPosterPath = ""
          root.backgroundPath = next
          root.backgroundSignature = signature
          root.backgroundVersion += 1
        } else if (signature !== root.backgroundSignature) {
          root.backgroundSignature = signature
          root.backgroundVersion += 1
        }
        root.refreshPoster()
      }
    }
  }

  Process {
    id: posterProc
    property string sourcePath: ""
    command: ["bash", Quickshell.env("OMARCHY_PATH") + "/shell/plugins/lock/poster.sh", sourcePath]
    stdout: StdioCollector { id: posterOutput; waitForEnd: true }
    onExited: function(exitCode) {
      if (sourcePath !== root.backgroundPath) {
        root.refreshPoster()
      } else {
        root.videoPosterPath = exitCode === 0 ? String(posterOutput.text || "").trim() : ""
      }
    }
  }

  // Keep fprintd errors distinguishable from an explicit empty enrollment.
  Process {
    id: fingerprintCheckProc
    command: ["bash", "-c", "if [[ -f /etc/pam.d/omarchy-lock-fingerprint ]] && command -v fprintd-list >/dev/null 2>&1; then LC_ALL=C fprintd-list \"$USER\" 2>&1; else echo no; fi"]
    stdout: StdioCollector { id: fingerprintCheckStdout; waitForEnd: true }
    onExited: root.applyFingerprintProbe(fingerprintCheckStdout.text)
  }

  // Retries a probe that could not reach fprintd, paced like the attempt
  // retries so a daemon that stays unreachable is asked about ever less often.
  Timer {
    id: fingerprintRecheckTimer
    interval: FingerprintModel.ERROR_RETRY_BASE_MS
    repeat: false
    onTriggered: root.refreshFingerprintStatus()
  }

  // Only spaces scan starts: a scan asked for within a second of the last
  // start waits here for the rest of that second.
  Timer {
    id: faceRetryTimer
    interval: 1000
    repeat: false
    onTriggered: root.startFace()
  }

  // Placed after fingerprintRecheckTimer so lock-fingerprint-service's
  // timer(service, 1000, false) lookup keeps matching fingerprintRecheckTimer.
  Timer {
    id: lockChannelRetryTimer
    interval: 1000
    repeat: false
    onTriggered: root.openLockChannel()
  }

  Process {
    id: strandedLockCheckProc
    // $PPID is this shell: a crash re-execs in place, so its pid is the one to skip.
    command: ["bash", "-c", "omarchy-hyprland-session-lock-stranded \"$PPID\""]
    onExited: function(exitCode) {
      // No output to read the lock off yet.
      if (exitCode === 2) return

      root.strandedLockResolved = true

      // A lock taken while this was in flight is this shell's own.
      root.strandedLock = exitCode === 0 && !root.currentlyLocked()
      root.recoverStrandedLock()
    }
  }

  Process {
    id: wakeProcess
    command: ["bash", "-c", "omarchy-system-wake"]
  }

  Process {
    id: blankProcess
    command: ["bash", "-c", "omarchy-brightness-keyboard off; omarchy-brightness-display off"]
  }

  Timer {
    id: idleBlankTimer
    readonly property int idleMs: 5000
    // A resume reaches this as soon as the kernel thaws, seconds before the
    // panel lights (on NVIDIA it waits out a VT switch and a modeset), so the
    // idle run-up blanked the lock just as it appeared.
    readonly property int resumeMs: 15000
    interval: idleMs
    repeat: false
    property double armedAt: 0
    onTriggered: {
      // A countdown frozen by suspend fires right after resume, which would
      // blank the freshly woken unlock screen under the user. Wall-clock time
      // exposes the gap: take a fresh run-up instead of blanking.
      if (Date.now() - armedAt > interval + 2000) {
        root.armBlankTimer(resumeMs)
        return
      }
      // A password check in flight holds the display up, and so does a face
      // attempt or a start waiting out its second: blanking canceled the
      // scan mid-attempt and the probe woke the panel again, one attempt per
      // wake. A miss hands back to the probe, so the hold ends with the scan.
      // The fingerprint PAM stays armed for the whole lock, so gating on
      // `authenticating` would keep it lit forever.
      if (root.faceAuthenticating || faceRetryTimer.running) {
        root.armBlankTimer()
        return
      }
      if (root.lockRequested && !root.authenticatingPassword) root.runBlank()
    }
  }

  // Hyprland lights the panel for any key, but a bound key like volume never
  // reaches the lock surface, so nothing re-arms the blank and the lock stays
  // lit. Blank once input has been quiet for the run-up and no countdown is
  // pending, so the resume run-up is left alone.
  IdleMonitor {
    id: lockIdleMonitor
    enabled: root.lockRequested
    timeout: idleBlankTimer.idleMs / 1000
    respectInhibitors: false
    onIsIdleChanged: {
      if (isIdle && root.lockRequested && !root.authenticatingPassword && !idleBlankTimer.running) root.runBlank()
    }
  }

  Timer {
    id: sessionLockStabilizeTimer
    interval: 500
    repeat: false
    onTriggered: root.requestSessionLock()
  }

  Timer {
    id: pendingSessionLockTimer
    interval: 100
    repeat: true
    onTriggered: root.requestSessionLock()
  }

  Timer {
    id: strandedLockRetryTimer
    interval: 500
    repeat: true
    // Covers the compositor settling; screens coming back re-arm it.
    readonly property int budget: 20
    property int remaining: 20
    running: !root.strandedLockResolved && remaining > 0

    function rearm() {
      if (!root.strandedLockResolved) remaining = budget
    }

    onTriggered: {
      remaining -= 1
      root.checkStrandedLock()
    }
  }

  Connections {
    target: Quickshell
    function onScreensChanged() {
      // A panel coming back is a display turning on that runWake did not ask
      // for, so the face and key lanes stop parking as if it were still dark.
      // One going away lights nothing: the panels left stay as they were.
      var screens = root.realScreenCount()
      if (screens > root.knownScreenCount) {
        root.displaysBlank = false
        root.resumeFingerprint()
        if (root.lockRequested) root.armBlankTimer()
      }
      root.knownScreenCount = screens
      root.requestSessionLock()

      // A monitor still coming up has no workspace, so cannot answer yet.
      strandedLockRetryTimer.rearm()
      root.checkStrandedLock()
    }
  }

  onAuthenticatingPasswordChanged: {
    if (!lockRequested) return
    if (authenticatingPassword) idleBlankTimer.stop()
    else armBlankTimer()
  }

  FileView {
    path: "/etc/pam.d/omarchy-lock-password"
    watchChanges: true
    printErrors: false
    onLoaded: root.passwordPamConfigured = true
    onLoadFailed: root.passwordPamConfigured = false
    onFileChanged: reload()
  }

  // No lock before PAM is known good. An answer from before then may be stale --
  // the failsafe can be cleared from a TTY -- so re-ask rather than act on it.
  onPasswordPamConfiguredChanged: {
    if (!passwordPamConfigured) return

    strandedLock = false
    strandedLockResolved = false
    strandedLockRetryTimer.rearm()
    checkStrandedLock()
  }

  Component.onCompleted: {
    knownScreenCount = realScreenCount()
    refreshBackground()
    refreshFingerprintStatus()
    checkStrandedLock()
  }

  ShellIpc {
    target: "lock"

    function lock(): string {
      if (!root.passwordPamConfigured) return "missing-pam"
      // omarchy-system-sleep-lock asks for the lock before every suspend.
      if (root.currentlyLocked()) root.noteSleepRequested()
      // Only a new lock takes the ordinary blank delay. The daemon's lock
      // helper calls lockPresence and then this, and resetting the delay on
      // the lock already up cut the walk-away lit window to a few seconds at
      // the next wake.
      if (!root.currentlyLocked()) root.blankDelayMs = root.blankDelayDefaultMs
      if (!root.currentlyLocked() && !root.beginLock()) return "failed"
      return "ok"
    }

    // A lock taken because the owner walked away: keep the panel lit for ten
    // minutes so the waiting screen is visible from across the room. The lit
    // window is granted once per lock; a repeat on a lock that already had
    // one only locks (a no-op when locked) and leaves the blank timer alone.
    function lockPresence(): string {
      if (!root.passwordPamConfigured) return "missing-pam"
      if (root.currentlyLocked()) {
        if (root.presenceLitUsed) return "ok"
        root.presenceLitUsed = true
        root.blankDelayMs = root.blankDelayPresenceMs
        root.armBlankTimer()
        return "ok"
      }
      if (!root.beginLock()) return "failed"
      root.presenceLitUsed = true
      root.blankDelayMs = root.blankDelayPresenceMs
      root.armBlankTimer()
      return "ok"
    }

    function isLocked(): string {
      return root.currentlyLocked() ? "true" : "false"
    }

    function wake(): string {
      if (!root.currentlyLocked()) return "unlocked"
      root.runWake()
      return "ok"
    }

    // Same-uid callers read this. Lock lifecycle only: the face lane never
    // writes `lastEvent` (see logFaceEvent), so nothing here says whether a
    // face is in front of the camera.
    function status(): string {
      return JSON.stringify({
        locked: root.currentlyLocked(),
        requested: root.lockRequested,
        pending: root.pendingSessionLock,
        sessionLocked: sessionLock.locked,
        secure: sessionLock.secure,
        realScreens: root.realScreenCount(),
        passwordPam: root.passwordPamConfigured,
        fingerprint: root.fingerprintConfigured,
        fingerprintUnavailable: root.fingerprintUnavailable,
        authenticating: root.authenticating,
        lastEvent: root.lastEvent,
        lastEventAt: root.lastEventAt
      })
    }

    function preview(): string {
      root.refreshBackground()
      root.refreshFingerprintStatus()
      root.previewVisible = true
      return "ok"
    }

    function hidePreview(): string {
      root.previewVisible = false
      return "ok"
    }
  }
}
