function promptLooksFingerprint(text) {
  var s = String(text || "").toLowerCase()
  return s.indexOf("finger") !== -1 || s.indexOf("fprint") !== -1 || s.indexOf("swipe") !== -1
}

// The lines of a PAM stack, split at line feeds only: a carriage return, or
// any other character libpam and these checks might read differently, stays
// in its line for pamLineProblem to refuse.
function pamLines(raw) {
  return String(raw || "").split("\n")
}

// The words of a PAM auth line from its module field on (the module, then
// its arguments), or none for any other line. Read only on lines that fit
// the allowlist (pamLineProblem): `[-]type control module args`, the type
// compared without case, the control one word or one bracketed field. An
// include or substack names a stack, never a module, so it has none.
function pamAuthWords(rawLine) {
  var line = String(rawLine || "")
  var match = line.match(/^[ \t]*-?auth[ \t]+(?!(?:include|substack)[ \t])(?:\[[^\]]*\][ \t]+|[^ \t[]+[ \t]+)([^ \t][\s\S]*)?$/i)
  return match && match[1] ? match[1].split(/[ \t]+/).filter(function(word) { return word !== "" }) : []
}

// Whether a module field names MODULE (`pam_fprintd.so`): the name itself,
// or a path to it, which counts by its file name. A prefixed name
// (otherpam_fprintd.so) is another module.
function pamModuleIs(field, module) {
  var name = String(field || "")
  return name === module || name.slice(-(module.length + 1)) === "/" + module
}

// libpam's return codes (_pam_token_returns in libpam 1.7.3, `default`
// included) and actions, as a bracketed control may name them.
var PAM_RETURN_CODES = ["success", "open_err", "symbol_err", "service_err", "system_err", "buf_err",
  "perm_denied", "auth_err", "cred_insufficient", "authinfo_unavail", "user_unknown", "maxtries",
  "new_authtok_reqd", "acct_expired", "session_err", "cred_unavail", "cred_expired", "cred_err",
  "no_module_data", "conv_err", "authtok_err", "authtok_recover_err", "authtok_lock_busy",
  "authtok_disable_aging", "try_again", "ignore", "abort", "authtok_expired", "module_unknown",
  "bad_item", "conv_again", "incomplete", "default"]
var PAM_ACTION = /^(ignore|bad|die|ok|done|reset|[1-9][0-9]{0,8})$/
var PAM_CONTROLS = ["required", "requisite", "sufficient", "optional", "include", "substack"]

// Why libpam might read LINE differently from these checks, or "" for a
// line that fits the allowlist, the same one install/helpers/pam-stack.sh
// holds the shell's edits to (`bad` there): a blank line; a whole-line
// comment; or `[-]type control module args`, fields separated by spaces or
// tabs, the type auth, account, password or session and the control
// required, requisite, sufficient, optional, include or substack (both
// without case, as libpam compares them), or one `[code=action ...]` field
// of libpam's own return codes and actions, words separated by single
// spaces or tabs. Nowhere a backslash, a control character but the tab, a
// `#` after a directive starts, a bracket outside that one field,
// `@include`, or an include that names no stack, or names one by a
// relative path.
function pamLineProblem(line) {
  var text = String(line)
  if (/[\u0000-\u0008\u000a-\u001f\u007f]/.test(text)) return "a control character"
  if (text.indexOf("\\") !== -1) return "a backslash"
  if (/^[ \t]*(#|$)/.test(text)) return ""
  if (text.indexOf("#") !== -1) return "a # partway through a line"
  var s = text.replace(/^[ \t]+/, "").replace(/[ \t]+$/, "")
  var type = s.split(/[ \t]/)[0]
  var t = type.toLowerCase().replace(/^-/, "")
  if (!/^-?[A-Za-z]+$/.test(type) || ["auth", "account", "password", "session"].indexOf(t) === -1) return "a type off the allowlist"
  var rest = s.slice(type.length).replace(/^[ \t]+/, "")
  if (rest === "") return "no control"
  var include = false
  if (rest.charAt(0) === "[") {
    var close = rest.indexOf("]")
    if (close === -1) return "a bracket that does not close"
    var inner = rest.slice(1, close)
    rest = rest.slice(close + 1)
    if (inner === "") return "an empty bracket field"
    if (inner.indexOf("[") !== -1) return "a bracket inside the control field"
    if (/^[ \t]|[ \t]$|[ \t][ \t]/.test(inner)) return "control words not separated by single spaces or tabs"
    var words = inner.split(/[ \t]/)
    for (var i = 0; i < words.length; i++) {
      var m = words[i].match(/^([a-z_]+)=(.*)$/)
      if (!m || PAM_RETURN_CODES.indexOf(m[1]) === -1 || !PAM_ACTION.test(m[2])) return "a control word off the allowlist"
    }
    if (!/^[ \t]/.test(rest)) return "no space after the control field"
  } else {
    // ASCII letters only, before any case is folded: libpam compares
    // controls without case byte by byte, so `substac\u212A` (a Kelvin sign,
    // which JavaScript lowercases to k) is no control to it.
    var control = rest.split(/[ \t]/)[0]
    if (!/^[A-Za-z]+$/.test(control) || PAM_CONTROLS.indexOf(control.toLowerCase()) === -1) return "a control off the allowlist"
    include = control.toLowerCase() === "include" || control.toLowerCase() === "substack"
    rest = rest.slice(control.length)
  }
  if (/[[\]]/.test(rest)) return "a bracket outside the control field"
  var module = rest.replace(/^[ \t]+/, "").split(/[ \t]/)[0]
  if (module === "") return include ? "an include that names no stack" : "no module"
  if (include && module.charAt(0) !== "/" && module.indexOf("/") !== -1) return "an include by a relative path"
  return ""
}

// The same bound as the shell's pam_stack_include_depth: libpam 1.7.3
// aborts a stack that reaches a 17th stack (include level 16), so the stack
// read first and the ones it includes go 16 deep at most.
var PAM_INCLUDE_DEPTH = 16
// How many included stacks one walk reads at most, besides the one it
// starts from. Each is read once per walk however many stacks include it,
// so a chain at the depth bound reads 15; Arch's polkit-1 reads one
// (system-auth). Past this the stack counts as not configured, so no stack
// can make a request read without end or block the shell's thread for
// long: every read is a synchronous FileView read.
var PAM_READ_LIMIT = 32

// A path as libpam would open it, with `//`, `/./` and `..` resolved by
// name (the agent cannot resolve links; a loop through a link runs into the
// depth bound or the read bound instead, which count the same). An include
// never reaches here with a `.` or `..` part in it (pamIncludePath).
function pamNormalPath(path) {
  var out = []
  var parts = String(path).split("/")
  for (var i = 0; i < parts.length; i++) {
    if (parts[i] === "" || parts[i] === ".") continue
    if (parts[i] === "..") out.pop()
    else out.push(parts[i])
  }
  return "/" + out.join("/")
}

// The stack an include names (an absolute path as given, a bare name in
// DIR), or null for a name the agent cannot read as libpam opens it: one
// with a `..` part, which the kernel takes after any link before it (the
// agent, reading by name, would land elsewhere); one with a `.` part, which
// after a file the kernel refuses (ENOTDIR, so libpam fails the include)
// while a reading by name would drop it and read the file; or one ending
// in `/`, which libpam cannot open as a file at all. A `.` anywhere is
// refused, harmless or not, which is simpler and stricter.
function pamIncludePath(name, dir) {
  var text = String(name)
  var parts = text.split("/")
  if (text.charAt(text.length - 1) === "/" || parts.indexOf("..") !== -1 || parts.indexOf(".") !== -1) return null
  return pamNormalPath(text.charAt(0) === "/" ? text : dir + "/" + text)
}

// The auth lines of the stack RAW as Linux-PAM runs it, or null when it
// cannot be read as these checks read it. An auth line whose control is
// `include` or `substack` runs the stack it names (an absolute path as
// given, a bare name in CONFDIR), and every include of any type is read
// and must fit too. READFILE(path) gives a stack's text, or null when it
// cannot be read (missing, unreadable, not a regular file). Null for: a
// line off the allowlist (pamLineProblem) in any stack it reaches, a stack
// it cannot read, an include named with a `.` or `..` part or a trailing
// `/` (pamIncludePath), an include loop (a stack revisited while it is still
// being read, TOPPATH naming RAW's own path), a stack deeper than
// PAM_INCLUDE_DEPTH, or more than PAM_READ_LIMIT reads. One walk reads each
// stack once (by its path) and keeps how deep each reaches, so a stack
// reached again deeper is still held to the bound. Without READFILE only
// RAW's own lines are read, its includes not followed. The result's
// `reads` is how many stacks READFILE was asked for.
function pamWalk(raw, readFile, confDir, topPath) {
  var dir = String(confDir || "/etc/pam.d")
  var follow = typeof readFile === "function"
  var texts = {}
  var state = {}
  var tall = {}
  var result = { lines: null, reads: 0 }
  function read(path) {
    if (Object.prototype.hasOwnProperty.call(texts, path)) return texts[path]
    if (result.reads >= PAM_READ_LIMIT) return undefined
    result.reads++
    var text = readFile(path)
    texts[path] = (text === null || text === undefined) ? null : String(text)
    return texts[path]
  }
  // The stacks LINES include (auth includes only when AUTHONLY), each by
  // pamIncludePath: null for one the walk cannot read. Blank lines and
  // whole-line comments, as pamLineProblem tells them, include nothing,
  // and a control counts only in ASCII letters, as there.
  function includes(lines, authOnly) {
    var out = []
    for (var i = 0; i < lines.length; i++) {
      if (/^[ \t]*(#|$)/.test(lines[i])) continue
      var words = lines[i].replace(/^[ \t]+/, "").split(/[ \t]+/)
      var type = String(words[0] || "").replace(/^-/, "").toLowerCase()
      var control = String(words[1] || "")
      if (!/^[A-Za-z]+$/.test(control)) continue
      control = control.toLowerCase()
      if ((control === "include" || control === "substack") && words[2] && (!authOnly || type === "auth"))
        out.push(pamIncludePath(words[2], dir))
    }
    return out
  }
  // Whether the stack at PATH (TEXT already read) and all it includes fit,
  // leaving in tall[PATH] how many stacks deep it reaches.
  function check(path, text, depth) {
    if (state[path] === "open") return false
    if (state[path] === "done") return depth + tall[path] <= PAM_INCLUDE_DEPTH
    if (depth >= PAM_INCLUDE_DEPTH) return false
    if (text === null || text === undefined) return false
    var lines = pamLines(text)
    for (var i = 0; i < lines.length; i++) if (pamLineProblem(lines[i]) !== "") return false
    if (!follow) { state[path] = "done"; tall[path] = 1; return true }
    state[path] = "open"
    var deepest = 1
    var targets = includes(lines, false)
    for (var j = 0; j < targets.length; j++) {
      var target = targets[j]
      if (target === null) return false
      if (state[target] !== "open" && state[target] !== "done") {
        if (!check(target, read(target), depth + 1)) return false
      } else if (!check(target, null, depth + 1)) return false
      deepest = Math.max(deepest, tall[target] + 1)
    }
    state[path] = "done"
    tall[path] = deepest
    return true
  }
  var top = topPath ? pamNormalPath(topPath) : "\u0000top"
  texts[top] = String(raw === null || raw === undefined ? "" : raw)
  if (raw === null || raw === undefined || !check(top, texts[top], 0)) return result
  // The auth lines, through auth includes only, each stack once.
  var lines = []
  var seen = {}
  function collect(path) {
    if (seen[path]) return
    seen[path] = true
    var own = pamLines(texts[path])
    for (var i = 0; i < own.length; i++) if (pamAuthWords(own[i]).length) lines.push(own[i])
    if (!follow) return
    var targets = includes(own, true)
    for (var j = 0; j < targets.length; j++) collect(targets[j])
  }
  collect(top)
  result.lines = lines
  return result
}

// The stack's auth lines as Linux-PAM runs it, or null (pamWalk).
function pamStackLines(raw, readFile, confDir, topPath) {
  return pamWalk(raw, readFile, confDir, topPath).lines
}

// Whether LINES (pamStackLines' answer) hold a pam_fprintd auth line. Null
// lines, a stack that cannot be read as these checks read it, hold none.
function fingerprintInLines(lines) {
  // Fingerprint is available whenever pam_fprintd appears anywhere in the auth
  // stack — it need not be the first module. A clamshell gate (pam_exec) may
  // legitimately precede it to skip fingerprint while the lid is closed.
  if (!lines) return false
  for (var i = 0; i < lines.length; i++) {
    if (pamModuleIs(pamAuthWords(lines[i])[0], "pam_fprintd.so")) return true
  }
  return false
}

// Whether LINES hold pam_faceauth's consent line.
function faceConsentInLines(lines) {
  // With pam_faceauth in consent mode, the face daemon opens its own consent
  // window (omarchy.faceauth) as soon as polkit starts the PAM conversation.
  // The agent dialog would sit on top of it with exclusive keyboard focus, so
  // it stays hidden until PAM actually asks for a password.
  if (!lines) return false
  for (var i = 0; i < lines.length; i++) {
    var words = pamAuthWords(lines[i])
    if (pamModuleIs(words[0], "pam_faceauth.so") && words.indexOf("consent", 1) !== -1) return true
  }
  return false
}

function fingerprintConfiguredFromPamConfig(raw, readFile, confDir, topPath) {
  return fingerprintInLines(pamStackLines(raw, readFile, confDir, topPath))
}

function faceConsentConfiguredFromPamConfig(raw, readFile, confDir, topPath) {
  return faceConsentInLines(pamStackLines(raw, readFile, confDir, topPath))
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
    pamLineProblem: pamLineProblem,
    pamWalk: pamWalk,
    pamStackLines: pamStackLines,
    fingerprintInLines: fingerprintInLines,
    faceConsentInLines: faceConsentInLines,
    PAM_INCLUDE_DEPTH: PAM_INCLUDE_DEPTH,
    PAM_READ_LIMIT: PAM_READ_LIMIT,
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
