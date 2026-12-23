# The PAM stack edits that face and FIDO2 setup and removal share.
# Whichever runs first, sudo and polkit-1 end in one order: fingerprint,
# then face, then the key, then the password. While face is set up the key
# line is the face daemon's own (pam_faceauth's key-fallback line), never
# pam_u2f, so every use of the key goes through the daemon; without face it
# is pam_u2f, as Omarchy has always written it. A line is a module's only
# when it is an auth line and its module field, the word after the type and
# the control, is that module's name or a path to it, for placing and for
# removing alike; a module named in another line's arguments is not on that
# line.
#
# These edits read a stack line by line, so they touch one only when libpam
# would read every line of it, and of every stack it includes, exactly as
# they do: each line must fit a short allowlist of plain forms
# (pam_stack_check, below, which every caller runs before anything else),
# and anything else is refused before any change, with the file and line
# named. On top of that, an edit changes sudo or polkit-1 only when it knows
# the whole file: every line one that stock Arch ships or Omarchy writes, in
# an order they use (`strange` in pam_stack_awk_lib). A jump, an include or
# a module an administrator added is never edited around; the file is left as
# it is, with the line named. A file that needs no change is never refused
# for this. Before anything is installed or written, every caller also makes
# its change to sudo and polkit-1 as a pair, without writing, exactly as
# the write path would make it (pam_stack_pair_problem), and the lock
# screen's stacks are checked as new stacks then and again right before
# they are written (pam_stack_publish_locked). Every change replaces the
# whole file in one step, one change at a time on the whole machine
# (pam_stack_locked), and a path that is not a regular file is refused
# rather than read (pam_stack_regular).

# The start of our pam_u2f line in each stack, as FIDO2 setup writes it.
pam_stack_u2f_base() {
  if [[ ${1##*/} == "sudo" ]]; then
    echo 'auth    sufficient pam_u2f.so'
  else
    echo 'auth      sufficient pam_u2f.so'
  fi
}

# Our FIDO2 line in each stack, as FIDO2 setup writes it without face.
pam_stack_u2f_line() {
  echo "$(pam_stack_u2f_base "$1") cue authfile=/etc/fido2/fido2"
}

# The awk functions every mode uses. `bad` is the allowlist every line of
# a stack must fit (pam_stack_check reads it for every stack it reaches),
# giving the reason a line does not, or "" for one that does:
#
#   - a blank line, or a whole-line comment: optional spaces or tabs, `#`,
#     then anything;
#   - a directive, its fields separated by spaces or tabs: an optional `-`
#     and a type, `auth`, `account`, `password` or `session` (any case, as
#     libpam compares them); a control; a module (or, for `include` and
#     `substack`, the stack to run, a bare name or an absolute path); and
#     the module's arguments, if any;
#   - a control is `required`, `requisite`, `sufficient`, `optional`,
#     `include` or `substack` (any case, as libpam compares them), or the
#     one bracket form: `[`, one or more `code=action` words separated by
#     single spaces or tabs, `]`, where each code is one of libpam's return
#     codes (_pam_token_returns, `default` included) and each action one of
#     libpam's (ignore, bad, die, ok, done, reset) or a jump of 1 to
#     999999999, both written as libpam reads them (lowercase);
#   - nowhere in the line a backslash (libpam joins a line ending in one
#     with the next, and reads `\]` inside brackets as part of them), a
#     control character but the tab (a NUL, a carriage return), a `#` after
#     the start of a directive, a bracket outside that one control field,
#     `@include` (Debian's, a bad type to Arch's libpam) or an include that
#     names no stack.
#
# `conted` is a stack's first line that does not fit, or 0, and `unread`
# whether one line does not. `module` is a line's module field and `on`
# the test every check of a line's module goes through: the line's type is
# auth (without case, one leading `-` allowed), its control is not `include`
# or `substack`, whose third word names a stack, and its module field is
# MOD.so, or a path ending in /MOD.so, since a module named by its path
# counts by its file name, so a line that runs /usr/lib/security/pam_u2f.so
# is a pam_u2f line (one setup did not write, which the checks below then
# refuse to carry over). A name inside the arguments, or one with a prefix
# (otherpam_u2f.so), never counts. `wds` splits a line's active part into
# words. A face line is pam_faceauth's consent or look line, a key line its
# key-fallback line. `u2f_opts` reads a pam_u2f line in our form
# (sufficient, Omarchy's key file once, and nothing but `cue` and the PIN
# and user verification words besides, each at most once) as the words a
# key-fallback line mirrors, and any other pam_u2f line as "-"; `fb_opts`
# reads a key-fallback line the same way. The words keep each of absent,
# `=0` and `=1`, which pam_u2f treats differently. `problems` names every
# key line face setup cannot take over exactly, a second key line, and a
# line off the allowlist. `plain` reads sudo's face line in the jump form
# an earlier setup wrote as `sufficient`. `strange` names the first line of
# sudo or polkit-1 that is not part of a stack stock Arch ships or Omarchy
# writes, or gives "" when there is none. Such a stack is comments and blank
# lines; then, each optional and in any order, one fingerprint line (with or
# without Omarchy's lid gate right above it), pam_faceauth lines with a
# control setup writes (whatever their words, since every edit that touches
# one takes it out or keeps it whole) and key lines in our form (the modes
# below deal with a second one), but no face line above the fingerprint
# line, an order nothing here writes; then `auth include system-auth`, once
# and last; and the account, password and session lines stock sudo and polkit-1
# have. Words are compared exactly, the space between them not at all.
pam_stack_awk_lib='
function act(l) { sub(/#.*/, "", l); return l }
function module(l,   s) {
  s = act(l)
  if (!sub(/^[ \t]*[^ \t]+[ \t]+/, "", s)) return ""
  if (s ~ /^\[/) { if (!sub(/^\[[^\]]*\][ \t]*/, "", s)) return "" }
  else if (!sub(/^[^ \t]+[ \t]+/, "", s)) return ""
  sub(/[ \t].*/, "", s)
  return s
}
function retkey(k) { return index(" success open_err symbol_err service_err system_err buf_err perm_denied auth_err cred_insufficient authinfo_unavail user_unknown maxtries new_authtok_reqd acct_expired session_err cred_unavail cred_expired cred_err no_module_data conv_err authtok_err authtok_recover_err authtok_lock_busy authtok_disable_aging try_again ignore abort authtok_expired module_unknown bad_item conv_again incomplete default ", " " k " ") > 0 }
function bad(l,   s, ty, t, rest, inner, n, w, k, key, val, ctl, c, inc, mod) {
  if (l ~ /[\001-\010\012-\037\177]/) return "a control character other than a tab (a carriage return, say)"
  if (index(l, "\\")) return "a backslash, which libpam reads as a line continued or an escape"
  if (l ~ /^[ \t]*(#|$)/) return ""
  if (index(l, "#")) return "a # partway through a line, which libpam reads as the start of a comment"
  s = l; sub(/^[ \t]+/, "", s); sub(/[ \t]+$/, "", s)
  ty = s; sub(/[ \t].*/, "", ty)
  if (ty ~ /^@/) return "@include, which libpam does not read as an include"
  t = tolower(ty); sub(/^-/, "", t)
  if (ty !~ /^-?[A-Za-z]+$/ || (t != "auth" && t != "account" && t != "password" && t != "session")) return "a type other than auth, account, password or session"
  rest = substr(s, length(ty) + 1); sub(/^[ \t]+/, "", rest)
  if (rest == "") return "no control"
  inc = 0
  if (substr(rest, 1, 1) == "[") {
    if (!match(rest, /^\[[^\]]*\]/)) return "a bracket that does not close"
    inner = substr(rest, 2, RLENGTH - 2); rest = substr(rest, RLENGTH + 1)
    if (inner == "") return "an empty bracket field"
    if (index(inner, "[")) return "a bracket inside the control field"
    if (inner ~ /^[ \t]|[ \t]$|[ \t][ \t]/) return "control words not separated by single spaces or tabs"
    n = split(inner, w, /[ \t]/)
    for (k = 1; k <= n; k++) {
      if (!match(w[k], /^[a-z_]+=/)) return "a control word that is not code=action: " w[k]
      key = substr(w[k], 1, RLENGTH - 1); val = substr(w[k], RLENGTH + 1)
      if (!retkey(key)) return "a return code libpam does not know: " key
      if (val !~ /^(ignore|bad|die|ok|done|reset|[1-9][0-9]?[0-9]?[0-9]?[0-9]?[0-9]?[0-9]?[0-9]?[0-9]?)$/) return "an action libpam does not know: " val
    }
    if (rest !~ /^[ \t]/) return "no space after the control field"
  } else {
    # ASCII letters only, before any case is folded: in a UTF-8 locale awk
    # lowercases `substac\u212A` (a Kelvin sign) to `substack`, but libpam
    # compares controls byte by byte, and fails it.
    ctl = rest; sub(/[ \t].*/, "", ctl); c = tolower(ctl)
    if (ctl !~ /^[A-Za-z]+$/ || (c != "required" && c != "requisite" && c != "sufficient" && c != "optional" && c != "include" && c != "substack")) return "a control other than required, requisite, sufficient, optional, include, substack or one [code=action ...] field"
    inc = (c == "include" || c == "substack")
    rest = substr(rest, length(ctl) + 1)
  }
  if (index(rest, "[") || index(rest, "]")) return "a bracket outside the control field"
  sub(/^[ \t]+/, "", rest)
  mod = rest; sub(/[ \t].*/, "", mod)
  if (mod == "") return (inc ? "an include that names no stack" : "no module")
  if (inc && mod !~ /^\// && index(mod, "/")) return "an include that is neither a bare name nor an absolute path"
  return ""
}
function unread(l) { return bad(l) != "" }
function conted(n, line,   i) { for (i = 1; i <= n; i++) if (unread(line[i])) return i; return 0 }
function incl(l,   w) { return wds(l, w) > 1 && tolower(w[2]) ~ /^(include|substack)$/ }
function on(l, mod,   m, t, n, ty) { ty = act(l); sub(/^[ \t]+/, "", ty); sub(/[ \t].*/, "", ty); sub(/^-/, "", ty); if (tolower(ty) != "auth" || incl(l)) return 0; m = module(l); t = "/" mod ".so"; n = length(m) - length(t); return m == mod ".so" || (n >= 0 && substr(m, n + 1) == t) }
function wds(l, w,   a, n, k, m) { n = split(act(l), a, /[ \t]+/); m = 0; for (k = 1; k <= n; k++) if (a[k] != "") w[++m] = a[k]; return m }
function has(l, word,   w, n, k) { n = wds(l, w); for (k = 1; k <= n; k++) if (w[k] == word) return 1; return 0 }
function is_fb(l) { return on(l, "pam_faceauth") && has(l, "key-fallback") && !has(l, "key-unlock") }
function is_unlock(l) { return on(l, "pam_faceauth") && has(l, "key-unlock") }
function is_face(l) { return on(l, "pam_faceauth") && !has(l, "key-fallback") && !has(l, "key-unlock") }
function opts(cue, pin, uv,   s) { s = (cue ? "cue" : ""); if (pin != "") s = s (s == "" ? "" : " ") "pinverification=" pin; if (uv != "") s = s (s == "" ? "" : " ") "userverification=" uv; return s }
function words_opts(w, n, from, allow,   k, key, seen, cue, pin, uv) {
  cue = 0; pin = ""; uv = ""
  for (k = from; k <= n; k++) {
    key = w[k]; sub(/=.*/, "", key)
    if (key in seen) return "-"
    seen[key] = 1
    if (w[k] == "cue") cue = 1
    else if (w[k] == "pinverification=1" || w[k] == "pinverification=0") pin = substr(w[k], 17)
    else if (w[k] == "userverification=1" || w[k] == "userverification=0") uv = substr(w[k], 18)
    else if (!(w[k] in allow)) return "-"
  }
  return opts(cue, pin, uv)
}
function u2f_opts(l,   w, n, allow, o) {
  if (!on(l, "pam_u2f")) return "-"
  n = wds(l, w)
  if (n < 3 || w[1] != "auth" || w[2] != "sufficient" || w[3] != "pam_u2f.so") return "-"
  if (!has(l, "authfile=/etc/fido2/fido2")) return "-"
  allow["authfile=/etc/fido2/fido2"] = 1
  return words_opts(w, n, 4, allow)
}
function fb_opts(l,   w, n, allow) {
  if (!is_fb(l)) return "-"
  n = wds(l, w)
  if (n < 3 || w[1] != "auth" || w[2] != "sufficient" || w[3] != "pam_faceauth.so") return "-"
  allow["key-fallback"] = 1; allow["socket=/run/faceauth/sock"] = 1
  return words_opts(w, n, 4, allow)
}
function key_opts(l) { return is_fb(l) ? fb_opts(l) : u2f_opts(l) }
function tail_words(o,   t, n, k, s) { n = split(o, t, " "); s = ""; for (k = 1; k <= n; k++) if (t[k] != "cue") s = s " " t[k]; return s }
function fb_line(o) { return "auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback" (o == "" ? "" : " " o) }
function u2f_line(o,   s) {
  s = u2fbase
  if (o ~ /(^| )cue( |$)/) s = s " cue"
  return s " authfile=/etc/fido2/fido2" tail_words(o)
}
function plain(l) { sub(/\[success=done[ \t]authinfo_unavail=1[ \t]default=ignore\]/, "sufficient", l); return l }
function problems(n, line, out,   i, keys, m) {
  keys = 0; m = 0
  for (i = 1; i <= n; i++) if (unread(line[i])) out[++m] = line[i] " (" bad(line[i]) ")"
  for (i = 1; i <= n; i++) {
    if (is_unlock(line[i])) out[++m] = act(line[i]) " (lock-screen key-unlock does not belong in sudo or polkit-1)"
    if (!on(line[i], "pam_u2f") && !is_fb(line[i])) continue
    keys++
    if (key_opts(line[i]) == "-") out[++m] = act(line[i]) " (a word, control or key file it cannot carry)"
    else if (keys > 1) out[++m] = act(line[i]) " (a second key line)"
  }
  return m
}
function norm(l,   w, n, k, s) { n = wds(l, w); s = ""; for (k = 1; k <= n; k++) s = s (k > 1 ? " " : "") w[k]; return s }
function our_face(s) { return s ~ /^auth (sufficient|\[success=done (auth_err=die|authinfo_unavail=1) default=ignore\]) pam_faceauth\.so( |$)/ }
function odd(line, i) { return line[i] " (line " i " is not one stock Arch or Omarchy writes there, so this file is not edited)" }
function strange(n, line,   i, s, gate, prints, faces, incs) {
  gate = 0; prints = 0; faces = 0; incs = 0
  for (i = 1; i <= n; i++) {
    s = norm(line[i])
    if (s == "") continue
    if (gate && s != "auth sufficient pam_fprintd.so") return odd(line, gate)
    if (s ~ /^(account|password|session) include system-auth$/ || s == "session optional pam_systemd.so class=none") continue
    if (incs) return odd(line, i)
    if (s == "auth include system-auth") incs = 1
    else if (s == "auth [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed") gate = i
    else if (s == "auth sufficient pam_fprintd.so") { if (prints++ || faces) return odd(line, i); gate = 0 }
    else if (is_face(line[i]) && our_face(s)) faces++
    else if (key_opts(line[i]) == "-") return odd(line, i)
  }
  if (gate) return odd(line, gate)
  return incs ? "" : "no `auth include system-auth` line, which stock Arch and Omarchy always have, so this file is not edited"
}
'

# Fail (status 2, the reason on stderr) unless FILE is a regular file, or a
# link to one: a FIFO or a device would hang the read or feed it something
# that is not a stack. A NUL byte in it fails too: libpam reads a line only
# up to one, and these checks would read the rest.
pam_stack_regular() {
  if [[ ! -f $1 ]]; then
    echo "not a regular file: $1" >&2
    return 2
  fi
  pam_stack_nul_free "$1" && return 0
  echo "a NUL byte, which libpam reads a line only up to: $1" >&2
  return 2
}

# Whether FILE, a regular file, holds no NUL byte.
pam_stack_nul_free() {
  cmp -s -- "$1" <(tr -d '\000' <"$1")
}

# The stacks a pair check (pam_stack_pair_problem) has given the content a
# change would write, keyed by directory entry (pam_stack_entry), and, while
# a new stack is checked (pam_stack_check_new), that stack too. Empty
# outside those checks, so every check reads the stacks on disk; inside
# one, every read goes through pam_stack_proposed_at first.
declare -gA pam_stack_proposed=() pam_stack_removed=()
pam_stack_hit=""

# FILE's directory entry: the identity (device and inode) of the directory
# it is in, as the kernel resolves that directory (a link, then any `..`
# after it), and its own name. Any spelling of one entry (a leading `//`,
# a doubled `/`, a linked directory) gives the same key, and a hard link,
# another entry, another key. A publish (pam_stack_write's rename)
# replaces that entry.
pam_stack_entry() {
  local dir id
  dir=$(dirname -- "$1")
  [[ -d $dir ]] || return 1
  id=$(stat -L -c '%d:%i' -- "$dir" 2>/dev/null) && [[ -n $id ]] || return 1
  printf '%s/%s' "$id" "$(basename -- "$1")"
}

# Whether FILE, opened as the kernel opens it once the pair check's
# changes are written, reads a stack the check has given new content: FILE
# is that stack's entry, or a link FILE leads through, one link at a time,
# is. Returns 0 for a write, 2 for a removal (both leave the entry in
# pam_stack_hit), or 1 for no change. A name ending in `/` is never a
# stack (ENOTDIR), and nothing is proposed outside a pair check.
pam_stack_proposed_at() {
  local path=$1 hops=0 entry target
  pam_stack_hit=""
  (( ${#pam_stack_proposed[@]} || ${#pam_stack_removed[@]} )) || return 1
  while (( hops++ <= 40 )); do
    [[ $path != */ ]] || return 1
    entry=$(pam_stack_entry "$path") || return 1
    if [[ -n ${pam_stack_removed[$entry]+x} ]]; then
      pam_stack_hit=$entry
      return 2
    fi
    if [[ -n ${pam_stack_proposed[$entry]+x} ]]; then
      pam_stack_hit=$entry
      return 0
    fi
    [[ -L $path ]] || return 1
    target=$(readlink -- "$path") || return 1
    [[ $target == /* ]] || target=$(dirname -- "$path")/$target
    path=$target
  done
  return 1
}

# Whether FILE has an entry after the changes, counting dangling links
# so that a subsequent read will diagnose them.
pam_stack_exists() {
  pam_stack_proposed_at "$1" && return 0
  (( $? != 2 )) && [[ -e $1 || -L $1 ]]
}

# Print FILE as it should be, or fail (status 3, the reason on stderr)
# where the key line cannot be carried over exactly: face setup takes over
# the key lines, and never substitutes a default for a word it cannot read.
#
# face mode (LINE is the face line): every face line goes, and LINE goes
# after the last fingerprint line, or with none first, below a leading
# `#%PAM-1.0` header (so a stack setup wrote whole, LINE below its header,
# renders as it was, and stays the copy its marker kept). The stack's one
# key line, our key-fallback line or our pam_u2f line, comes out and goes
# back right below LINE as a key-fallback line with exactly its words. Any
# other pam_u2f line, a key line with a word it cannot carry, or a second
# key line fails it: face never stays below a pam_u2f line.
#
# fido2 mode: with a face line, the same rules, and with no key line yet a
# plain `cue` key-fallback line goes right below the last face line.
# Without one, our pam_u2f line goes first, below a leading header too (a
# key-fallback line left over is turned back into it, with its words),
# unless the stack has a pam_u2f line setup did not write, which is left
# alone with the rest of the file, as Omarchy has always done.
#
# unfido2 mode: every pam_u2f line and every key-fallback line goes.
#
# unface mode: every face line goes, and the one key-fallback line turns
# back into our pam_u2f line, where it was, with exactly its words; a
# key-fallback line it cannot read, or a second one, fails it.
#
# Sudo's face line in the old jump form is written back as `sufficient`.
# A change to a stack with a line or an order these edits do not know
# (`strange`) fails every mode, with that line named; a stack that needs no
# change is printed as it is. A stack that fails pam_stack_check, or whose
# includes hold a pam_faceauth or pam_u2f line
# (pam_stack_included_problem), fails every mode with status 3. Inside a
# pair check (pam_stack_pair_problem) every stack, FILE
# included, reads as that check has changed it.
pam_stack_render() {
  local file=$1 mode=$2 line=$3 u2fbase problem src=$1 content=""
  if pam_stack_proposed_at "$file"; then
    src=- content=${pam_stack_proposed[$pam_stack_hit]}
  elif (( $? == 2 )); then
    echo "$file (no such stack)" >&2
    return 3
  else
    pam_stack_regular "$file" || return
  fi
  if problem=$(pam_stack_included_problem "$file"); then
    echo "cannot change this stack: $problem" >&2
    return 3
  fi
  u2fbase=$(pam_stack_u2f_base "$file")
  LC_ALL=C awk -v mode="$mode" -v face="$line" -v u2fbase="$u2fbase" "$pam_stack_awk_lib"'
    { line[NR] = $0 }
    END {
      if ((c = conted(NR, line))) { print "cannot read a line off the allowlist (" bad(line[c]) "): " line[c] > "/dev/stderr"; exit 3 }
      faces = 0; custom = 0; fbs = 0; badfb = 0
      for (i = 1; i <= NR; i++) {
        if (is_unlock(line[i])) { print "lock-screen key-unlock does not belong in sudo or polkit-1" > "/dev/stderr"; exit 3 }
        if (is_face(line[i])) faces++
        if (on(line[i], "pam_u2f") && u2f_opts(line[i]) == "-") custom = 1
        if (is_fb(line[i])) { fbs++; if (fb_opts(line[i]) == "-") badfb = 1 }
      }
      if (mode == "fido2" && faces == 0 && custom) {
        for (i = 1; i <= NR; i++) print line[i]
        exit
      }
      if (mode == "face" || (mode == "fido2" && faces > 0)) {
        if (problems(NR, line, why)) { print "cannot take over: " why[1] > "/dev/stderr"; exit 3 }
      } else if (mode == "fido2" || mode == "unface") {
        if (badfb || fbs > 1) { print "cannot carry the key-fallback line over" > "/dev/stderr"; exit 3 }
        if (mode == "fido2" && problems(NR, line, why)) { print "cannot take over: " why[1] > "/dev/stderr"; exit 3 }
      }
      n = 0; key = ""; haskey = 0
      for (i = 1; i <= NR; i++) {
        l = line[i]
        if (mode == "unfido2") {
          if (on(l, "pam_u2f") || is_fb(l)) continue
        } else if (mode == "unface") {
          if (is_face(l)) continue
          if (is_fb(l)) { kept[++n] = u2f_line(fb_opts(l)); continue }
        } else {
          if (is_fb(l) || (on(l, "pam_u2f") && u2f_opts(l) != "-")) { haskey = 1; key = key_opts(l); continue }
          if (mode == "face" && is_face(l)) continue
        }
        if (is_face(l)) l = plain(l)
        kept[++n] = l
      }
      m = 0
      # With nothing to go after, a line goes first, but below a leading
      # #%PAM-1.0 header, so a stack setup wrote whole renders as it was.
      head = (n >= 1 && kept[1] == "#%PAM-1.0") ? 1 : 0
      if (mode == "face") {
        at = 0
        for (i = 1; i <= n; i++) if (on(kept[i], "pam_fprintd")) at = i
        if (at == 0) at = head
        for (i = 1; i <= at; i++) out[++m] = kept[i]
        out[++m] = face
        if (haskey) out[++m] = fb_line(key)
        for (i = at + 1; i <= n; i++) out[++m] = kept[i]
      } else if (mode == "fido2" && faces > 0) {
        at = 0
        for (i = 1; i <= n; i++) if (is_face(kept[i])) at = i
        for (i = 1; i <= at; i++) out[++m] = kept[i]
        out[++m] = fb_line(haskey ? key : "cue")
        for (i = at + 1; i <= n; i++) out[++m] = kept[i]
      } else if (mode == "fido2") {
        for (i = 1; i <= head; i++) out[++m] = kept[i]
        out[++m] = u2f_line(haskey ? key : "cue")
        for (i = head + 1; i <= n; i++) out[++m] = kept[i]
      } else {
        for (i = 1; i <= n; i++) out[++m] = kept[i]
      }
      same = (m == NR)
      for (i = 1; same && i <= m; i++) same = (out[i] == line[i])
      if (!same && (unknown = strange(NR, line)) != "") { print "cannot change this stack: " unknown > "/dev/stderr"; exit 3 }
      for (i = 1; i <= m; i++) print out[i]
    }
  ' "$src" <<<"$content"
}

# Every key line in FILE face setup cannot take over exactly (a word,
# control or key file it cannot carry, or a second key line), and every
# line off the allowlist, one per line of output with the reason. Returns 1 when
# there is none. A FILE it cannot read (not a regular file, unreadable, or
# one awk fails on) is a problem too, never none.
pam_stack_key_problem() {
  local status=0 src=$1 content=""
  if pam_stack_proposed_at "$1"; then
    src=- content=${pam_stack_proposed[$pam_stack_hit]}
  elif (( $? == 2 )); then
    echo "$1 (no such stack)"
    return 0
  elif [[ ! -f $1 || ! -r $1 ]]; then
    echo "$1 (not a regular file it can read)"
    return 0
  elif ! pam_stack_nul_free "$1"; then
    echo "$1 (a NUL byte, which libpam reads a line only up to)"
    return 0
  fi
  LC_ALL=C awk "$pam_stack_awk_lib"'
    { line[NR] = $0 }
    END { m = problems(NR, line, why); for (i = 1; i <= m; i++) print why[i]; exit (m ? 0 : 1) }
  ' "$src" <<<"$content" || status=$?
  if (( status > 1 )); then
    echo "$1 (a stack it cannot read)"
    return 0
  fi
  return "$status"
}

# The auth lines in each FILE that sign in by KIND, one per line of output
# with the file and line number: `fido2` for pam_u2f and key-fallback lines,
# `face` for consent and look lines. A removal that stops shows these, so
# it never reads as done while one stays.
pam_stack_active_lines() {
  local kind=$1 file
  shift
  for file in "$@"; do
    [[ -f $file && -r $file ]] || continue
    LC_ALL=C awk -v kind="$kind" "$pam_stack_awk_lib"'
      (kind == "face" && is_face($0)) || (kind == "fido2" && (is_fb($0) || on($0, "pam_u2f"))) { print FNR ": " $0 }
    ' "$file" | while IFS= read -r line; do printf '%s line %s\n' "$file" "$line"; done
  done
}

# Whether NEW is OLD with only the intended move made: every line that is
# neither pam_faceauth's nor pam_u2f's kept, in its order; every such line
# in NEW one that OLD had (a face line read in its plain form), LINE, or a
# key line in our form; the key line carried over with exactly the words
# it had; and per mode, one face line (LINE) with at most one key-fallback
# line right below it (face), our key-fallback line right below the last
# face line or a pam_u2f line where there is no face line (fido2), no key
# line at all (unfido2), or no face or key-fallback line (unface). OLD or
# NEW with a line off the allowlist never passes, and neither does a change
# to or into a stack these edits do not know (`strange`).
pam_stack_landed() {
  local mode=$1 line=$2 old=$3 new=$4 file=$5 u2fbase
  pam_stack_included_problem "$file" >/dev/null && return 1
  u2fbase=$(pam_stack_u2f_base "$file")
  LC_ALL=C awk -v mode="$mode" -v face="$line" -v u2fbase="$u2fbase" "$pam_stack_awk_lib"'
    function rest(a, n, r,   i, k) { k = 0; for (i = 1; i <= n; i++) if (!on(a[i], "pam_faceauth") && !on(a[i], "pam_u2f")) r[++k] = a[i]; return k }
    is_unlock($0) { unlock = 1 }
    FNR == NR { o[FNR] = $0; no = FNR; next }
    { w[FNR] = $0; nw = FNR }
    END {
      if (unlock || conted(no, o) || conted(nw, w)) exit 1
      changed = (no != nw)
      for (i = 1; !changed && i <= no; i++) changed = (o[i] != w[i])
      if (changed && (strange(no, o) != "" || strange(nw, w) != "")) exit 1
      a = rest(o, no, r1); b = rest(w, nw, r2)
      if (a != b) exit 1
      for (i = 1; i <= a; i++) if (r1[i] != r2[i]) exit 1
      okeys = 0; oopts = ""
      for (i = 1; i <= no; i++) {
        seen[o[i]] = 1; seen[plain(o[i])] = 1
        if (is_fb(o[i]) || (on(o[i], "pam_u2f") && u2f_opts(o[i]) != "-")) { okeys++; oopts = key_opts(o[i]) }
      }
      faces = 0; fbs = 0; u2fs = 0; last = 0; fbat = 0; nkeys = 0; nopts = ""
      for (i = 1; i <= nw; i++) {
        l = w[i]
        if (is_face(l)) { faces++; last = i; if (mode == "face" && l != face) exit 1 }
        if (is_fb(l)) { fbs++; fbat = i; if (fb_opts(l) == "-") exit 1 }
        if (on(l, "pam_u2f")) u2fs++
        if (is_fb(l) || (on(l, "pam_u2f") && u2f_opts(l) != "-")) { nkeys++; nopts = key_opts(l) }
        if ((on(l, "pam_faceauth") || on(l, "pam_u2f")) && !(l in seen) && !(mode == "face" && l == face) && !(is_fb(l) && fb_opts(l) != "-") && u2f_opts(l) == "-") exit 1
      }
      if (mode != "unfido2" && okeys == 1 && (nkeys != 1 || nopts != oopts)) exit 1
      if (mode == "face" && (faces != 1 || fbs > 1 || (fbs == 1 && fbat != last + 1))) exit 1
      if (mode == "fido2" && faces > 0 && (fbs != 1 || fbat != last + 1)) exit 1
      if (mode == "fido2" && faces == 0 && u2fs == 0) exit 1
      if (mode == "unfido2" && (fbs > 0 || u2fs > 0)) exit 1
      if (mode == "unface" && (faces > 0 || fbs > 0)) exit 1
      exit 0
    }
  ' <(printf '%s\n' "$old") <(printf '%s\n' "$new")
}

# Replace FILE with CONTENT in one step: `sudo install` writes it from stdin
# into a root-created stage of its own beside FILE, the stage is compared
# with CONTENT, and it is renamed over FILE, so the stack is the old one or
# the new one and never half of either, no file the user owns is ever
# installed, and no other run's stage is ever taken for this one's.
pam_stack_write() {
  local file=$1 content=$2 stage prefix="${1%/*}/.${1##*/}.omarchy."
  stage=$(sudo mktemp "${prefix}XXXXXX") || return 1
  if [[ $stage == "$prefix"?????? && ${stage#"$prefix"} =~ ^[[:alnum:]]{6}$ ]] &&
    printf '%s\n' "$content" | sudo install -m 644 -o root -g root -T /dev/stdin "$stage" &&
    printf '%s\n' "$content" | sudo cmp -s - "$stage" &&
    sudo mv -Tf -- "$stage" "$file"; then
    return 0
  fi
  [[ $stage == "$prefix"?????? ]] && sudo rm -f -- "$stage"
  return 1
}

# The one lock every PAM edit of these scripts takes, whoever runs them: a
# file in /run, where only root creates files, made by root on first use,
# root:wheel and 0640 whatever the umask, and checked to be so on every use
# (put right when it is not). Wheel opens it read-only, which is all flock
# needs, so two runs, from one account or two, never read, render and
# publish over each other, and no account outside wheel can hold it.
pam_stack_lock=/run/omarchy-pam-stack.lock

pam_stack_lock_ok() {
  [[ -f $pam_stack_lock && ! -L $pam_stack_lock && $(stat -c '%u:%G:%a' -- "$pam_stack_lock" 2>/dev/null) == "0:wheel:640" ]]
}

# Run a command with Omarchy's PAM edits serialized machine-wide: one read,
# render and publish at a time, a file's creation and removal included.
pam_stack_locked() {
  local lock_fd status=0
  if [[ ! -e $pam_stack_lock && ! -L $pam_stack_lock ]]; then
    # Made private first (sudo keeps the stricter of the two umasks), so no
    # other account can open it before it is root:wheel 0640 below.
    (umask 077 && sudo touch "$pam_stack_lock") || return 2
  fi
  if ! pam_stack_lock_ok; then
    [[ -f $pam_stack_lock && ! -L $pam_stack_lock ]] || return 2
    sudo chown root:wheel "$pam_stack_lock" && sudo chmod 0640 "$pam_stack_lock" || return 2
    pam_stack_lock_ok || return 2
  fi
  exec {lock_fd}<"$pam_stack_lock" || return 2
  if ! flock -w 60 "$lock_fd"; then
    exec {lock_fd}<&-
    return 2
  fi
  "$@" || status=$?
  exec {lock_fd}<&-
  return "$status"
}

# Whether FILE needs a change in MODE (0 when it does).
# A stack the render cannot carry over counts as needing a change, so the
# caller's pam_stack_place fails with 2 rather than pass it by.
pam_stack_needed() {
  local file=$1 mode=$2 line=$3 new
  new=$(pam_stack_render "$file" "$mode" "$line" 2>/dev/null) || return 0
  [[ $new != "$(<"$file")" ]]
}

pam_stack_place_locked() {
  local file=$1 mode=$2 line=$3 old new
  pam_stack_regular "$file" || return 2
  old=$(<"$file")
  new=$(pam_stack_render "$file" "$mode" "$line" 2>/dev/null) || return 2
  [[ $new != "$old" ]] || return 1
  pam_stack_landed "$mode" "$line" "$old" "$new" "$file" || return 2
  pam_stack_write "$file" "$new" || return 2
}

# Put LINE (face mode) or our key line (fido2 mode) in place in FILE, or
# take every key line (unfido2 mode) or every face line (unface mode) out.
# Returns 1 when the file needed no change, and 2, with the file left as it
# was, when the change did not come out as intended or could not be
# written.
pam_stack_place() {
  pam_stack_locked pam_stack_place_locked "$@"
}

# Create FILE as CONTENT, under the lock, unless it exists by then; when it
# does, put LINE in place in it as pam_stack_place would (MODE and LINE as
# there), which refuses anything but a regular file, so a FIFO is never
# taken for a missing file and written over. A new stack is checked first
# as an edit would check it (pam_stack_new_problem): CONTENT and every
# stack it would include (system-auth) must fit the allowlist, and none of
# those may hold a pam_faceauth or pam_u2f line; otherwise nothing is
# written. Returns 0 for a file created, and pam_stack_place's codes
# otherwise.
pam_stack_create_locked() {
  local file=$1 content=$2 mode=$3 line=$4 problem
  if [[ -e $file || -L $file ]]; then
    pam_stack_place_locked "$file" "$mode" "$line"
    return
  fi
  if problem=$(pam_stack_new_problem "$file" "$content"); then
    echo "cannot create $file: $problem" >&2
    return 2
  fi
  pam_stack_write "$file" "$content" || return 2
}

pam_stack_create() {
  pam_stack_locked pam_stack_create_locked "$@"
}

# Write FILE, a stack these scripts own whole (a lock screen's), as
# CONTENT, under the lock the caller holds. Right before it is published,
# CONTENT is checked as a new stack (pam_stack_new_problem): FILE must hold
# nothing yet or a regular file, CONTENT and every stack it would include
# (system-local-login, and what that includes, FILE read as CONTENT) must
# fit the allowlist, and no stack it includes for auth may hold a
# pam_faceauth or pam_u2f line. Otherwise nothing is written and it
# returns 2, the reason on stderr; 2 too for a write that fails.
pam_stack_publish_locked() {
  local problem
  if problem=$(pam_stack_new_problem "$1" "$2"); then
    echo "cannot write $1: $problem" >&2
    return 2
  fi
  pam_stack_write "$1" "$2" || return 2
}

# Remove FILE, under the lock. Returns 1 when there was nothing to remove.
pam_stack_remove_locked() {
  [[ -e $1 || -L $1 ]] || return 1
  sudo rm -f -- "$1" || return 2
}

pam_stack_remove() {
  pam_stack_locked pam_stack_remove_locked "$@"
}

# The lock screen's key lane, omarchy-lock-fido2 (shell/plugins/lock/
# Service.qml): the face daemon's own key check, through pam_faceauth's
# key-unlock line, closed by pam_deny like the face lane, and never a
# pam_u2f line. The daemon asks the key, on the policy of sudo's key line
# and never for a PIN, only while the session is locked, and from the lock
# screen's first ask until it sees the unlock keeps the face window and the
# stacks' key lines off the key, so a touch while locked can only unlock.
# The lock screen shows the lane only when the daemon says it is there.
pam_stack_key_lane_stack='#%PAM-1.0
auth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock key-unlock
auth       required                    pam_deny.so
account    include                     system-local-login'

# The pair check and the locked edit decide from the same stacks. Return
# 0 to write the key lane, 1 to remove it and 2 if any read failed.
pam_stack_wants_key_lane() {
  local face=$1 sudo_stack=$2 polkit_stack=$3 fb=0 u2f=0 polkit_u2f=0
  pam_stack_exists "$face" || return 1
  [[ -n $pam_stack_hit || -f $face ]] || return 1
  pam_stack_has_line "$sudo_stack" pam_faceauth key-fallback || fb=$?
  pam_stack_has_line "$sudo_stack" pam_u2f || u2f=$?
  pam_stack_has_line "$polkit_stack" pam_u2f || polkit_u2f=$?
  (( fb == 2 || u2f == 2 || polkit_u2f == 2 )) && return 2
  (( fb == 0 && u2f == 1 && polkit_u2f == 1 ))
}

# Publish only when face is set up and the key goes through the daemon.
# A stack we cannot read leaves the lane as it is.
pam_stack_key_lane_locked() {
  local lane=$1
  if pam_stack_wants_key_lane "$2" "$3" "$4"; then
    [[ -f $lane && ! -L $lane && $(<"$lane") == "$pam_stack_key_lane_stack" ]] && return 1
    pam_stack_publish_locked "$lane" "$pam_stack_key_lane_stack" || return 2
    return 0
  elif (( $? == 2 )); then
    return 2
  fi
  pam_stack_remove_locked "$lane"
}

pam_stack_key_lane() {
  pam_stack_locked pam_stack_key_lane_locked "$@"
}

# What FILE's key line asks of the key beyond Omarchy's own line, as the
# words to add to it (`pinverification=` and `userverification=`, each as
# the line has it, =0 or =1, or not at all). The key line is our
# key-fallback line while face is set up, else the pam_u2f line, and there
# must be exactly one of them and no pam_u2f line beside a key-fallback
# line. Fails, with the reason on stdout, for no key line, more than one,
# or one the scripts cannot carry: the same policy the daemon reads
# (faceauth doctor's key rows). A FILE that is not a regular file, or one
# that fails pam_stack_check, fails the same way.
pam_stack_u2f_extras() {
  if ! pam_stack_regular "$1"; then
    echo "a stack that is not a regular file"
    return 1
  fi
  if ! pam_stack_check "$1" 2>/dev/null; then
    echo "a stack off the allowlist ($pam_stack_where), which it cannot read"
    return 1
  fi
  LC_ALL=C awk "$pam_stack_awk_lib"'
    is_unlock($0) { unlock = 1 }
    unread($0) { c = 1 }
    is_fb($0) { fbs++; fl = $0 }
    on($0, "pam_u2f") { u2fs++; ul = $0 }
    END {
      if (unlock) { print "a lock-screen key-unlock line in sudo or polkit-1"; exit 1 }
      if (c) { print "a line off the allowlist, which it cannot read"; exit 1 }
      if (fbs && u2fs) { print "a pam_u2f line beside the key-fallback line"; exit 1 }
      if (fbs + u2fs != 1) { print (fbs + u2fs ? "more than one key line" : "no FIDO2 line"); exit 1 }
      o = fbs ? fb_opts(fl) : u2f_opts(ul)
      if (o == "-") { l = fbs ? fl : ul; print "a key line it cannot carry (" act(l) ")"; exit 1 }
      sub(/^cue ?/, "", o)
      print o
    }
  ' "$1"
}

# The one check every caller runs on a stack before anything else, and
# every edit again right before it writes: whether FILE, and every stack
# it includes or substacks, followed as libpam follows them, fits the
# allowlist (`bad` in pam_stack_awk_lib). Returns 0 when it does, and 1,
# with the stack (and line) and the reason on stderr and the stack in
# pam_stack_where, when it does not. CONFDIR, libpam's config directory,
# where a bare include name is looked up whichever stack names it, is
# FILE's own directory unless given. A stack it reaches must exist, be a
# regular file (or a link to one) it can read and hold no NUL byte; an
# include of any type is followed (libpam reads the included stack for
# that type's lines, and every line of it must fit all the same); a stack
# that includes itself, directly or through others, however it is spelled
# (a bare name, an absolute path, a link: stacks are compared by device
# and inode), is refused, and so is one more than
# pam_stack_include_depth stacks deep, counting FILE: libpam 1.7.3 aborts
# a stack that reaches a 17th (include level 16), which the test suite
# pins against the real library. Each stack is read once per check
# however many stacks include it, and how deep it reaches is kept, so a
# second way in deeper than the first is still held to the limit.
pam_stack_include_depth=16
pam_stack_where=""

pam_stack_check() {
  local -A pam_stack_mark=() pam_stack_tall=()
  local pam_stack_confdir=${2:-} pam_stack_h=0
  [[ -n $pam_stack_confdir ]] || pam_stack_confdir=$(dirname -- "$1")
  pam_stack_where=""
  pam_stack_check_in "$1" 0
}

# pam_stack_check for a stack about to be written as FILE with CONTENT,
# new or in place of the stack there: CONTENT must fit the allowlist, and
# so must every stack it would include, looked up from FILE's directory,
# each read as it would stand once FILE is written. FILE itself is then
# CONTENT, by any name the kernel would follow to the entry the write
# replaces (pam_stack_proposed_at), so a stack that would include it is an
# include loop, never a read of the old file; a hard link to the old file
# is another stack, which the write leaves as it was.
pam_stack_check_new() {
  local -A pam_stack_mark=() pam_stack_tall=() pam_stack_outer=() outer_removed=()
  local pam_stack_confdir pam_stack_h=0 out status=0 entry k
  pam_stack_confdir=$(dirname -- "$1")
  pam_stack_where=""
  out=$(pam_stack_scan "" <<<"$2") || status=$?
  if (( status != 0 )); then
    pam_stack_refuse "$1" "$(pam_stack_scan_reason "$out" "$status")"
    return
  fi
  if ! entry=$(pam_stack_entry "$1"); then
    pam_stack_refuse "$1" "its directory cannot be read"
    return
  fi
  # The stacks a pair check has proposed, and FILE as CONTENT, open while
  # the stacks it includes are followed.
  for k in "${!pam_stack_proposed[@]}"; do pam_stack_outer[$k]=${pam_stack_proposed[$k]}; done
  for k in "${!pam_stack_removed[@]}"; do outer_removed[$k]=1; done
  local -A pam_stack_proposed=() pam_stack_removed=()
  for k in "${!outer_removed[@]}"; do pam_stack_removed[$k]=1; done
  for k in "${!pam_stack_outer[@]}"; do pam_stack_proposed[$k]=${pam_stack_outer[$k]}; done
  unset 'pam_stack_removed[$entry]'
  pam_stack_proposed[$entry]=$2
  pam_stack_mark[new:$entry]=open
  pam_stack_follow "$1" 0 "$out"
}

pam_stack_refuse() {
  pam_stack_where=$1
  echo "$1 ($2)" >&2
  return 1
}

# The awk pass pam_stack_check runs on one stack (FILE, or stdin for ""):
# each include's type and target, one per line, and exit 0; or, for the
# first line off the allowlist, its number and the reason, and exit 3.
pam_stack_scan_prog='
  { r = bad($0); if (r != "") { print NR "\t" r; exit 3 } }
  {
    n = wds($0, w); t = tolower(w[1]); sub(/^-/, "", t); c = tolower(w[2])
    if (n >= 3 && (c == "include" || c == "substack")) print t "\t" w[3]
    delete w
  }
'

pam_stack_scan() {
  if [[ -n $1 ]]; then
    LC_ALL=C awk "$pam_stack_awk_lib$pam_stack_scan_prog" "$1"
  else
    LC_ALL=C awk "$pam_stack_awk_lib$pam_stack_scan_prog"
  fi
}

pam_stack_scan_reason() {
  if (( $2 == 3 )) && [[ $1 == *$'\t'* ]]; then
    echo "line ${1%%$'\t'*}: ${1#*$'\t'}"
  else
    echo "a stack it cannot read"
  fi
}

pam_stack_check_in() {
  local file=$1 depth=$2 id out status=0 key=""
  # A stack a pair check has given new content is read as that content,
  # a regular file once written, under an identity of its own: the write
  # replaces its entry, so another name for the old file (a hard link)
  # is another stack from then on.
  if pam_stack_proposed_at "$file"; then
    key=$pam_stack_hit id="new:$pam_stack_hit"
  elif (( $? == 2 )) || [[ ! -e $file && ! -L $file ]]; then
    pam_stack_refuse "$file" "no such stack"
    return
  elif [[ ! -f $file ]]; then
    pam_stack_refuse "$file" "not a regular file"
    return
  elif [[ ! -r $file ]] || ! id=$(stat -L -c '%d:%i' -- "$file" 2>/dev/null) || [[ -z $id ]]; then
    pam_stack_refuse "$file" "not readable"
    return
  fi
  case ${pam_stack_mark[$id]:-} in
    open)
      pam_stack_refuse "$file" "an include loop: it includes itself, directly or through another stack"
      return
      ;;
    done)
      if (( depth + pam_stack_tall[$id] > pam_stack_include_depth )); then
        pam_stack_refuse "$file" "deeper than libpam's limit of $pam_stack_include_depth stacks"
        return
      fi
      pam_stack_h=${pam_stack_tall[$id]}
      return 0
      ;;
  esac
  if (( depth >= pam_stack_include_depth )); then
    pam_stack_refuse "$file" "deeper than libpam's limit of $pam_stack_include_depth stacks"
    return
  fi
  if [[ -n $key ]]; then
    out=$(pam_stack_scan "" <<<"${pam_stack_proposed[$key]}") || status=$?
  elif ! pam_stack_nul_free "$file"; then
    pam_stack_refuse "$file" "a NUL byte, which libpam reads a line only up to"
    return
  else
    out=$(pam_stack_scan "$file") || status=$?
  fi
  if (( status != 0 )); then
    pam_stack_refuse "$file" "$(pam_stack_scan_reason "$out" "$status")"
    return
  fi
  pam_stack_mark[$id]=open
  pam_stack_follow "$file" "$depth" "$out" || return
  pam_stack_mark[$id]=done
  pam_stack_tall[$id]=$pam_stack_h
}

# Check every include in OUT (pam_stack_scan's lines) of the stack at
# DEPTH, and leave in pam_stack_h how many stacks deep it reaches,
# counting itself.
pam_stack_follow() {
  local depth=$2 type target tall=1
  while IFS=$'\t' read -r type target; do
    [[ -n $target ]] || continue
    [[ $target == /* ]] || target=$pam_stack_confdir/$target
    pam_stack_check_in "$target" $((depth + 1)) || return
    (( pam_stack_h + 1 > tall )) && tall=$((pam_stack_h + 1))
  done <<<"$3"
  pam_stack_h=$tall
}

# Whether the stack FILE has an active auth line whose module field is
# MOD.so (as `on` reads it), with WORD among its words when WORD is given,
# as Linux-PAM runs the stack: an auth line whose control is `include` or
# `substack` runs the stack it names (a bare name in FILE's directory,
# libpam's config directory, or an absolute path), so that stack is read
# the same way. Returns 0 when it does, 1 when it certainly does not (or
# FILE does not exist at all), and 2 when it cannot tell: FILE fails
# pam_stack_check, so nothing in it, or in a stack it includes, is taken
# at face value. pam_stack_where then names the stack the line was found
# in (for 0) or the one pam_stack_check refused (for 2). Each stack is
# read once however many stacks include it.
pam_stack_has_line() {
  local pam_stack_own=${pam_stack_own:-1} pam_stack_confdir
  local -A pam_stack_seen=()
  pam_stack_where=""
  pam_stack_exists "$1" || return 1
  pam_stack_check "$1" 2>/dev/null || return 2
  pam_stack_confdir=$(dirname -- "$1")
  pam_stack_find "$1" "$2" "${3:-}" "$pam_stack_own"
}

# pam_stack_has_line, counting only the lines of the stacks FILE includes,
# never FILE's own.
pam_stack_included_line() {
  pam_stack_own=0 pam_stack_has_line "$@"
}

# One stack's pass of that walk (FILE, or stdin without one): the target of
# each auth include or substack, one per line, and 0 when the stack's own
# lines (counted when OWN is 1) hold an auth line of MOD, with WORD when
# given; 1 when they do not. A line with key-unlock is a lock screen's, so
# WORD key-fallback never finds it, whatever else it carries (`is_fb`).
pam_stack_find_awk() {
  LC_ALL=C awk -v mod="$1" -v word="$2" -v own="$3" "$pam_stack_awk_lib"'
    own && on($0, mod) && (word == "" || (word == "key-fallback" ? is_fb($0) : has($0, word))) { found = 1 }
    {
      n = wds($0, w); t = tolower(w[1]); sub(/^-/, "", t); c = tolower(w[2])
      if (n >= 3 && t == "auth" && (c == "include" || c == "substack")) print w[3]
      delete w
    }
    END { exit(found ? 0 : 1) }
  ' "${@:4}"
}

# pam_stack_has_line's walk, on a stack pam_stack_check passed: FILE (or
# stdin for "", a stack not yet written), its lines counted when OWN is 1.
pam_stack_find() {
  local file=$1 mod=$2 word=$3 own=$4 id out status=0 target rc key=""
  if [[ -n $file ]]; then
    if pam_stack_proposed_at "$file"; then
      key=$pam_stack_hit id="new:$pam_stack_hit"
    elif (( $? == 2 )); then
      pam_stack_where=$file
      return 2
    else
      id=$(stat -L -c '%d:%i' -- "$file" 2>/dev/null) || { pam_stack_where=$file; return 2; }
    fi
    [[ -z ${pam_stack_seen[$id]+x} ]] || return 1
    pam_stack_seen[$id]=1
  fi
  if [[ -n $key ]]; then
    out=$(pam_stack_find_awk "$mod" "$word" "$own" <<<"${pam_stack_proposed[$key]}") || status=$?
  else
    out=$(pam_stack_find_awk "$mod" "$word" "$own" ${file:+"$file"}) || status=$?
  fi
  if (( status == 0 )); then
    pam_stack_where=${file:-$pam_stack_where}
    return 0
  fi
  if (( status != 1 )); then
    pam_stack_where=${file:-$pam_stack_where}
    return 2
  fi
  while IFS= read -r target; do
    [[ -n $target ]] || continue
    [[ $target == /* ]] || target=$pam_stack_confdir/$target
    rc=0
    pam_stack_find "$target" "$mod" "$word" 1 || rc=$?
    (( rc == 1 )) || return "$rc"
  done <<<"$out"
  return 1
}

# What stops these edits from changing FILE, named on stdout with the
# reason: FILE, or a stack it includes, off the allowlist (pam_stack_check),
# or a stack it includes or substacks that holds a pam_faceauth or pam_u2f
# auth line, which no edit here would see or change. Returns 1 when there
# is none, or no FILE at all. Arch's `auth include system-auth`, with
# neither module in system-auth, has none.
pam_stack_included_problem() {
  local mod status err
  pam_stack_exists "$1" || return 1
  if ! err=$(pam_stack_check "$1" 2>&1); then
    echo "$err"
    return 0
  fi
  for mod in pam_faceauth pam_u2f; do
    status=0
    pam_stack_included_line "$1" "$mod" || status=$?
    if (( status == 0 )); then
      echo "$pam_stack_where (an included stack with a $mod line, which only the stack itself may hold here)"
      return 0
    fi
    if (( status != 1 )); then
      echo "${pam_stack_where:-$1} (a stack it cannot read)"
      return 0
    fi
  done
  return 1
}

# pam_stack_included_problem for a stack about to be written whole as FILE
# with CONTENT: whatever is at FILE must be nothing yet or a regular file
# (or a link to one), which the write's rename can replace; CONTENT and
# every stack it would include must fit the allowlist (pam_stack_check_new,
# FILE read as CONTENT); and no stack it would include may hold a
# pam_faceauth or pam_u2f auth line. Named on stdout; returns 1 when there
# is none.
pam_stack_new_problem() {
  local mod status err pam_stack_confdir
  local -A pam_stack_seen=()
  if [[ -e $1 || -L $1 ]] && [[ ! -f $1 ]]; then
    echo "$1 (not a regular file, which the write cannot replace)"
    return 0
  fi
  if ! err=$(pam_stack_check_new "$1" "$2" 2>&1); then
    echo "$err"
    return 0
  fi
  pam_stack_confdir=$(dirname -- "$1")
  for mod in pam_faceauth pam_u2f; do
    pam_stack_seen=()
    pam_stack_where=""
    status=0
    pam_stack_find "" "$mod" "" 0 <<<"$2" || status=$?
    if (( status == 0 )); then
      echo "$pam_stack_where (a stack the new $1 would include, with a $mod line, which only the stack itself may hold here)"
      return 0
    fi
    if (( status != 1 )); then
      echo "${pam_stack_where:-$1} (a stack it cannot read)"
      return 0
    fi
  done
  return 1
}

# What stops a setup or a removal from changing sudo and polkit-1 as a
# pair, found before anything is installed or written: each change made as
# the write path makes it, in its order, every check reading the stacks as
# the steps before it leave them, then the stacks as they would stand held
# to the checks the next run makes first. Nothing is written.
#
#   pam_stack_pair_problem SUDO SUDO_MODE SUDO_LINE \
#     POLKIT POLKIT_MODE POLKIT_LINE POLKIT_NEW [FILE CONTENT | --key-lane LANE FACE]...
#
# SUDO, where it is there, is rendered in SUDO_MODE with SUDO_LINE
# (pam_stack_render) and, where that changes it, compared with what it was
# (pam_stack_landed), as pam_stack_place does; then POLKIT the same way,
# or, where it is not there and POLKIT_NEW is given, checked as a new
# stack of that content (pam_stack_new_problem), as pam_stack_create does.
# A stack a step changes reads as changed from then on, by any name the
# kernel would follow to it (pam_stack_proposed_at), so a polkit-1 that
# includes sudo is checked against the sudo the first step would write,
# as the write path would check it. Then each stack, as it would stand,
# must pass pam_stack_check and pam_stack_included_problem (a sudo that
# includes polkit-1 is held to the polkit-1 the second step would write),
# and after a setup (face or fido2 mode) hold no key line a setup could
# not take over (pam_stack_key_problem; after FIDO2 setup only where a
# consent line is, as its own check reads them). A lock stack's CONTENT
# is a write when nonempty and a removal otherwise. Decide --key-lane
# after the preceding changes. Check each service against the final
# entries, including links left in place, and each lock write as a new
# stack. Print the first problem, or return 1 when there is none.
pam_stack_pair_problem() {
  local -A pam_stack_proposed=() pam_stack_removed=() locks=()
  local sudo_stack=$1 polkit=$4 create=$7 file mode line old new why problem entry status i
  local -a steps=("$1" "$2" "$3" "$4" "$5" "$6") stacks=() modes=() expected=()
  for (( i = 0; i < 6; i += 3 )); do
    file=${steps[i]} mode=${steps[i + 1]} line=${steps[i + 2]}
    if ! pam_stack_exists "$file"; then
      [[ $file == "$polkit" && -n $create ]] || continue
      if problem=$(pam_stack_new_problem "$file" "$create"); then
        echo "$file (it cannot be created: $problem)"
        return 0
      fi
      old="" new=$create
    else
      if [[ -n $pam_stack_hit ]]; then
        old=${pam_stack_proposed[$pam_stack_hit]}
      elif ! why=$(pam_stack_regular "$file" 2>&1); then
        echo "$file ($why)"
        return 0
      else
        old=$(<"$file")
      fi
      if ! new=$(pam_stack_render "$file" "$mode" "$line" 2>/dev/null); then
        why=$(pam_stack_render "$file" "$mode" "$line" 2>&1 >/dev/null) || true
        echo "$file (the change cannot be made: ${why:-a stack it cannot read})"
        return 0
      fi
      if [[ $new != "$old" ]] && ! pam_stack_landed "$mode" "$line" "$old" "$new" "$file"; then
        echo "$file (the change would not come out as intended)"
        return 0
      fi
    fi
    # Only a write replaces the stack's entry; one left as it was keeps
    # its identity.
    if [[ $new != "$old" || ! -e $file ]]; then
      if ! entry=$(pam_stack_entry "$file"); then
        echo "$file (its directory cannot be read)"
        return 0
      fi
      unset 'pam_stack_removed[$entry]'
      pam_stack_proposed[$entry]=$new
    fi
    stacks+=("$file") modes+=("$mode") expected+=("$new")
  done
  shift 7
  while (( $# )); do
    if (( $# < 2 )) || [[ $1 == --key-lane && $# == 2 ]]; then
      echo "$1 (incomplete lock stack change)"
      return 0
    fi
    if [[ $1 == --key-lane ]]; then
      file=$2 new=""
      if pam_stack_wants_key_lane "$3" "$sudo_stack" "$polkit"; then
        new=$pam_stack_key_lane_stack
      elif (( $? == 2 )); then
        echo "$file (cannot decide the key lane from $sudo_stack and $polkit)"
        return 0
      fi
      shift 3
    else
      file=$1 new=$2
      shift 2
    fi
    if ! entry=$(pam_stack_entry "$file"); then
      echo "$file (its directory cannot be read)"
      return 0
    fi
    if [[ -z $new ]]; then
      if [[ -e $file && ! -L $file && ! -f $file ]]; then
        echo "$file (not a regular file or symlink, so it cannot be removed)"
        return 0
      fi
      if [[ -e $file || -L $file || -n ${pam_stack_proposed[$entry]+x} ]]; then
        unset 'pam_stack_proposed[$entry]' 'locks[$entry]'
        pam_stack_removed[$entry]=1
      fi
    else
      if [[ ( -e $file || -L $file ) && ! -f $file ]]; then
        echo "$file (it cannot be written: $file (not a regular file, which the write cannot replace))"
        return 0
      fi
      unset 'pam_stack_removed[$entry]'
      pam_stack_proposed[$entry]=$new
      locks[$entry]=$file
    fi
  done
  for i in "${!stacks[@]}"; do
    file=${stacks[i]} mode=${modes[i]}
    if pam_stack_proposed_at "$file"; then
      if [[ ${pam_stack_proposed[$pam_stack_hit]} != "${expected[i]}" ]]; then
        echo "$file (a later write would change the stack its link resolves to)"
        return 0
      fi
    elif (( $? == 2 )); then
      echo "$file (no such stack after its target is removed)"
      return 0
    fi
    if ! why=$(pam_stack_check "$file" 2>&1); then
      echo "$file (once both stacks are changed: $why)"
      return 0
    fi
    if problem=$(pam_stack_included_problem "$file"); then
      echo "$file (once both stacks are changed: $problem)"
      return 0
    fi
    [[ $mode == face || $mode == fido2 ]] || continue
    status=0
    [[ $mode == face ]] || pam_stack_has_line "$file" pam_faceauth consent || status=$?
    if (( status == 2 )); then
      echo "$file (once both stacks are changed: a stack it cannot read)"
      return 0
    fi
    if (( status == 0 )) && problem=$(pam_stack_key_problem "$file"); then
      echo "$file (once both stacks are changed: ${problem//$'\n'/; })"
      return 0
    fi
  done
  for entry in "${!locks[@]}"; do
    file=${locks[$entry]}
    if problem=$(pam_stack_new_problem "$file" "${pam_stack_proposed[$entry]}"); then
      echo "$file (it cannot be written: $problem)"
      return 0
    fi
  done
  return 1
}

# Whether FILE has an active pam_u2f or pam_faceauth key-fallback line,
# ignoring full-line and inline comments, with pam_stack_has_line's codes.
pam_stack_has_fido2() {
  local u2f=0 fb=0
  pam_stack_has_line "$1" pam_u2f || u2f=$?
  pam_stack_has_line "$1" pam_faceauth key-fallback || fb=$?
  (( u2f == 0 || fb == 0 )) && return 0
  (( u2f == 2 || fb == 2 )) && return 2
  return 1
}
