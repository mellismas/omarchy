#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

remove="$ROOT/bin/omarchy-security-fido2"

test_tmp=$(mktemp -d)
stub_bin="$test_tmp/bin"
calls="$test_tmp/calls.log"
authdir="$test_tmp/etc-fido2"
elsewhere="$test_tmp/elsewhere"
pamd="$test_tmp/pam.d"
lock_pam="$pamd/omarchy-lock-fido2"
remove_copy="$test_tmp/remove.sh"
mkdir -p "$stub_bin" "$pamd"
# The stacks here include system-auth, and the PAM edits refuse a stack
# whose includes they cannot read, so the scratch tree has one, as a
# machine does, with no line of a module the edits manage.
printf '#%%PAM-1.0\nauth       [success=1 default=bad]     pam_unix.so          try_first_pass nullok\nauth       required                    pam_deny.so\naccount    required                    pam_unix.so\n' >"$pamd/system-auth"

cleanup() {
  rm -rf "$test_tmp"
  return 0
}
trap cleanup EXIT

# The same seam the setup and migration suites use: the removal deletes an
# absolute path no unprivileged suite can own, and an environment override in
# the shipped command would hand a privileged rm -rf an operand the caller
# chooses. Retarget a copy instead, and fail if the path is not named exactly
# once so this seam cannot quietly stop standing for the command it copies.
occurrences=$(grep -Fxc 'authdir=/etc/fido2' "$remove") || occurrences=0
(( occurrences == 1 )) ||
  fail "the removal names its FIDO2 directory exactly once" "found $occurrences occurrences"
pass "removal names its FIDO2 directory once, and the test drives a retargeted copy"

occurrences=$(grep -Fxc 'lock_pam=/etc/pam.d/omarchy-lock-fido2' "$remove") || occurrences=0
(( occurrences == 1 )) ||
  fail "the removal names the lock screen's FIDO2 service exactly once" "found $occurrences occurrences"

# The stacks it rewrites are retargeted too, so the removal is checked on
# scratch stacks and never reads or writes the host's, and so is the
# machine-wide PAM edit lock: the run sources a copy of the shared helper,
# from a scratch tree, whose lock is a scratch file.
helper="$ROOT/install/helpers/pam-stack.sh"
occurrences=$(grep -Fxc 'pam_stack_lock=/run/omarchy-pam-stack.lock' "$helper") || occurrences=0
(( occurrences == 1 )) || fail "the helper names its lock exactly once" "found $occurrences occurrences"
omarchy_tree="$test_tmp/omarchy"
mkdir -p "$omarchy_tree/install/helpers"
sed -e "s|^pam_stack_lock=/run/omarchy-pam-stack.lock$|pam_stack_lock=$test_tmp/pam-stack.lock|" "$helper" >"$omarchy_tree/install/helpers/pam-stack.sh"
sed -e "s|^authdir=/etc/fido2$|authdir=$authdir|" \
  -e "s|/etc/pam.d|$pamd|g" "$remove" >"$remove_copy"
! grep -q '/etc/pam\.d' "$remove_copy" || fail "the retargeted copy names no real PAM stack"

cat >"$stub_bin/sudo" <<'SH'
#!/bin/bash

set -euo pipefail

reject() {
  printf 'refusing unexpected sudo invocation:' >&2
  printf ' %q' "$@" >&2
  printf '\n' >&2
  exit 97
}

if [[ ${TEST_AUTHDIR:-} != /* || ${TEST_LOG:-} != /* || ${TEST_LOCK_PAM:-} != /* || ${TEST_PAMD:-} != /* ]]; then
  reject "$@"
fi

printf 'sudo' >>"$TEST_LOG"
printf '\t%s' "$@" >>"$TEST_LOG"
printf '\n' >>"$TEST_LOG"

# A stage of the removal's own beside a scratch stack.
pam_stage() {
  [[ $1 =~ ^"$TEST_PAMD"/\.(sudo|polkit-1)\.omarchy\.[[:alnum:]]{6}$ && -f $1 && ! -L $1 ]]
}

case "${1:-}" in
  mktemp)
    if (( $# == 2 )) && [[ $2 =~ ^"$TEST_PAMD"/\.(sudo|polkit-1)\.omarchy\.XXXXXX$ ]]; then
      exec /usr/bin/mktemp -- "$2"
    fi
    reject "$@"
    ;;
  install)
    if [[ "${2:-} ${3:-} ${4:-} ${5:-} ${6:-} ${7:-} ${8:-} ${9:-}" == "-m 644 -o root -g root -T /dev/stdin" ]] && (( $# == 10 )) && pam_stage "${10}"; then
      exec /usr/bin/cat >"${10}"
    fi
    reject "$@"
    ;;
  cmp)
    if (( $# == 4 )) && [[ $2 == "-s" && $3 == "-" ]] && pam_stage "$4"; then
      exec /usr/bin/cmp -s - "$4"
    fi
    reject "$@"
    ;;
  mv)
    if (( $# == 5 )) && [[ $2 == "-Tf" && $3 == "--" ]] && pam_stage "$4" && [[ $5 == "$TEST_PAMD/sudo" || $5 == "$TEST_PAMD/polkit-1" ]]; then
      exec /usr/bin/mv -Tf -- "$4" "$5"
    fi
    reject "$@"
    ;;
  touch)
    # The machine-wide PAM edit lock, made by root on first use.
    if (( $# == 2 )) && [[ $2 == "${TEST_PAMD%/pam.d}/pam-stack.lock" ]]; then
      exec /usr/bin/touch "$2"
    fi
    reject "$@"
    ;;
  chown)
    if (( $# == 3 )) && [[ $2 == "root:wheel" && $3 == "${TEST_PAMD%/pam.d}/pam-stack.lock" ]]; then
      : >"$3.chowned"
      exit 0
    fi
    reject "$@"
    ;;
  chmod)
    if (( $# == 3 )) && [[ $2 == "0640" && $3 == "${TEST_PAMD%/pam.d}/pam-stack.lock" ]]; then
      exec /usr/bin/chmod 0640 "$3"
    fi
    reject "$@"
    ;;
  rm)
    if (( $# == 4 )) && [[ $2 == "-f" && $3 == "--" ]] && { pam_stage "$4" || [[ $4 == "$TEST_LOCK_PAM" ]]; }; then
      exec /usr/bin/rm -f -- "$4"
    fi
    if (( $# != 3 )) || [[ $2 != "-rf" || $3 != "$TEST_AUTHDIR" ]]; then
      reject "$@"
    fi

    exec /usr/bin/rm -rf "$TEST_AUTHDIR"
    ;;
  *)
    reject "$@"
    ;;
esac
SH

# The PAM edit lock is checked to be root:wheel 0640 on every use; a test
# cannot make a file root's, so the owner and group come from the chown the
# sudo stub recorded, and the mode is the file's own.
cat >"$stub_bin/stat" <<'SH'
#!/bin/bash

if [[ ${1:-} == -c && ${2:-} == '%u:%G:%a' && ${3:-} == -- && ${4:-} == */pam-stack.lock ]]; then
  if [[ -e $4.chowned ]]; then
    printf '0:wheel:%s\n' "$(/usr/bin/stat -c %a -- "$4")"
  else
    /usr/bin/stat -c '%u:%G:%a' -- "$4"
  fi
  exit
fi
exec /usr/bin/stat "$@"
SH
chmod +x "$stub_bin/stat"

cat >"$stub_bin/omarchy-pkg-drop" <<'SH'
#!/bin/bash
SH

chmod +x "$stub_bin/sudo" "$stub_bin/omarchy-pkg-drop"

invoke_remove() {
  : >"$calls"
  [[ -f $pamd/sudo ]] || printf 'auth include system-auth\n' >"$pamd/sudo"
  TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
    bash "$remove_copy" --disable </dev/null >/dev/null
}

# The ordinary case: a real directory holding a registration.
rm -rf "$authdir"
mkdir -p "$authdir"
printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
invoke_remove
grep -Fxq $'sudo\trm\t-rf\t'"$authdir" "$calls" ||
  fail "removal deletes the FIDO2 directory" "$(cat "$calls")"
[[ ! -e $authdir ]] || fail "the FIDO2 directory is gone"
pass "removal deletes a real FIDO2 directory"

# -d is false for a dangling link, so the guard it replaced left one sitting
# there for the next setup to install an authfile through.
rm -rf "$authdir"
ln -s "$test_tmp/missing" "$authdir"
invoke_remove
grep -Fxq $'sudo\trm\t-rf\t'"$authdir" "$calls" ||
  fail "removal deletes a dangling symlink at the FIDO2 directory" "$(cat "$calls")"
[[ ! -e $authdir && ! -L $authdir ]] ||
  fail "the dangling symlink is gone"
pass "removal deletes a dangling symlink where -d would have skipped it"

# rm -rf on a symlink unlinks the link. Whatever it pointed at is not ours.
rm -rf "$authdir"
rm -rf "$elsewhere"
mkdir -p "$elsewhere"
printf 'keep me\n' >"$elsewhere/canary"
ln -s "$elsewhere" "$authdir"
invoke_remove
[[ ! -e $authdir && ! -L $authdir ]] ||
  fail "the symlink at the FIDO2 directory is gone"
[[ -d $elsewhere && -f $elsewhere/canary ]] ||
  fail "removal takes the symlink, never the directory it points at"
pass "removal takes a symlink itself and leaves its target intact"

# Nothing there at all: no escalation, so removing FIDO2 twice costs no prompt.
rm -rf "$authdir"
invoke_remove
! grep -Fq $'sudo\trm\t' "$calls" ||
  fail "removal escalates no rm when there is no FIDO2 directory" "$(cat "$calls")"
pass "removal escalates nothing when there is no FIDO2 directory"

# The lock screen's key lane shows only while its PAM service exists, so
# removal takes the service with the rest, under the PAM edit lock; with
# none there it escalates no rm for it.
rm -rf "$authdir"
printf '#%%PAM-1.0\nauth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock key-unlock\nauth       required                    pam_deny.so\n' >"$lock_pam"
invoke_remove
grep -Fxq $'sudo\trm\t-f\t--\t'"$lock_pam" "$calls" ||
  fail "removal deletes the lock screen's key lane" "$(cat "$calls")"
[[ ! -e $lock_pam ]] || fail "the lock screen's key lane is gone"
invoke_remove
! grep -Fq $'sudo\trm\t-f' "$calls" ||
  fail "removal escalates no rm for a lock service that is not there" "$(cat "$calls")"
pass "removal takes the lock screen's key lane away, under the PAM edit lock"

# Every FIDO2 line goes, in one step per stack, and sudo's face line goes
# back to plain `sufficient`: a jump over a FIDO2 line that is gone would
# land past the password. Comments stay; polkit's face line keeps its
# controls.
face_jump='auth      [success=done authinfo_unavail=1 default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
face_sudo='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
face_polkit='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
rm -rf "$authdir"
printf '%s\nauth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\n# pam_u2f.so was here\nauth include system-auth\n' "$face_jump" >"$pamd/sudo"
printf '#%%PAM-1.0\n%s\nauth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth       include      system-auth\n' "$face_polkit" >"$pamd/polkit-1"
invoke_remove
[[ $(cat "$pamd/sudo") == "$face_sudo"$'\n# pam_u2f.so was here\nauth include system-auth' ]] ||
  fail "removal takes the FIDO2 line and sudo's face line goes back to sufficient" "$(cat "$pamd/sudo")"
[[ $(cat "$pamd/polkit-1") == $'#%PAM-1.0\n'"$face_polkit"$'\nauth       include      system-auth' ]] ||
  fail "removal takes polkit's FIDO2 line and leaves its face line as it was" "$(cat "$pamd/polkit-1")"
[[ -z $(ls -A "$pamd" | grep '\.omarchy\.') ]] || fail "no stage is left behind" "$(ls -A "$pamd")"
pass "removal takes every FIDO2 line and puts sudo's face line back to sufficient"


# With face set up the key line is the face daemon's key-fallback line, and
# removal takes it as it takes a pam_u2f line, in sudo and polkit-1 alike,
# leaving the face lines and the password.
fb='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue userverification=1'
rm -rf "$authdir"
printf '%s\n%s\nauth include system-auth\n' "$face_sudo" "$fb" >"$pamd/sudo"
printf '#%%PAM-1.0\n%s\n%s\nauth       include      system-auth\n' "$face_polkit" "$fb" >"$pamd/polkit-1"
invoke_remove
[[ $(cat "$pamd/sudo") == "$face_sudo"$'\nauth include system-auth' ]] ||
  fail "removal takes sudo's key-fallback line" "$(cat "$pamd/sudo")"
[[ $(cat "$pamd/polkit-1") == $'#%PAM-1.0\n'"$face_polkit"$'\nauth       include      system-auth' ]] ||
  fail "and polkit's" "$(cat "$pamd/polkit-1")"
pass "removal takes the face daemon's key-fallback lines too"

# --active reports FIDO2 active only for an uncommented pam_u2f or
# pam_faceauth key-fallback directive, never for commented-out lines or
# inline comments, and remains inactive after --disable even when a
# commented pam_u2f line stays in /etc/pam.d/sudo.
invoke_active() {
  OMARCHY_PATH="$omarchy_tree" bash "$remove_copy" --active
}

printf '%s\n%s\n# pam_u2f.so was here\nauth include system-auth\n' "$face_sudo" "$fb" >"$pamd/sudo"
invoke_active || fail "--active succeeds when an active key-fallback line is present"
invoke_remove
! invoke_active || fail "--active fails after --disable even with a commented pam_u2f line"

printf 'auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/sudo"
invoke_active || fail "--active succeeds when an active pam_u2f line is present"

printf '%s\n# %s\nauth include system-auth\n' "$face_sudo" "$fb" >"$pamd/sudo"
! invoke_active || fail "--active fails when key-fallback is commented out"

printf '%s # key-fallback disabled\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
! invoke_active || fail "--active fails when key-fallback appears only in an inline comment"

printf '%s\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
! invoke_active || fail "--active fails when only face consent is configured"

# Without OMARCHY_PATH, like the rest of Omarchy's scripts, the command
# stops before it does anything: it never looks for the helper next to
# itself, where a packaged install does not keep it (K-8).
mkdir -p "$omarchy_tree/bin"
cp "$remove_copy" "$omarchy_tree/bin/omarchy-security-fido2"
printf '%s\n%s\nauth include system-auth\n' "$face_sudo" "$fb" >"$pamd/sudo"
before_sudo=$(<"$pamd/sudo")
for arg in --active --disable; do
  : >"$calls"
  rc=0
  env -u OMARCHY_PATH TEST_LOG="$calls" PATH="$stub_bin:$PATH" bash "$omarchy_tree/bin/omarchy-security-fido2" "$arg" </dev/null >"$test_tmp/k8.out" 2>&1 || rc=$?
  (( rc != 0 )) && grep -q 'install/helpers/pam-stack.sh' "$test_tmp/k8.out" || fail "$arg stops at the missing helper with OMARCHY_PATH unset" "rc=$rc $(cat "$test_tmp/k8.out")"
  [[ ! -s $calls && $(<"$pamd/sudo") == "$before_sudo" ]] || fail "$arg changes nothing with OMARCHY_PATH unset" "$(cat "$calls" "$pamd/sudo")"
done
pass "--active checks only active pam_u2f and key-fallback directives"

# Regression (SX-1): --active and --disable match only the PAM module field,
# never a module name inside another module's arguments or with a prefix.
for unrelated in \
  'auth required pam_exec.so quiet /opt/checks/pam_u2f.so' \
  'auth required otherpam_u2f.so'; do
  printf '%s\nauth include system-auth\n' "$unrelated" >"$pamd/sudo"
  ! invoke_active || fail "--active ignores unrelated PAM line: $unrelated"
  invoke_remove
  grep -qxF "$unrelated" "$pamd/sudo" || fail "--disable preserves unrelated PAM line: $unrelated" "$(cat "$pamd/sudo")"
done
# A pam_u2f module named by its path is still pam_u2f, so FIDO2 is active.
printf '%s\nauth include system-auth\n' 'auth sufficient /usr/lib/security/pam_u2f.so cue authfile=/etc/fido2/fido2' >"$pamd/sudo"
invoke_active || fail "--active counts a pam_u2f module named by its path" "$(cat "$pamd/sudo")"
pass "--active and --disable match only the PAM module field; --active counts a pam_u2f named by its path"

# Regression (round 7, SX-3): the dispatcher takes no argument (setup) or
# exactly one of --active and --disable. Anything else, an empty first
# argument included, prints the usage and exits 2 before anything runs:
# no sudo, no package change, the key file and the stack as they were.
cat >"$stub_bin/omarchy-pkg-add" <<'SH'
#!/bin/bash
printf 'omarchy-pkg-add' >>"$TEST_LOG"
printf '\t%s' "$@" >>"$TEST_LOG"
printf '\n' >>"$TEST_LOG"
exit 1
SH
chmod +x "$stub_bin/omarchy-pkg-add"
printf '%s\nauth include system-auth\n' 'auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' >"$pamd/sudo"
rm -rf "$authdir"
mkdir -p "$authdir"
printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
before_sudo=$(cat "$pamd/sudo")
refuses() {
  local rc=0 shown
  shown=$(printf '%q ' "$@")
  : >"$calls"
  TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
    bash "$remove_copy" "$@" </dev/null >"$test_tmp/args.out" 2>&1 || rc=$?
  (( rc == 2 )) || fail "omarchy-security-fido2 ${shown}exits 2" "rc=$rc $(cat "$test_tmp/args.out")"
  grep -q '^Usage: omarchy-security-fido2' "$test_tmp/args.out" || fail "omarchy-security-fido2 ${shown}prints the usage" "$(cat "$test_tmp/args.out")"
  [[ ! -s $calls ]] || fail "omarchy-security-fido2 ${shown}runs nothing" "$(cat "$calls")"
  [[ -f $authdir/fido2 && $(cat "$pamd/sudo") == "$before_sudo" ]] || fail "omarchy-security-fido2 ${shown}changes nothing" "$(cat "$pamd/sudo")"
}
refuses --disable --bogus
refuses --disable --help
refuses --disable extra
refuses --active extra
refuses "" --bogus
refuses ""
refuses --bogus
pass "omarchy-security-fido2 takes no argument or exactly one of --active and --disable, and refuses anything else before acting"

# Regression (round 7, SX-1 and SX-7): --active answers 2 for a sudo stack
# it cannot read (a continued line, a FIFO), and neither --active nor
# --disable counts a pam_u2f line that is not an auth line.
printf 'auth required pam_exec.so quiet \\\nauth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/sudo"
rc=0
invoke_active 2>/dev/null || rc=$?
(( rc == 2 )) || fail "--active answers 2 for a sudo stack with a continued line" "rc=$rc"
rm -f "$pamd/sudo"
mkfifo "$pamd/sudo"
rc=0
invoke_active 2>/dev/null || rc=$?
(( rc == 2 )) || fail "--active answers 2 for a sudo stack that is a FIFO" "rc=$rc"
rm -f "$pamd/sudo"
session_line='session sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'
printf '%s\nauth include system-auth\n' "$session_line" >"$pamd/sudo"
! invoke_active || fail "--active does not count a pam_u2f session line"
invoke_remove
grep -qxF "$session_line" "$pamd/sudo" || fail "--disable keeps a pam_u2f session line" "$(cat "$pamd/sudo")"
pass "--active answers 2 for a stack it cannot read, and only auth lines count for --active and --disable"

# Regression (round 7, X optional): a stack the face check cannot tell about
# stops FIDO2 setup even when a second, clean reading finds no problem in
# it: pam_stack_has_line's 2 alone is enough.
check_fn=$(sed -n '/^check_key_lines() {$/,/^}$/p' "$remove")
[[ -n $check_fn ]] || fail "omarchy-security-fido2 has check_key_lines"
rc=0
(
  eval "$check_fn"
  pam_stack_has_line() { return 2; }
  pam_stack_key_problem() { return 1; }
  check_key_lines
) >/dev/null 2>&1 || rc=$?
(( rc == 2 )) || fail "a stack pam_stack_has_line cannot tell about stops FIDO2 setup with 2" "rc=$rc"
pass "a stack the face check cannot tell about stops FIDO2 setup"

# Regression (round 8, 8-X-16): --active follows auth includes and
# substacks, and removal edits only sudo's and polkit's own stacks, never a
# stack they include, which serves every service that includes it. A FIDO2
# line in an included stack stops --disable before anything changes: it
# names that stack, exits non-zero, never says FIDO2 is completely removed,
# and --active still finds the line, so the two agree.
for how in include substack; do
  rm -rf "$authdir"
  mkdir -p "$authdir"
  printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
  printf 'auth sufficient pam_u2f.so cue\n' >"$pamd/shared"
  printf 'auth %s shared\n' "$how" >"$pamd/sudo"
  rm -f "$pamd/polkit-1"
  invoke_active || fail "--active finds the FIDO2 line sudo ${how}s"
  : >"$calls"
  rc=0
  TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
    bash "$remove_copy" --disable </dev/null >"$test_tmp/shared.out" 2>&1 || rc=$?
  (( rc != 0 )) || fail "--disable fails while sudo ${how}s a stack with a FIDO2 line" "$(cat "$test_tmp/shared.out")"
  ! grep -q 'completely removed' "$test_tmp/shared.out" || fail "--disable never says FIDO2 is completely removed while an included FIDO2 line stays ($how)" "$(cat "$test_tmp/shared.out")"
  grep -q "$pamd/shared" "$test_tmp/shared.out" || fail "--disable names the included stack whose FIDO2 line stays ($how)" "$(cat "$test_tmp/shared.out")"
  [[ $(cat "$pamd/shared") == 'auth sufficient pam_u2f.so cue' && $(cat "$pamd/sudo") == "auth $how shared" ]] || fail "--disable edits neither sudo nor the stack it ${how}s" "$(cat "$pamd/sudo") / $(cat "$pamd/shared")"
  [[ -f $authdir/fido2 ]] && ! grep -q 'omarchy-pkg-drop\|rm' "$calls" || fail "--disable changes nothing else either ($how)" "$(cat "$calls")"
  invoke_active || fail "--active still finds the included FIDO2 line after the refused --disable ($how)"
done
rm -f "$pamd/shared"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "--disable refuses, naming the stack, while sudo includes a stack with a FIDO2 line, so --active and --disable agree"

# Regression (round 10, 8-X-15): --disable checks sudo and polkit-1 in full
# before writing either. With a valid sudo holding our FIDO2 line and a
# polkit-1 holding a bracketed include or a NUL byte, it stops with 1 and
# writes nothing: not sudo, no key file removed, no package dropped.
cat >"$stub_bin/omarchy-pkg-drop" <<'SH'
#!/bin/bash
printf 'omarchy-pkg-drop\t%s\n' "$*" >>"$TEST_LOG"
SH
chmod +x "$stub_bin/omarchy-pkg-drop"
for kind in bracket nul; do
  rm -rf "$authdir"
  mkdir -p "$authdir"
  printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
  printf 'auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/sudo"
  if [[ $kind == bracket ]]; then
    printf 'auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth [include] system-auth\n' >"$pamd/polkit-1"
  else
    printf 'auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth required pam_unix.so\0x\nauth include system-auth\n' >"$pamd/polkit-1"
  fi
  before_sudo=$(cat "$pamd/sudo"); before_polkit=$(md5sum <"$pamd/polkit-1")
  : >"$calls"
  rc=0
  TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
    bash "$remove_copy" --disable </dev/null >"$test_tmp/r10.out" 2>&1 || rc=$?
  (( rc == 1 )) || fail "--disable stops with 1 on a polkit-1 with a $kind" "rc=$rc $(cat "$test_tmp/r10.out")"
  grep -q "$pamd/polkit-1" "$test_tmp/r10.out" || fail "--disable names polkit-1 ($kind)" "$(cat "$test_tmp/r10.out")"
  [[ $(cat "$pamd/sudo") == "$before_sudo" && $(md5sum <"$pamd/polkit-1") == "$before_polkit" && -f $authdir/fido2 ]] || fail "--disable writes neither stack and keeps the key file ($kind)" "$(cat "$calls")"
  [[ ! -s $calls ]] || fail "--disable runs nothing privileged and drops no package ($kind)" "$(cat "$calls")"
done
rm -f "$pamd/polkit-1"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "--disable checks both stacks in full before writing either, and stops with nothing written"

# Regression (round 11, 8-X-15): --disable makes its change to sudo and
# polkit-1 as a pair before writing either: sudo's render and landed
# check, then polkit-1's, read against the sudo the first step leaves.
# With sudo holding our FIDO2 line and an include, and polkit-1 holding
# only our FIDO2 line (a stack with no password line, which these edits do
# not know), it stops with 1 and writes nothing: not sudo, no key
# file removed, no package dropped.
rm -rf "$authdir"
mkdir -p "$authdir"
printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
printf 'auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/sudo"
printf 'auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\n' >"$pamd/polkit-1"
before_sudo=$(cat "$pamd/sudo"); before_polkit=$(cat "$pamd/polkit-1")
: >"$calls"
rc=0
TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
  OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
  bash "$remove_copy" --disable </dev/null >"$test_tmp/r11.out" 2>&1 || rc=$?
(( rc == 1 )) || fail "--disable stops with 1 when polkit-1 holds only the FIDO2 line" "rc=$rc $(cat "$test_tmp/r11.out")"
grep -qF "$pamd/polkit-1" "$test_tmp/r11.out" && grep -qF 'no `auth include system-auth` line' "$test_tmp/r11.out" || fail "--disable names polkit-1 and what it lacks" "$(cat "$test_tmp/r11.out")"
[[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" && -f $authdir/fido2 ]] || fail "--disable writes neither stack and keeps the key file" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
[[ ! -s $calls ]] || fail "--disable runs nothing privileged and drops no package" "$(cat "$calls")"
# With the password line below the FIDO2 line, polkit-1 takes the removal.
printf 'auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/polkit-1"
: >"$calls"
rc=0
TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
  OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
  bash "$remove_copy" --disable </dev/null >"$test_tmp/r11.out" 2>&1 || rc=$?
(( rc == 0 )) && [[ $(cat "$pamd/sudo") == 'auth include system-auth' && $(cat "$pamd/polkit-1") == 'auth include system-auth' && ! -e $authdir ]] || fail "--disable goes ahead when polkit-1 keeps a line" "rc=$rc $(cat "$test_tmp/r11.out")"
rm -f "$pamd/polkit-1"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "--disable makes its change to sudo and polkit-1 as a pair, and stops with nothing written when polkit-1 holds only the FIDO2 line"

# Regression (round 12, 8-X-15 lock removal): --disable refuses a directory
# or FIFO at omarchy-lock-fido2 before changing sudo, polkit-1, /etc/fido2
# or packages.
for kind in dir fifo; do
  rm -rf "$authdir" "$lock_pam"
  mkdir -p "$authdir"
  printf 'tester:credential-handle,public-key,es256,+presence\n' >"$authdir/fido2"
  printf 'auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/sudo"
  printf 'auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/polkit-1"
  before_sudo=$(cat "$pamd/sudo"); before_polkit=$(cat "$pamd/polkit-1")
  case $kind in
    dir) mkdir "$lock_pam" ;;
    fifo) mkfifo "$lock_pam" ;;
  esac
  : >"$calls"
  rc=0
  TEST_AUTHDIR="$authdir" TEST_LOCK_PAM="$lock_pam" TEST_PAMD="$pamd" TEST_LOG="$calls" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$ROOT/bin:$PATH" \
    bash "$remove_copy" --disable </dev/null >"$test_tmp/r12.out" 2>&1 || rc=$?
  (( rc == 1 )) || fail "--disable stops with 1 when omarchy-lock-fido2 is a $kind" "rc=$rc $(cat "$test_tmp/r12.out")"
  grep -qF "$lock_pam" "$test_tmp/r12.out" || fail "--disable names omarchy-lock-fido2 ($kind)" "$(cat "$test_tmp/r12.out")"
  [[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" && -f $authdir/fido2 ]] || fail "--disable writes neither stack and keeps the key file ($kind)" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
  [[ ! -s $calls ]] || fail "--disable runs nothing privileged and drops no package ($kind)" "$(cat "$calls")"
  rm -rf "$lock_pam"
done
rm -f "$pamd/polkit-1"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "--disable stops with nothing written when omarchy-lock-fido2 is a directory or FIFO"

# r13-fido2-remove-start
for service in sudo polkit-1 key-unlock; do
  mkdir -p "$authdir"
  printf 'synthetic\n' >"$authdir/fido2"
  printf 'account required pam_unix.so\n' >"$lock_pam"
  # The stack with the odd line holds no key line, so it needs no change
  # and only what it needs stops --disable.
  for file in sudo polkit-1; do
    printf 'auth include system-auth\n' >"$pamd/$file"
    [[ $file == "$service" ]] || printf 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/$file"
  done
  if [[ $service == key-unlock ]]; then
    printf 'auth sufficient pam_faceauth.so key-unlock\n' >>"$pamd/sudo"
    expected=key-unlock
  else
    printf 'account include omarchy-lock-fido2\n' >>"$pamd/$service"
    expected=$lock_pam
  fi
  before_sudo=$(<"$pamd/sudo")
  before_polkit=$(<"$pamd/polkit-1")
  rc=0
  invoke_remove 2>"$test_tmp/r13.err" || rc=$?
  (( rc == 1 )) && grep -qF "$expected" "$test_tmp/r13.err" ||
    fail "--disable explains the refusal ($service)" "rc=$rc $(cat "$test_tmp/r13.err")"
  [[ ! -s $calls && -f $lock_pam && -f $authdir/fido2 && $(<"$pamd/sudo") == "$before_sudo" && $(<"$pamd/polkit-1") == "$before_polkit" ]] ||
    fail "--disable changes nothing ($service)" "$(cat "$calls")"
done
pass "--disable preserves a required key lane and refuses key-unlock in sudo"
# r13-fido2-remove-end

# r14-fido2-remove-start
mkdir -p "$authdir"
printf 'synthetic\n' >"$authdir/fido2"
printf 'account required pam_unix.so\n' >"$lock_pam"
printf 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback key-unlock\nauth include system-auth\n' >"$pamd/sudo"
printf 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$pamd/polkit-1"
before_sudo=$(<"$pamd/sudo")
before_polkit=$(<"$pamd/polkit-1")
rc=0
invoke_remove 2>"$test_tmp/r14.err" || rc=$?
(( rc == 1 )) && grep -q key-unlock "$test_tmp/r14.err" ||
  fail "--disable explains the lock-only line with both flags" "rc=$rc $(cat "$test_tmp/r14.err")"
[[ ! -s $calls && -f $lock_pam && -f $authdir/fido2 && $(<"$pamd/sudo") == "$before_sudo" && $(<"$pamd/polkit-1") == "$before_polkit" ]] ||
  fail "--disable leaves both stacks, the key lane and registration alone" "$(cat "$calls")"
pass "--disable refuses key-unlock even beside key-fallback before making changes"
# r14-fido2-remove-end

# r15-fido2-remove-start
# Regression (round 14, SN-4): a line with key-unlock is a lock screen's,
# whatever else it carries, so --active does not count one as FIDO2.
rm -f "$pamd/polkit-1" "$lock_pam"
for words in 'key-fallback key-unlock' 'key-unlock key-fallback' 'key-unlock'; do
  printf 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock %s\nauth include system-auth\n' "$words" >"$pamd/sudo"
  rc=0; invoke_active || rc=$?
  (( rc == 1 )) || fail "--active does not count a lock-only line ($words)" "rc=$rc"
done
pass "--active does not count a key-unlock line, whatever else it carries"

# Regression (round 14, 14-SC-1 and SX-1): --disable changes sudo and
# polkit-1 only when it knows every line. A jump that counts over the key
# line, an include named like a module, another module, a hand-written key
# line: each stops it with 1, the file and line named, nothing changed.
disable_refused() {
  local service=$1 stack=$2 named=$3 file rc=0 before_sudo before_polkit
  mkdir -p "$authdir"
  printf 'synthetic\n' >"$authdir/fido2"
  for file in sudo polkit-1; do
    printf '%s\nauth include system-auth\n' 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' >"$pamd/$file"
  done
  printf '%s\n' "$stack" >"$pamd/$service"
  before_sudo=$(<"$pamd/sudo"); before_polkit=$(<"$pamd/polkit-1")
  invoke_remove 2>"$test_tmp/r15.err" || rc=$?
  (( rc == 1 )) && grep -qF "$pamd/$service" "$test_tmp/r15.err" && grep -qF "$named" "$test_tmp/r15.err" ||
    fail "--disable names $service and '$named'" "rc=$rc $(cat "$test_tmp/r15.err")"
  # It never reads as done: every key line that still signs in is shown.
  grep -q 'Security key login is still on:' "$test_tmp/r15.err" || fail "--disable says the key still signs in" "$(cat "$test_tmp/r15.err")"
  for file in sudo polkit-1; do
    while IFS=: read -r at line; do
      grep -qxF "  $pamd/$file line $at: $line" "$test_tmp/r15.err" || fail "--disable shows line $at of $file" "$(cat "$test_tmp/r15.err")"
    done < <(grep -nE '^auth +sufficient pam_u2f\.so' "$pamd/$file")
  done
  [[ ! -s $calls && -f $authdir/fido2 && $(<"$pamd/sudo") == "$before_sudo" && $(<"$pamd/polkit-1") == "$before_polkit" ]] ||
    fail "--disable changes nothing ($service, '$named')" "$(cat "$calls" "$pamd/sudo" "$pamd/polkit-1")"
}
our_key='auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'
: >"$pamd/pam_u2f.so"
for service in sudo polkit-1; do
  for odd in \
    'auth [success=1 default=ignore] pam_succeed_if.so quiet user ingroup keyless' \
    'auth [success=2 default=ignore] pam_unix.so try_first_pass' \
    'auth include pam_u2f.so' \
    'auth substack pam_u2f.so' \
    'auth sufficient pam_ssh_agent_auth.so file=/etc/security/authorized_keys' \
    'auth sufficient pam_u2f.so cue origin=pam://host appid=pam://host'; do
    disable_refused "$service" "$odd"$'\n'"$our_key"$'\nauth include system-auth' "$odd (line 1 "
  done
  disable_refused "$service" "$our_key"$'\nauth include system-auth\nauth required pam_unix.so' 'auth required pam_unix.so (line 3 '
  disable_refused "$service" "$our_key"$'\nauth required pam_unix.so' 'auth required pam_unix.so (line 2 '
  # The hand-written line alone, as a wiki has it.
  disable_refused "$service" $'auth sufficient pam_u2f.so cue\nauth include system-auth' 'auth sufficient pam_u2f.so cue (line 1 '
done
rm -rf "$authdir" "$pamd/pam_u2f.so" "$pamd/polkit-1"
# With no key line left to sign in, a finished removal says nothing of one.
printf 'auth include system-auth\n' >"$pamd/sudo"
invoke_remove 2>"$test_tmp/r15.err" || fail "--disable finishes with no key line" "$(cat "$test_tmp/r15.err")"
! grep -q 'still on' "$test_tmp/r15.err" || fail "--disable claims no key line where there is none" "$(cat "$test_tmp/r15.err")"
# What stock Arch and Omarchy write still comes apart whole: the header,
# the lid gate and its fingerprint line, and every other type's lines.
kept=$'#%PAM-1.0\nauth      [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed\nauth      sufficient pam_fprintd.so'
tail=$'auth\t\tinclude\t\tsystem-auth\naccount\t\tinclude\t\tsystem-auth\nsession\t\tinclude\t\tsystem-auth\nsession\t\toptional\tpam_systemd.so class=none'
printf '%s\n%s\n%s\n' "$kept" "$our_key" "$tail" >"$pamd/sudo"
invoke_remove || fail "--disable edits a stack Arch and Omarchy wrote"
[[ $(<"$pamd/sudo") == "$kept"$'\n'"$tail" ]] || fail "--disable takes only the key line" "$(cat "$pamd/sudo")"
# The jump an earlier face setup wrote goes with the key line it counts,
# whether its words are apart by spaces or tabs.
for gap in ' ' $'\t'; do
  printf 'auth [success=done%sauthinfo_unavail=1%sdefault=ignore] pam_faceauth.so socket=/run/faceauth/sock consent\n%s\nauth include system-auth\n' "$gap" "$gap" "$our_key" >"$pamd/sudo"
  invoke_remove || fail "--disable edits the jump form an earlier setup wrote"
  [[ $(<"$pamd/sudo") == $'auth sufficient pam_faceauth.so socket=/run/faceauth/sock consent\nauth include system-auth' ]] || fail "no jump stays once the key line is gone" "$(cat "$pamd/sudo")"
done
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "--disable changes only stacks whose every line it knows, and names the first line it does not"
# r15-fido2-remove-end
