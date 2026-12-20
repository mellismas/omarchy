function promptLooksFingerprint(text) {
  var s = String(text || "").toLowerCase()
  return s.indexOf("finger") !== -1 || s.indexOf("fprint") !== -1 || s.indexOf("swipe") !== -1
}

// The lines of a PAM stack as Linux-PAM reads them: a carriage return at a
// line's end dropped, everything after `#` a comment, and a line that then
// ends in a backslash joined with the next.
function pamLines(raw) {
  var physical = String(raw || "").split("\n")
  var lines = []
  var joined = ""
  for (var i = 0; i < physical.length; i++) {
    var text = physical[i].replace(/\r$/, "").replace(/#.*$/, "").replace(/\s+$/, "")
    if (text.slice(-1) === "\\") {
      joined += text.slice(0, -1) + " "
      continue
    }
    lines.push(joined + text)
    joined = ""
  }
  if (joined) lines.push(joined)
  return lines
}

// The words of a PAM auth line from its module field on (the module, then
// its arguments), or none for any other line. A line is `[-]type control
// module args`, the type compared without case, the control one word or a
// bracketed group that can hold spaces, and everything after `#` is a
// comment, so a module named in another module's arguments is not on the
// line.
function pamAuthWords(rawLine) {
  var line = String(rawLine || "").replace(/#.*$/, "")
  var match = line.match(/^\s*-?auth\s+(?:\[[^\]]*\]\s*|[^\s\[]\S*\s+)(\S[\s\S]*)?$/i)
  return match && match[1] ? match[1].split(/\s+/).filter(function(word) { return word !== "" }) : []
}

// Whether a module field names MODULE (`pam_fprintd.so`): the name itself,
// or a path to it, which counts by its file name. A prefixed name
// (otherpam_fprintd.so) is another module.
function pamModuleIs(field, module) {
  var name = String(field || "")
  return name === module || name.slice(-(module.length + 1)) === "/" + module
}

// Whether libpam would read LINE differently from pamAuthWords: a type with
// a bracket in it, or an auth line with a bracket outside its control field
// or a bracketed control with no key=value action (libpam takes a field's
// brackets off, so `[auth]`, `[include]` and `[pam_faceauth.so]` all run).
function pamLineOdd(line) {
  var text = String(line || "").replace(/^\s+/, "")
  if (text === "") return false
  var type = text.split(/\s+/)[0]
  if (/[\[\]]/.test(type)) return true
  if (type.replace(/^-/, "").toLowerCase() !== "auth") return false
  var rest = text.slice(type.length).replace(/^\s+/, "")
  if (rest.charAt(0) === "[") {
    var close = rest.indexOf("]")
    if (close === -1 || rest.slice(1, close).indexOf("=") === -1) return true
    rest = rest.slice(close + 1)
  } else {
    var control = rest.split(/\s+/)[0]
    if (control.indexOf("]") !== -1) return true
    rest = rest.slice(control.length)
  }
  return /[\[\]]/.test(rest)
}

var PAM_INCLUDE_DEPTH = 16

// The lines of the stack RAW as Linux-PAM runs it: an auth line whose
// control is `include` or `substack` (any case) runs the stack it names, an
// absolute path as given and a bare name in CONFDIR, read the same way, 16
// stacks deep at most. READFILE(path) gives a stack's text, or null when it
// cannot be read. What it cannot read as libpam does adds no line: a stack
// it cannot read or name, an include loop, the depth cap, a stack with a NUL
// byte (libpam reads a line only up to it), or a line libpam reads
// differently (pamLineOdd). So a module there counts as not configured
// unless the stack names it where it can read: the agent's own password card
// shows, and no cookie goes to the face daemon on a guess.
function pamStackLines(raw, readFile, confDir) {
  var out = []
  var dir = String(confDir || "/etc/pam.d")
  function walk(text, depth, seen) {
    if (depth > PAM_INCLUDE_DEPTH) return
    if (String(text).indexOf("\u0000") !== -1) return
    var lines = pamLines(text)
    for (var i = 0; i < lines.length; i++) {
      if (pamLineOdd(lines[i])) continue
      var words = lines[i].replace(/^\s+/, "").split(/\s+/)
      var type = String(words[0] || "").replace(/^-/, "").toLowerCase()
      var control = String(words[1] || "").toLowerCase()
      if (type === "auth" && (control === "include" || control === "substack")) {
        if (!words[2]) continue
        var target = words[2].charAt(0) === "/" ? words[2] : dir + "/" + words[2]
        if (seen.indexOf(target) !== -1) continue
        var child = readFile(target)
        if (child !== null && child !== undefined) walk(child, depth + 1, seen.concat([target]))
        continue
      }
      out.push(lines[i])
    }
  }
  walk(String(raw || ""), 0, [])
  return out
}

// The stack's lines: with READFILE, as Linux-PAM runs it; without, RAW's own.
function pamConfigLines(raw, readFile, confDir) {
  return typeof readFile === "function" ? pamStackLines(raw, readFile, confDir) : pamLines(raw)
}

function fingerprintConfiguredFromPamConfig(raw, readFile, confDir) {
  // Fingerprint is available whenever pam_fprintd appears anywhere in the auth
  // stack — it need not be the first module. A clamshell gate (pam_exec) may
  // legitimately precede it to skip fingerprint while the lid is closed.
  var lines = pamConfigLines(raw, readFile, confDir)
  for (var i = 0; i < lines.length; i++) {
    if (pamModuleIs(pamAuthWords(lines[i])[0], "pam_fprintd.so")) return true
  }
  return false
}

function faceConsentConfiguredFromPamConfig(raw, readFile, confDir) {
  // With pam_faceauth in consent mode, the face daemon opens its own consent
  // window (omarchy.faceauth) as soon as polkit starts the PAM conversation.
  // The agent dialog would sit on top of it with exclusive keyboard focus, so
  // it stays hidden until PAM actually asks for a password.
  var lines = pamConfigLines(raw, readFile, confDir)
  for (var i = 0; i < lines.length; i++) {
    var words = pamAuthWords(lines[i])
    if (pamModuleIs(words[0], "pam_faceauth.so") && words.indexOf("consent", 1) !== -1) return true
  }
  return false
}

// pkexec's prompt, with its command line between a backtick and a quote. The
// line can hold quotes of its own, so it runs to the last one before " as".
var pkexecPrompt = /^Authentication is (?:needed|required) to run [`']([\s\S]+)[`'] as (?:the super user|user )/i

// The program a pkexec prompt asks to run, as its message names it; empty for
// any other prompt.
function promptProgram(message) {
  var match = String(message || "").match(pkexecPrompt)
  return match ? match[1] : ""
}

// pkexec's prompt cuts a command line longer than 80 bytes to its first 38
// and last 37, so one expected whole is cut the same way to match it. This
// counts characters, which are bytes for an ASCII command line.
function promptLine(line) {
  var text = String(line || "")
  return text.length > 80 ? text.slice(0, 38) + " ... " + text.slice(-37) : text
}

function matchesProgram(shown, want) {
  if (!shown || !want) return false
  if (want.charAt(0) === "/") return shown === want || shown === promptLine(want)
  var clean = want.replace(/^\.\//, "")
  var bare = "/" + clean
  if (shown.slice(-bare.length) === bare && shown.slice(0, shown.length - bare.length).indexOf(" ") === -1) return true
  if (shown.length !== 80 || shown.indexOf(" ... ") !== 38) return false
  var head = shown.slice(0, 38)
  var tail = shown.slice(-37)
  if (bare.length < 37 || tail !== bare.slice(-37)) return false
  var wantExe = "/" + clean.split(" ")[0]
  if (head.indexOf(" ") !== -1) return head.split(" ")[0].slice(-wantExe.length) === wantExe
  var lastSlash = head.lastIndexOf("/")
  return lastSlash !== -1 && wantExe.indexOf(head.slice(lastSlash)) === 0
}

// A label a command asked for its next prompt (omarchy.polkit expect), when
// this prompt is that one: pkexec running the program it named, before the
// label went stale. Empty otherwise.
function expectedLabel(message, expected, nowMs) {
  if (!expected || !expected.label || nowMs > expected.until) return ""
  return matchesProgram(promptProgram(message), String(expected.program || "")) ? String(expected.label) : ""
}

// Parse requester.py output ("<mark>\t<display name>\t<0|1>"); null otherwise.
function parseRequester(text) {
  var parts = String(text || "").trim().split("\t")
  if (parts.length < 2) return null
  var mark = parts[0]
  var name = parts[1].trim()
  if (!/^[a-z0-9-]+$/.test(mark) || name === "") return null
  return { mark: mark, name: name, light: parts[2] === "1" }
}

// Collapse line breaks and runs of whitespace so a multi-line command or
// message always fits on a single line in the pill above the password card.
function singleLine(text) {
  return String(text || "").replace(/\s+/g, " ").trim()
}

// A pkexec prompt names the agent it comes from, when that's known, while
// the command itself sits on the second line under it. The parts go in
// through functions, so a $ in a name stays as it is.
function authorizationLabel(message, tr, agentName) {
  var t = typeof tr === "function" ? tr : function(key, english) { return english }
  var text = String(message || "")
  var match = text.match(pkexecPrompt)
  if (match) {
    var name = singleLine(agentName)
    if (name !== "")
      return t("polkit.authorizeAgentCommand", "Authorize %1 to run command").replace("%1", function() { return name })
    return t("polkit.authorizeCommand", "Authorize running command")
  }
  var clean = singleLine(text)
  // udisks formatting a drive, named as udisks names it.
  match = clean.match(/^Authentication is required to format (.+)$/i)
  if (match) return t("polkit.authorizeFormatting", "Authorize formatting of %1").replace("%1", function() { return match[1] })
  // Fingerprint setup policy message, translated through the shell catalog.
  if (clean === "Set up fingerprint authentication")
    return t("fingerprint.authorize", "Set up fingerprint authentication")
  return clean
}

// How the question pam_faceauth puts to this agent through polkit's own
// helper, for the cookie of the request the helper serves, starts; the face
// daemon matches the request to its context by that cookie alone. Exactly
// this text, then a fresh challenge for that one question.
var FACEAUTH_COOKIE_PROMPT = "faceauth: polkit cookie challenge "

function isFaceauthCookiePrompt(prompt) {
  return typeof prompt === "string" && prompt.indexOf(FACEAUTH_COOKIE_PROMPT) === 0
}

// The question's challenge: 32 lowercase hex characters after its start,
// or "" for a question without one.
function faceauthCookieChallenge(prompt) {
  if (!isFaceauthCookiePrompt(prompt)) return ""
  var challenge = prompt.slice(FACEAUTH_COOKIE_PROMPT.length)
  return /^[0-9a-f]{32}$/.test(challenge) ? challenge : ""
}

// The answer to that question: this tag, the question's challenge and the
// cookie, which the module requires, so nothing typed into a prompt shown by
// mistake is ever taken for a cookie. Nothing after the challenge when there
// is no cookie, and nothing at all, which the module takes as no answer, for
// a question without a challenge.
var FACEAUTH_COOKIE_TAG = "faceauth-cookie "

function faceauthCookieAnswer(prompt, cookie) {
  var challenge = faceauthCookieChallenge(prompt)
  if (!challenge) return ""
  return FACEAUTH_COOKIE_TAG + challenge + " " + String(cookie || "")
}

if (typeof module !== "undefined") {
  module.exports = {
    promptLooksFingerprint: promptLooksFingerprint,
    fingerprintConfiguredFromPamConfig: fingerprintConfiguredFromPamConfig,
    faceConsentConfiguredFromPamConfig: faceConsentConfiguredFromPamConfig,
    singleLine: singleLine,
    authorizationLabel: authorizationLabel,
    promptProgram: promptProgram,
    expectedLabel: expectedLabel,
    parseRequester: parseRequester,
    isFaceauthCookiePrompt: isFaceauthCookiePrompt,
    faceauthCookieChallenge: faceauthCookieChallenge,
    faceauthCookieAnswer: faceauthCookieAnswer,
    FACEAUTH_COOKIE_PROMPT: FACEAUTH_COOKIE_PROMPT
  }
}
