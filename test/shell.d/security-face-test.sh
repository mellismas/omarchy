#!/bin/bash

set -euo pipefail

source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# omarchy-setup-security-face installs a package, enrolls a face through a
# root-only daemon, and writes a PAM service. This runs it against stubs and
# protects the order that keeps a broken setup harmless: nothing is installed
# without an IR camera, the 260 MB models package only after the daemon's own
# camera check has passed, and the PAM service is written only after
# enrollment has been verified with a live match. omarchy-remove-security-face
# must take the PAM service out before the package goes.

# A headless sandbox may not set USER; the scripts under test read it too.
export USER=${USER:-$(id -un)}

setup="$ROOT/bin/omarchy-setup-security-face"
remove="$ROOT/bin/omarchy-remove-security-face"

test_tmp=$(mktemp -d)
stub_bin="$test_tmp/bin"
calls="$test_tmp/calls.log"
pamd="$test_tmp/pam.d"
backups="$test_tmp/backups"
store="$test_tmp/store"
udev="$test_tmp/udev.rules.d"
out="$test_tmp/out.log"
mkdir -p "$stub_bin" "$pamd" "$backups" "$store" "$udev"
# The stacks here include system-auth, and the PAM reads follow auth
# includes, so the scratch tree has one, as a machine does, with no key
# line in it, and so does the scratch directory the stacks read on their
# own are written in.
printf '#%%PAM-1.0\nauth       [success=1 default=bad]     pam_unix.so          try_first_pass nullok\nauth       required                    pam_deny.so\nauth       required                    pam_permit.so\naccount    required                    pam_unix.so\n' >"$pamd/system-auth"
cp "$pamd/system-auth" "$test_tmp/system-auth"
# The lock screen's stacks include system-local-login, which setup checks
# with every stack it includes before it writes them (round 11), so the
# scratch tree has Arch's, as a machine does.
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
# Every run maps /etc/udev/rules.d into the scratch tree, whichever runner
# starts it.
export TEST_UDEV="$udev"

cleanup() {
  rm -rf "$test_tmp"
  return 0
}
trap cleanup EXIT

# sudo runs nothing privileged here: it logs the call, maps a tee into the
# lock-face service onto the scratch pam.d, and otherwise answers from the
# same stubs the unprivileged path uses.
cat >"$stub_bin/sudo" <<'SH'
#!/bin/bash

set -euo pipefail

printf 'sudo' >>"$TEST_LOG"
printf '\t%s' "$@" >>"$TEST_LOG"
printf '\n' >>"$TEST_LOG"

# The test runs copies of the scripts retargeted at the scratch tree (below).
# The stub maps every path under /etc/pam.d, /var/backups/faceauth or
# /var/lib/faceauth into it as well, so a path the retarget missed still never
# reaches the host.
map() { local p=$1; p=${p/#\/etc\/pam.d/$TEST_PAMD}; p=${p/#\/var\/backups\/faceauth/$TEST_BACKUPS}; p=${p/#\/var\/lib\/faceauth/$TEST_STORE}; p=${p/#\/etc\/udev\/rules.d/$TEST_UDEV}; printf '%s' "$p"; }

case "${1:-}" in
  tee)
    /usr/bin/cat >"$(map "$2")"
    ;;
  rm)
    # Setup and removal replace and remove whole files (install, then mv;
    # rm); no stack is edited in place.
    shift; args=(); for a in "$@"; do [[ $a == -* ]] && args+=("$a") || args+=("$(map "$a")"); done
    /usr/bin/rm "${args[@]}"
    ;;
  mktemp)
    # A stack's stage of its own, made beside it.
    [[ $# == 2 && ${2##*/} == .*.omarchy.XXXXXX ]] || { echo "unexpected mktemp: $*" >&2; exit 97; }
    /usr/bin/mktemp "$(map "$2")"
    ;;
  mv)
    [[ $2 == -Tf && $3 == -- ]] || { echo "unexpected mv: $*" >&2; exit 97; }
    /usr/bin/mv -Tf -- "$(map "$4")" "$(map "$5")"
    ;;
  echo)
    # FIDO2 setup's closing test of sudo.
    shift
    printf '%s\n' "$*"
    ;;
  -k)
    # FIDO2 setup clears the sudo cache before that test (round 19).
    [[ $# == 1 ]] || { echo "unexpected sudo -k: $*" >&2; exit 97; }
    ;;
  test)
    [[ $2 == -f || $2 == -d ]] || { echo "unexpected test: $*" >&2; exit 97; }
    [[ $2 == -f && -f $(map "$3") || $2 == -d && -d $(map "$3") ]]
    ;;
  find)
    # The store is root-only on a real machine, so the deletion runs under
    # sudo with the patterns spelled out as paths; every argument that names
    # the store is mapped, the rest (predicates, parentheses) pass through.
    (( ${TEST_FIND_FAIL:-0} == 0 )) || exit 1
    shift; args=(); for a in "$@"; do args+=("$(map "$a")"); done
    /usr/bin/find "${args[@]}"
    ;;
  cmp)
    [[ $2 == -s && $3 == - ]] || { echo "unexpected cmp: $*" >&2; exit 97; }
    /usr/bin/cmp -s - "$(map "$4")"
    ;;
  install)
    # The marker directory, or a stack's root-owned copy written from stdin
    # beside the stack it replaces. TEST_INSTALL_FAIL makes the copy fail.
    if [[ $2 == -dm700 ]]; then
      /usr/bin/install -dm700 "$(map "$3")"
    elif [[ "$2 $3 $4 $5 $6 $7 $8 $9" == "-m 644 -o root -g root -T /dev/stdin" ]] && (( $# == 10 )); then
      (( ${TEST_INSTALL_FAIL:-0} == 0 )) || exit 1
      [[ -z ${TEST_INSTALL_FAIL_FOR:-} || ${10##*/} != ".${TEST_INSTALL_FAIL_FOR}.omarchy."* ]] || exit 1
      [[ ${10##*/} == .*.omarchy.?????? ]] || { echo "unexpected install target: ${10}" >&2; exit 97; }
      [[ -z ${TEST_INSTALL_SLOW:-} ]] || sleep "$TEST_INSTALL_SLOW"
      /usr/bin/cat >"$(map "${10}")"
    else
      echo "unexpected install: $*" >&2
      exit 97
    fi
    ;;
  rmdir)
    /usr/bin/rmdir "$(map "$2")"
    ;;
  cp)
    /usr/bin/cp -p "$(map "$3")" "$(map "$4")"
    ;;
  touch)
    printf 'touch-umask\t%s\n' "$(umask)" >>"$TEST_LOG"
    /usr/bin/touch "$(map "$2")"
    ;;
  chown)
    # The PAM edit lock: root:wheel, which the stat stub then reports.
    [[ $2 == root:wheel && $3 == */pam-stack.lock ]] || { echo "unexpected chown: $*" >&2; exit 97; }
    : >"$3.chowned"
    ;;
  chmod)
    [[ $2 == 0640 && $3 == */pam-stack.lock ]] || { echo "unexpected chmod: $*" >&2; exit 97; }
    (( ${TEST_CHMOD_FAIL:-0} == 0 )) || exit 1
    /usr/bin/chmod 0640 "$3"
    ;;
  faceauth|systemctl)
    exec "$@"
    ;;
  udevadm)
    # Reloading the rules, replaying the video nodes' change events (setup)
    # or add events (removal), and waiting for them: logged above, nothing
    # else.
    [[ $2 == control && $3 == --reload || $2 == trigger && ( $3 == --action=change || $3 == --action=add ) && $4 == --subsystem-match=video4linux || $2 == settle && $3 == --timeout=10 ]] || { echo "unexpected udevadm: $*" >&2; exit 97; }
    ;;
  *)
    echo "unexpected sudo invocation: $*" >&2
    exit 97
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

cat >"$stub_bin/faceauth" <<'SH'
#!/bin/bash

printf 'faceauth' >>"$TEST_LOG"
printf '\t%s' "$@" >>"$TEST_LOG"
printf '\n' >>"$TEST_LOG"

case "${1:-}" in
  enroll) [[ $TEST_ENROLL == ok ]] ;;
  calibrate) : ;;
  cam)
    # `cam ir-reset`: the node given back once its rule is gone.
    if [[ ${2:-} == ir-reset ]]; then
      echo "/dev/video1 given back: root, group 985, mode 0660, no ACL; an add event has udev write the seat user's access"
      exit 0
    fi
    # `cam ir-rule`: the rule that locks the IR capture node, or, with
    # TEST_IR_RULE=open, the reason it is left open and exit 3.
    [[ ${2:-} == ir-rule ]] || exit 2
    if [[ ${TEST_IR_RULE:-rule} == open ]]; then
      echo "the IR capture node is left open: /dev/video1 offers colour formats too (YUYV), so it may be a webcam's" >&2
      exit 3
    fi
    if [[ ${TEST_IR_RULE:-rule} == usb ]]; then
      # A USB camera's rule: the interface marked, then the camera locked.
      printf '%s\n' 'ACTION!="remove", SUBSYSTEM=="video4linux", KERNEL=="video*", ATTR{index}=="0", SUBSYSTEMS=="usb", KERNELS=="1-5:1.2", ENV{FACEAUTH_IR_NODE}="1"' \
        'ACTION!="remove", SUBSYSTEM=="video4linux", KERNEL=="video*", ENV{FACEAUTH_IR_NODE}=="1", SUBSYSTEMS=="usb", KERNELS=="1-5", ATTRS{idVendor}=="04f2", ATTRS{idProduct}=="b6dd", TAG-="uaccess", GROUP="root", MODE="0600"'
      exit 0
    fi
    printf '%s\n' 'ACTION!="remove", SUBSYSTEM=="video4linux", KERNEL=="video*", ATTR{name}=="ipu3-cio2 1", SUBSYSTEMS=="pci", KERNELS=="0000:00:14.3", TAG-="uaccess", GROUP="root", MODE="0600"'
    ;;
  doctor)
    # The rows setup reads, in the daemon's --json shape. TEST_DOCTOR picks
    # which of the two camera rows fails; the real doctor exits 1 on a fail
    # row and still prints every row, so the stub does the same.
    # TEST_DOCTOR=ir-capture-fail: the IR capture node still locked once
    # its rule is gone (removal reads this row).
    # TEST_DOCTOR=raw:TEXT: TEXT instead of the rows.
    [[ ${TEST_DOCTOR:-pass} == raw:* ]] && { printf '%s\n' "${TEST_DOCTOR#raw:}"; exit 1; }
    ir=pass; illuminator=pass; capture=info; capture_detail="left open"; rc=0
    [[ ${TEST_DOCTOR:-pass} == ir-fail ]] && { ir=fail; rc=1; }
    [[ ${TEST_DOCTOR:-pass} == illuminator-warn ]] && illuminator=warn
    [[ ${TEST_DOCTOR:-pass} == ir-capture-fail ]] && { capture=fail; capture_detail="/dev/video1 is still locked though no rule holds it"; rc=1; }
    printf '[\n  {"id": "camera.ir", "status": "%s", "detail": "ov7251 3-0060 on /dev/video2 (640x480)"},\n  {"id": "camera.illuminator", "status": "%s", "detail": "no strobe control"},\n  {"id": "camera.rgb", "status": "pass", "detail": "ov8865 3-0010"},\n  {"id": "camera.ir_capture", "status": "%s", "detail": "%s"}\n]\n' "$ir" "$illuminator" "$capture" "$capture_detail"
    exit $rc
    ;;
  auth)
    if [[ $TEST_AUTH == match ]]; then echo '{"result":"match","frames":2,"elapsed_ms":1500}'
    else echo '{"result":"no_match","frames":2,"elapsed_ms":4000}'; fi
    ;;
  templates)
    # `templates delete`: the daemon's answer and the exit status the real
    # CLI gives it, 0 only on deleted or not_enrolled; any other answer
    # (busy, a caller refused as remote) goes to stderr with exit 1.
    case "${TEST_DELETE:-deleted}" in
      deleted) echo '{"result":"deleted"}' ;;
      busy) echo '{"result":"error","message":"busy"}' >&2; exit 1 ;;
    esac
    ;;
  presence)
    # `presence mode`, the read the walk-away widget makes: unanswered for
    # the first TEST_MODE_FAILS reads (a daemon still starting), then the
    # state. Any other presence call fails with TEST_PRESENCE=fail.
    if [[ ${2:-} == mode ]]; then
      n=0
      [[ -f $TEST_LOG.modes ]] && n=$(<"$TEST_LOG.modes")
      echo $((n + 1)) >"$TEST_LOG.modes"
      (( n >= ${TEST_MODE_FAILS:-0} )) || exit 1
      echo '{"presence":{"mode":"default","watching":true}}'
      exit 0
    fi
    [[ ${TEST_PRESENCE:-ok} == ok ]]
    ;;
  *) : ;;
esac
SH

# omarchy-restart-hyprctl and hyprctl are stubbed too, so a reload never
# reaches the Hyprland session running the tests (round 11).
for cmd in omarchy-pkg-add omarchy-pkg-drop systemctl omarchy-bar omarchy-plugin-disable omarchy-shell omarchy-restart-hyprctl hyprctl; do
  cat >"$stub_bin/$cmd" <<SH
#!/bin/bash

printf '$cmd' >>"\$TEST_LOG"
printf '\t%s' "\$@" >>"\$TEST_LOG"
printf '\n' >>"\$TEST_LOG"
# The daemon is running unless a case says otherwise.
if [[ \${1:-} == is-active ]]; then [[ \${TEST_ACTIVE:-yes} == yes ]]; exit \$?; fi
exit 0
SH
done

# The packages are missing, so setup installs them, unless a case says they
# are there. "daemon" has only the daemon package installed, as a setup that
# stopped at the camera check leaves the machine.
cat >"$stub_bin/omarchy-pkg-missing" <<'SH'
#!/bin/bash

for pkg in "$@"; do
  case ${TEST_PKG:-missing} in
    missing) exit 0 ;;
    daemon) [[ $pkg == omarchy-faceauth ]] || exit 0 ;;
  esac
done
exit 1
SH

cat >"$stub_bin/omarchy-hw-ir-camera" <<'SH'
#!/bin/bash

[[ $TEST_CAMERA == present ]]
SH

cat >"$stub_bin/omarchy-hw-ir-camera-list" <<'SH'
#!/bin/bash

[[ $TEST_CAMERA == present ]] || exit 1
echo "/dev/v4l-subdev6  ov7251 3-0060 (Intel IPU3)"
SH

# gum answers from TEST_GUM, one choice per call separated by |, and logs
# each call so the test sees what was offered and preselected. "cancel"
# answers as Escape does.
cat >"$stub_bin/gum" <<'SH'
#!/bin/bash

printf 'gum' >>"$TEST_LOG"
printf '\t%s' "$@" >>"$TEST_LOG"
printf '\n' >>"$TEST_LOG"
[[ ${TEST_GUM:-cancel} == cancel ]] && exit 130
n=$(cat "$TEST_LOG.gum" 2>/dev/null || echo 0)
echo $((n + 1)) >"$TEST_LOG.gum"
IFS='|' read -ra answers <<<"$TEST_GUM"
printf '%s\n' "${answers[$n]}"
SH

cat >"$stub_bin/fido2-token" <<'SH'
#!/bin/bash

echo '/dev/hidraw0: vendor=0x1050, product=0x0407 (Yubico YubiKey)'
SH

chmod +x "$stub_bin"/*
ln -s "$ROOT/bin/omarchy-cmd-missing" "$stub_bin/omarchy-cmd-missing"

# The scripts read /etc/pam.d directly (unprivileged reads) before asking sudo
# to write; a copy retargeted at the scratch tree keeps the host out of it.
# Both must name the lock-face service exactly as expected, so the copy cannot
# quietly stop standing for the command it copies.
occurrences=$(grep -c '/etc/pam.d/omarchy-lock-face' "$setup") || occurrences=0
(( occurrences == 1 )) || fail "setup names the lock-face PAM service exactly once" "found $occurrences occurrences"
occurrences=$(grep -c '/etc/pam.d/omarchy-lock-face' "$remove") || occurrences=0
(( occurrences == 2 )) || fail "removal names the lock-face PAM service exactly twice (the check and the rm)" "found $occurrences occurrences"
retarget() {
  sed -e "s|/etc/pam.d|$pamd|g" -e "s|/var/backups/faceauth|$backups|g" -e "s|/var/lib/faceauth|$store|g" -e "s|/etc/udev/rules.d|$udev|g" "$1"
}
# The machine-wide PAM edit lock the shared helper takes is retargeted the
# same way: the scripts source a copy of the helper, from a scratch tree,
# whose lock is a scratch file.
helper="$ROOT/install/helpers/pam-stack.sh"
occurrences=$(grep -Fxc 'pam_stack_lock=/run/omarchy-pam-stack.lock' "$helper") || occurrences=0
(( occurrences == 1 )) || fail "the helper names its lock exactly once" "found $occurrences occurrences"
omarchy_tree="$test_tmp/omarchy"
mkdir -p "$omarchy_tree/install/helpers"
sed -e "s|^pam_stack_lock=/run/omarchy-pam-stack.lock$|pam_stack_lock=$test_tmp/pam-stack.lock|" "$helper" >"$omarchy_tree/install/helpers/pam-stack.sh"
setup_copy="$test_tmp/setup.sh"; retarget "$setup" >"$setup_copy"
remove_copy="$test_tmp/remove.sh"; retarget "$remove" >"$remove_copy"
! grep -qE '/etc/pam\.d|/var/backups/faceauth|/var/lib/faceauth|/etc/udev' "$setup_copy" "$remove_copy" || fail "the retargeted copies name no real path"
# FIDO2 setup writes the same two stacks. Its copy finds a key already
# registered in a scratch key file, so it goes straight to the PAM lines;
# only its key file paths and /etc/pam.d are retargeted, and the PAM line
# itself still names /etc/fido2/fido2.
fido2="$ROOT/bin/omarchy-security-fido2"
fido2_dir="$test_tmp/fido2"
mkdir -p "$fido2_dir"
echo "$USER:credential-handle,public-key,es256,+presence" >"$fido2_dir/fido2"
fido2_copy="$test_tmp/fido2.sh"
retarget "$fido2" | sed -e "s|^authdir=/etc/fido2$|authdir=$fido2_dir|" -e "s|^authfile=/etc/fido2/fido2$|authfile=$fido2_dir/fido2|" >"$fido2_copy"
! grep -q '/etc/pam\.d' "$fido2_copy" && grep -q "^authfile=$fido2_dir/fido2$" "$fido2_copy" || fail "the FIDO2 copy is retargeted at the scratch tree"
pass "the scripts name the PAM service as expected, and the test drives retargeted copies"

run_script() {
  local script=$1 camera=$2 enroll=$3 auth=$4
  shift 4
  [[ $script == "$setup" ]] && script=$setup_copy
  [[ $script == "$remove" ]] && script=$remove_copy
  : >"$calls"
  # keep_pam=1 leaves the sudo stack as the previous run left it.
  (( ${keep_pam:-0} )) || printf 'auth include system-auth\n' >"$pamd/sudo"
  TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store" TEST_UDEV="$udev" TEST_IR_RULE="${ir_rule:-rule}" TEST_CAMERA="$camera" TEST_ENROLL="$enroll" TEST_AUTH="$auth" \
    TEST_DOCTOR="${doctor:-pass}" TEST_INSTALL_FAIL="${TEST_INSTALL_FAIL:-0}" TEST_INSTALL_FAIL_FOR="${TEST_INSTALL_FAIL_FOR:-}" OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH" bash "$script" "$@" </dev/null >"$out" 2>&1
}

# FIDO2 setup against the stacks as they stand.
run_fido2() {
  : >"$calls"
  TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store" \
    OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH" bash "$fido2_copy" </dev/null >"$out" 2>&1
}

# Setup on the good path with a terminal on stdin, as the menu's floating
# terminal gives it; $1 is what gum answers.
run_setup_tty() {
  : >"$calls"
  rm -f "$calls.gum"
  printf 'auth include system-auth\n' >"$pamd/sudo"
  TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store" TEST_CAMERA=present TEST_ENROLL=ok TEST_AUTH=match \
    TEST_DOCTOR=pass TEST_GUM="$1" OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH" script -qec "bash '$setup_copy'" /dev/null </dev/null >"$out" 2>&1
}

# No IR camera: nothing is installed and nothing is written.
rm -f "$pamd/omarchy-lock-face"
run_script "$setup" absent ok match && fail "setup without an IR camera fails"
! grep -q omarchy-pkg-add "$calls" || fail "setup installs nothing without an IR camera" "$(cat "$calls")"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "setup writes no PAM service without an IR camera"
pass "setup refuses without an IR camera before installing anything"

# The kernel cannot drive the illuminator (the stock ov7251 driver has no
# strobe control): the daemon would refuse every attempt, so setup stops
# after the daemon package and before the models and enrollment, and says why.
rm -f "$pamd/omarchy-lock-face"
doctor=illuminator-warn run_script "$setup" present ok match && fail "setup without a strobe control fails"
grep -qx $'omarchy-pkg-add\tomarchy-faceauth' "$calls" || fail "setup installs the daemon package alone for the check" "$(cat "$calls")"
grep -q $'faceauth\tdoctor\t--json' "$calls" || fail "setup asks doctor before enrolling" "$(cat "$calls")"
! grep -q 'omarchy-faceauth-models' "$calls" || fail "setup installs no models when the illuminator cannot be driven" "$(cat "$calls")"
! grep -q $'models\tfetch' "$calls" || fail "setup fetches no models when the illuminator cannot be driven" "$(cat "$calls")"
! grep -q $'systemctl\tenable' "$calls" || fail "setup enables no service when the illuminator cannot be driven" "$(cat "$calls")"
grep -q 'cannot drive the infrared illuminator' "$out" || fail "setup names the illuminator as the reason" "$(cat "$out")"
grep -q 'camera.illuminator: warn' "$out" || fail "setup prints the doctor row it stopped on" "$(cat "$out")"
grep -q 'The face models were not downloaded' "$out" || fail "setup says the models were not downloaded" "$(cat "$out")"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "setup writes no PAM service when the illuminator cannot be driven"
[[ $(cat "$pamd/sudo") == "auth include system-auth" ]] || fail "setup leaves the sudo stack alone when the illuminator cannot be driven" "$(cat "$pamd/sudo")"
pass "setup stops before the models download and enrollment when the kernel cannot drive the illuminator"

# The daemon cannot open the camera at all: same stop, its own message.
rm -f "$pamd/omarchy-lock-face"
doctor=ir-fail run_script "$setup" present ok match && fail "setup with an unopenable camera fails"
! grep -q 'omarchy-faceauth-models' "$calls" || fail "setup installs no models when the daemon cannot open the camera" "$(cat "$calls")"
! grep -q $'systemctl\tenable' "$calls" || fail "setup enables no service when the daemon cannot open the camera" "$(cat "$calls")"
grep -q 'cannot open the infrared camera' "$out" || fail "setup names the camera as the reason" "$(cat "$out")"
grep -q 'The face models were not downloaded' "$out" || fail "setup says the models were not downloaded" "$(cat "$out")"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "setup writes no PAM service when the daemon cannot open the camera"
pass "setup stops before the models download and enrollment when the daemon cannot open the camera"

# Regression (round 17, 17-N-1): an answer from doctor that is not its list of
# rows ends setup with the same message, never without a word.
for answer in 'faceauth: daemon not running' null '{"result":"error","message":"camera busy"}' '[7]' ''; do
  rm -f "$pamd/omarchy-lock-face"
  status=0
  doctor="raw:$answer" run_script "$setup" present ok match || status=$?
  (( status == 1 )) || fail "setup stops with its own status when doctor answers '$answer'" "$status: $(cat "$out")"
  grep -q 'camera.ir: no answer from faceauth doctor' "$out" && grep -q 'The face models were not downloaded' "$out" ||
    fail "setup says why it stopped when doctor answers '$answer'" "$(cat "$out")"
  ! grep -q 'omarchy-faceauth-models' "$calls" || fail "setup installs no models when doctor answers '$answer'" "$(cat "$calls")"
done
pass "setup says why it stops when doctor's answer cannot be read"

# A machine where an earlier setup stopped at the check keeps the daemon
# package; once the check passes, setup adds only the models.
rm -f "$pamd/omarchy-lock-face"
TEST_PKG=daemon run_script "$setup" present ok match || fail "setup succeeds with only the daemon package installed" "$(cat "$out")"
! grep -qx $'omarchy-pkg-add\tomarchy-faceauth' "$calls" || fail "setup does not install the daemon package again" "$(cat "$calls")"
grep -qx $'omarchy-pkg-add\tomarchy-faceauth-models' "$calls" || fail "setup installs the models once the check passes" "$(cat "$calls")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
pass "setup after a stopped run installs only the models"

# Enrollment fails: no PAM service.
rm -f "$pamd/omarchy-lock-face"
run_script "$setup" present fail match && fail "setup with a failed enrollment fails"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "setup writes no PAM service when enrollment fails"
pass "setup writes no PAM service when enrollment fails"

# Enrollment succeeds but the verification scan does not match: no PAM service.
rm -f "$pamd/omarchy-lock-face"
run_script "$setup" present ok nomatch && fail "setup with a failed verification fails"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "setup writes no PAM service when verification fails"
! grep -q pam_faceauth "$pamd/sudo" || fail "setup leaves the sudo stack alone when verification fails"
grep -q $'faceauth\tauth\t--user' "$calls" || fail "setup verifies the enrollment with a scan" "$(cat "$calls")"
pass "setup writes no PAM service when the verification scan does not match"

# The good path: install the daemon package, check the camera, install the
# models package, enable, enroll, verify, then the PAM services. The models
# come with their package, so nothing is fetched.
rm -f "$pamd/omarchy-lock-face"
run_script "$setup" present ok match || fail "setup succeeds with a camera, an enrollment and a match" "$(cat "$calls")"
grep -q $'omarchy-bar\tput\tomarchy.faceauth.presence\t--before\tomarchy.power' "$calls" || fail "setup puts the walk-away widget on the bar after the match" "$(cat "$calls")"
# Regression (round 8, K-4): enrollment can turn the watch on for the user,
# so the widget, which reads the daemon only every five minutes, is told to
# read again once it is on the bar, after the daemon answers a read.
put_line=$(grep -n $'^omarchy-bar\tput' "$calls" | head -1 | cut -d: -f1)
refresh_line=$(grep -nx $'omarchy-shell\t-q\tomarchy.faceauth.presence\trefresh' "$calls" | head -1 | cut -d: -f1)
read_line=$(grep -nx $'faceauth\tpresence\tmode' "$calls" | tail -1 | cut -d: -f1)
[[ -n $put_line && -n $refresh_line && -n $read_line ]] && (( put_line < read_line && read_line < refresh_line )) || fail "setup refreshes the walk-away widget after putting it on the bar, once the daemon answers" "$(cat "$calls")"
enrol_line=$(grep -n $'faceauth\tenroll' "$calls" | head -1 | cut -d: -f1)
write_line=$(grep -n $'sudo\tinstall\t-m\t644' "$calls" | head -1 | cut -d: -f1)
[[ -n $write_line ]] && (( enrol_line < write_line )) || fail "the PAM service is written only after enrollment" "$(cat "$calls")"
! grep -q $'sudo\ttee' "$calls" || fail "every PAM file is published whole from a root stage, none through tee" "$(cat "$calls")"
! grep -q $'models\tfetch' "$calls" || fail "setup fetches no models; the models package ships them" "$(cat "$calls")"
add_line=$(grep -nx $'omarchy-pkg-add\tomarchy-faceauth' "$calls" | head -1 | cut -d: -f1)
doctor_line=$(grep -n $'faceauth\tdoctor' "$calls" | head -1 | cut -d: -f1)
models_line=$(grep -nx $'omarchy-pkg-add\tomarchy-faceauth-models' "$calls" | head -1 | cut -d: -f1)
enable_line=$(grep -n $'systemctl\tenable' "$calls" | head -1 | cut -d: -f1)
[[ -n $add_line && -n $models_line ]] || fail "setup installs the daemon package and the models package in separate calls" "$(cat "$calls")"
(( add_line < doctor_line && doctor_line < models_line && models_line < enable_line )) || fail "doctor runs after the daemon install, the models install after doctor, and both before the service is enabled" "$(cat "$calls")"
# Each PAM file is pinned line for line, so a stack that also lets anyone in
# (a pam_permit line, a changed control) fails here rather than passing a grep.
lock_face_expected='#%PAM-1.0
auth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock timeout=8
auth       required                    pam_deny.so
account    include                     system-local-login'
[[ $(cat "$pamd/omarchy-lock-face") == "$lock_face_expected" ]] || fail "the lock-face service is the face line closed by pam_deny, and nothing else" "$(cat "$pamd/omarchy-lock-face")"
# The sudo consent line is first and sufficient, so a shake falls to the
# terminal prompt; setup adds that one line and nothing else.
sudo_expected='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent
auth include system-auth'
[[ $(cat "$pamd/sudo") == "$sudo_expected" ]] || fail "setup puts one consent line at the top of the sudo stack and nothing else" "$(cat "$pamd/sudo")"
! grep -q 'pre-face' "$calls" || fail "setup keeps no backup of the stacks it changes" "$(cat "$calls")"
[[ -z $(ls -A "$backups" | grep -v polkit-1.created-by-faceauth) ]] || fail "the marker is the only file setup keeps outside /etc/pam.d" "$(ls -A "$backups")"
[[ -f $pamd/polkit-1 && -f $backups/polkit-1.created-by-faceauth ]] || fail "setup creates polkit-1 when absent and remembers that it did"
# The created polkit-1 ends the stack on the user's no, so the agent can
# cancel, and otherwise carries the vendor stack.
polkit_expected='#%PAM-1.0
auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent
auth       include      system-auth
account    include      system-auth
password   include      system-auth
session    include      system-auth'
[[ $(cat "$pamd/polkit-1") == "$polkit_expected" ]] || fail "the created polkit-1 is the consent line over the vendor stack, and nothing else" "$(cat "$pamd/polkit-1")"
# The walk-through records the gestures after the looks, in the same run
# as the enrollment; setup no longer makes a separate calibration call.
grep -q $'faceauth\tenroll.*--guided' "$calls" || fail "setup enrolls through the walk-through, which records the person's gestures" "$(cat "$calls")"
grep -q $'faceauth\tcalibrate' "$calls" && fail "setup makes no separate calibration call" "$(cat "$calls")"
[[ ! -e $pamd/omarchy-lock-fido2 ]] || fail "without FIDO2 set up, face setup writes no key lane" "$(cat "$pamd/omarchy-lock-fido2")"
pass "setup installs, enrolls, verifies, and only then writes the lock-face PAM service"

# Mike's ruling (fix round 11): setup locks the IR capture node faceauth
# reads its frames from, with the rule faceauth itself prints, published
# whole from a root stage, then reloads udev and replays the video nodes.
ir_rule_expected='ACTION!="remove", SUBSYSTEM=="video4linux", KERNEL=="video*", ATTR{name}=="ipu3-cio2 1", SUBSYSTEMS=="pci", KERNELS=="0000:00:14.3", TAG-="uaccess", GROUP="root", MODE="0600"'
[[ -f $udev/72-faceauth-ir-node.rules ]] || fail "setup writes the IR capture node's rule" "$(cat "$calls")"
(( $(grep -cxF "$ir_rule_expected" "$udev/72-faceauth-ir-node.rules") == 1 )) || fail "the rule file holds faceauth's rule once" "$(cat "$udev/72-faceauth-ir-node.rules")"
(( $(grep -cv '^#' "$udev/72-faceauth-ir-node.rules") == 1 )) || fail "and nothing else but comments" "$(cat "$udev/72-faceauth-ir-node.rules")"
rule_line=$(grep -n $'faceauth\tcam\tir-rule' "$calls" | head -1 | cut -d: -f1)
publish_line=$(grep -nF $'sudo\tmv\t-Tf\t--\t'"$udev"'/.72-faceauth-ir-node.rules.omarchy.' "$calls" | head -1 | cut -d: -f1)
reload_line=$(grep -n $'sudo\tudevadm\tcontrol\t--reload' "$calls" | head -1 | cut -d: -f1)
trigger_line=$(grep -n $'sudo\tudevadm\ttrigger\t--action=change\t--subsystem-match=video4linux' "$calls" | head -1 | cut -d: -f1)
[[ -n $rule_line && -n $publish_line && -n $reload_line && -n $trigger_line ]] && (( rule_line < publish_line && publish_line < reload_line && reload_line < trigger_line )) || fail "the rule is asked of faceauth, published, then udev reloads and replays" "$(cat "$calls")"
pass "setup locks the IR capture node with faceauth's own rule"

# Left open: faceauth says why, setup says so and goes on.
rm -f "$pamd/omarchy-lock-face" "$udev/72-faceauth-ir-node.rules"
ir_rule=open run_script "$setup" present ok match || fail "setup succeeds when the IR capture node is left open" "$(cat "$out")"
[[ ! -e $udev/72-faceauth-ir-node.rules ]] || fail "no rule is written for a node faceauth leaves open"
! grep -q $'sudo\tudevadm' "$calls" || fail "udev is not touched when nothing is written" "$(cat "$calls")"
grep -q 'offers colour formats too' "$out" && grep -q 'stays open to your account' "$out" || fail "setup passes faceauth's reason on" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds again for the removal below" "$(cat "$out")"
pass "setup leaves the IR capture node open, and says why, when faceauth does"

# A USB camera's rule is two lines; setup writes both, in order.
rm -f "$pamd/omarchy-lock-face" "$udev/72-faceauth-ir-node.rules"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
ir_rule=usb run_script "$setup" present ok match || fail "setup succeeds with a USB camera's rule" "$(cat "$out")"
(( $(grep -cv '^#' "$udev/72-faceauth-ir-node.rules") == 2 )) || fail "both lines of the rule are written" "$(cat "$udev/72-faceauth-ir-node.rules")"
grep -v '^#' "$udev/72-faceauth-ir-node.rules" | head -1 | grep -q 'ENV{FACEAUTH_IR_NODE}="1"' || fail "the marking line comes first" "$(cat "$udev/72-faceauth-ir-node.rules")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds again for the removal below" "$(cat "$out")"
pass "setup writes a USB camera's two-line rule whole"

# Setup writes FaceAuth's own lines, byte for byte: the sudo and polkit-1
# lines and the omarchy-lock-face block of packaging/pam-example.txt in the
# omarchy-faceauth source. That file ships in neither this repo nor the
# package, so its lines are pinned here from it; a change on either side has
# to be made on both.
pam_example_sudo='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
pam_example_polkit='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
pam_example_lock_face='auth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock timeout=8
auth       required                    pam_deny.so
account    include                     system-local-login'
(( $(grep -cxF "$pam_example_sudo" "$pamd/sudo") == 1 )) || fail "setup's sudo line is the example's" "$(cat "$pamd/sudo")"
(( $(grep -cxF "$pam_example_polkit" "$pamd/polkit-1") == 1 )) || fail "setup's polkit-1 line is the example's" "$(cat "$pamd/polkit-1")"
[[ $(sed 1d "$pamd/omarchy-lock-face") == "$pam_example_lock_face" ]] || fail "setup's lock-face service is the example's block" "$(cat "$pamd/omarchy-lock-face")"
pass "setup writes the sudo, polkit-1 and lock-face lines of FaceAuth's pam-example"

# Never under sudo: the enrollment would be root's. EUID is read-only in
# bash, so the guard is asserted on the source.
grep -q '(( EUID == 0 ))' "$setup" || fail "setup refuses to run as root"
grep -q '(( EUID == 0 ))' "$remove" || fail "removal refuses to run as root"
pass "setup and removal carry the root guard"

# Removal takes the PAM service out before the package. The sudo stack is
# left as the good path wrote it, so the strip has a line to take out.
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds" "$(cat "$calls")"
grep -q $'omarchy-plugin-disable\tomarchy.faceauth.presence' "$calls" || fail "removal takes the walk-away widget off the bar" "$(cat "$calls")"
[[ ! -e $pamd/omarchy-lock-face ]] || fail "removal deletes the lock-face PAM service"
rm_line=$(grep -n $'sudo\trm' "$calls" | head -1 | cut -d: -f1)
drop_line=$(grep -n 'omarchy-pkg-drop' "$calls" | head -1 | cut -d: -f1)
(( rm_line < drop_line )) || fail "the PAM service goes before the package" "$(cat "$calls")"
grep -q $'omarchy-pkg-drop\tomarchy-faceauth\tomarchy-faceauth-models' "$calls" || fail "removal drops the models package with the main one" "$(cat "$calls")"
grep -q $'faceauth\ttemplates\tdelete' "$calls" || fail "removal deletes the templates by default" "$(cat "$calls")"
! grep -q pam_faceauth "$pamd/sudo" || fail "removal takes the consent line off the sudo stack" "$(cat "$pamd/sudo")"
[[ $(cat "$pamd/sudo") == "auth include system-auth" ]] || fail "removal leaves the sudo stack as it was before setup" "$(cat "$pamd/sudo")"
grep -qF $'sudo\tmv\t-Tf\t--\t' "$calls" && ! grep -qF $'sudo\tsed' "$calls" || fail "removal replaces the stack whole under the PAM edit lock, never in place" "$(cat "$calls")"
! grep -q $'sudo\tcp\|pre-face' "$calls" || fail "removal restores nothing from a backup" "$(cat "$calls")"
[[ ! -e $pamd/polkit-1 ]] || fail "removal deletes the polkit-1 file that setup created"
[[ ! -e $backups/polkit-1.created-by-faceauth ]] || fail "removal deletes the marker with the file it stood for"
[[ ! -d $backups ]] || fail "removal takes the marker directory away with the marker" "$(ls -A "$backups")"
[[ ! -e $udev/72-faceauth-ir-node.rules ]] || fail "removal deletes the IR capture node's rule" "$(cat "$udev/72-faceauth-ir-node.rules")"
# Fix round 13 (Codex 6, Opus nit): the node is given back, then replayed
# with add events, since 50-udev-default.rules sets a video node's group on
# add alone, and doctor reads it after.
line_of() { grep -n "$1" "$calls" | head -1 | cut -d: -f1 || true; }
reload_line=$(line_of $'sudo\tudevadm\tcontrol\t--reload')
reset_line=$(line_of $'sudo\tfaceauth\tcam\tir-reset')
add_line=$(line_of $'sudo\tudevadm\ttrigger\t--action=add\t--subsystem-match=video4linux')
settle_line=$(line_of $'sudo\tudevadm\tsettle\t--timeout=10')
doctor_line=$(grep -n $'faceauth\tdoctor\t--json' "$calls" | tail -1 | cut -d: -f1 || true)
[[ -n $reload_line && -n $reset_line && -n $add_line && -n $settle_line && -n $doctor_line ]] &&
  (( reload_line < reset_line && reset_line < add_line && add_line < settle_line && settle_line < doctor_line )) ||
  fail "removal reloads udev, gives the node back, replays the video nodes' add events and has doctor read the node, in that order" "$(cat "$calls")"
! grep -q $'udevadm\ttrigger\t--action=change' "$calls" || fail "removal replays add events, not change" "$(cat "$calls")"
! grep -q "still locked" "$out" || fail "nothing said of a lock when doctor finds none" "$(cat "$out")"
pass "removal takes the PAM service out first, deletes the templates and the IR node's lock, then drops the package"

# Doctor still finding the lock: said in red, and the removal goes on.
printf '%s\n' "$ir_rule_expected" >"$udev/72-faceauth-ir-node.rules"
doctor=ir-capture-fail keep_pam=1 run_script "$remove" present ok match || fail "removal goes on when the node is still locked" "$(cat "$out")"
grep -q "still locked though no rule holds it" "$out" || fail "removal says when the IR capture node is still locked" "$(cat "$out")"
pass "removal says when doctor still finds the IR capture node locked"

: >"$calls"
run_script "$remove" present ok match --keep-templates || fail "removal with --keep-templates succeeds"
! grep -q $'templates\tdelete' "$calls" || fail "--keep-templates keeps the templates" "$(cat "$calls")"
pass "removal keeps the templates when asked"

run_script "$remove" present ok match --bogus && fail "removal rejects an unknown flag before deleting anything"
pass "removal rejects an unknown flag"

# A FIDO2 line added after face was set up must survive removal: only our
# line goes.
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds before the later change" "$(cat "$calls")"
/usr/bin/sed -i '2i auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' "$pamd/sudo"
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds after a later change" "$(cat "$calls")"
grep -q pam_u2f.so "$pamd/sudo" || fail "removal keeps a pam_u2f line added after setup" "$(cat "$pamd/sudo")"
! grep -q pam_faceauth "$pamd/sudo" || fail "removal still takes our line off a changed stack" "$(cat "$pamd/sudo")"
(( $(grep -c . "$pamd/sudo") == 2 )) || fail "removal leaves the changed stack otherwise as it was" "$(cat "$pamd/sudo")"
pass "removal strips only our line when the stack changed after setup"

# Fingerprint set up first: the face line goes after its line, so a touch on
# the reader still answers first and the face window, which has no deadline
# and cannot ask the reader yet, never sits above it. The clamshell gate
# fingerprint puts before its own line stays exactly there.
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
printf 'auth      [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed\nauth      sufficient pam_fprintd.so\nauth include system-auth\n' >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on a stack with a fingerprint line" "$(cat "$calls")"
[[ $(sed -n 1p "$pamd/sudo") == *omarchy-hw-laptop-closed* && $(sed -n 2p "$pamd/sudo") == *pam_fprintd.so* ]] || fail "the fingerprint gate and line keep their places" "$(cat "$pamd/sudo")"
[[ $(sed -n 3p "$pamd/sudo") == "${sudo_expected%%$'\n'*}" ]] || fail "the face line goes right after the fingerprint line" "$(cat "$pamd/sudo")"
[[ $(sed -n 4p "$pamd/sudo") == "auth include system-auth" ]] && (( $(grep -c . "$pamd/sudo") == 4 )) || fail "nothing else moves" "$(cat "$pamd/sudo")"
# A fingerprint line below the password is not an order Omarchy writes, so
# setup stops with 2, names it and changes nothing.
printf 'auth include system-auth\nauth      sufficient pam_fprintd.so\n' >"$pamd/sudo"
rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
(( rc == 2 )) && [[ ! -s $calls && $(cat "$pamd/sudo") == $'auth include system-auth\nauth      sufficient pam_fprintd.so' ]] || fail "setup stops with 2, changing nothing, on a fingerprint line below the password" "rc=$rc $(cat "$out" "$calls")"
grep -qF 'auth      sufficient pam_fprintd.so (line 2 ' "$out" || fail "setup names the fingerprint line and its number" "$(cat "$out")"
pass "setup puts the face line after a fingerprint line, never above it, and refuses a fingerprint line below the password"

# FIDO2 set up first: face setup takes the key over. Our pam_u2f line comes
# out, and the face daemon's key-fallback line goes right below the face
# line in its place, with the options it had, so every use of the key goes
# through the daemon; no pam_u2f line stays. A FIDO2 line setup did not
# write stays where it is, and face goes after it.
u2f_sudo='auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'
u2f_polkit='auth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'
face_sudo=${sudo_expected%%$'\n'*}
fb='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue'
# The jump form an earlier setup wrote; read as ours and written back plain.
face_jump='auth      [success=done authinfo_unavail=1 default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
new_order="$face_sudo
$fb
auth include system-auth"
no_u2f() {
  ! grep -qE '^[^#]*pam_u2f\.so' "$@" || fail "no pam_u2f line once face is set up" "$(grep -H pam_u2f "$@")"
}
printf '%s\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on a stack with our FIDO2 line" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "$new_order" ]] || fail "our FIDO2 line becomes the daemon's key-fallback line right below the face line" "$(cat "$pamd/sudo")"
no_u2f "$pamd/sudo"
printf '%s\nauth include system-auth\n' "$u2f_sudo userverification=1" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on our FIDO2 line with user verification" "$(cat "$calls")"
[[ $(sed -n 2p "$pamd/sudo") == "$fb userverification=1" ]] || fail "the key-fallback line mirrors the options our line had" "$(cat "$pamd/sudo")"
no_u2f "$pamd/sudo"
printf 'auth sufficient pam_u2f.so cue pinverification=1\nauth include system-auth\n' >"$pamd/sudo"
rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
(( rc == 2 )) && [[ $(sed -n 1p "$pamd/sudo") == 'auth sufficient pam_u2f.so cue pinverification=1' ]] && ! grep -q pam_faceauth "$pamd/sudo" || fail "a FIDO2 line setup did not write (no key file) stops face setup, and the stack is left as it was" "rc=$rc $(cat "$pamd/sudo")"
printf 'auth      [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed\nauth      sufficient pam_fprintd.so\n%s\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on a stack with fingerprint and FIDO2 lines" "$(cat "$calls")"
[[ $(sed -n 2p "$pamd/sudo") == *pam_fprintd.so* && $(sed -n 3p "$pamd/sudo") == "$face_sudo" && $(sed -n 4p "$pamd/sudo") == "$fb" ]] || fail "the face line goes after the fingerprint line, the key line right below it" "$(cat "$pamd/sudo")"
no_u2f "$pamd/sudo"
[[ -z $(ls -A "$pamd" | grep '\.omarchy\.') ]] || fail "no stage is left beside the stack"
pass "face setup turns our FIDO2 line into the daemon's key-fallback line below a fingerprint line, and stops on a FIDO2 line it did not write"

# Comments do not count: a `# pam_faceauth.so` or `# pam_u2f.so` comment is
# neither placed nor removed, and the lines land as they would without it.
printf '# pam_faceauth.so runs first here\n%s\n# auth sufficient pam_u2f.so pinverification=1\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on a stack with commented module names" "$(cat "$out")"
commented_expected="$face_sudo
$fb
# pam_faceauth.so runs first here
# auth sufficient pam_u2f.so pinverification=1
auth include system-auth"
[[ $(cat "$pamd/sudo") == "$commented_expected" ]] || fail "comments that name the modules are kept, and the key line lands below the face line" "$(cat "$pamd/sudo")"
printf '# pam_faceauth.so\n%s\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
run_fido2 || fail "FIDO2 setup succeeds on a stack with a commented face line" "$(cat "$out")"
[[ $(sed -n 1p "$pamd/sudo") == '# pam_faceauth.so' && $(sed -n 2p "$pamd/sudo") == "$face_sudo" && $(sed -n 3p "$pamd/sudo") == "$fb" ]] || fail "FIDO2 setup places the key line below the active face line, not the comment" "$(cat "$pamd/sudo")"
grep -q 'Configuring sudo to take the key through face authentication' "$out" || fail "FIDO2 setup says the key goes through face" "$(cat "$out")"
no_u2f "$pamd/sudo"
pass "commented module names are neither placed nor removed"

# A stack from before the window could ask the key has our FIDO2 line above
# our own face line, and one from the last round the jump form. A face
# setup rerun puts face first, below the header (round 12), and a FIDO2
# rerun keeps it where it is, each with the key line below it; a FIDO2 line
# setup did not write stays.
old_order="$u2f_sudo
$face_jump
#%PAM-1.0
auth include system-auth"
printf '%s\n' "$old_order" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on the old order" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == $'#%PAM-1.0\n'"$face_sudo"$'\n'"$fb"$'\nauth include system-auth' ]] || fail "a face setup rerun puts the face line first below the header, plain, with the key line below it" "$(cat "$pamd/sudo")"
grep -q 'Moving the face line in sudo into place' "$out" || fail "setup says it moved the line" "$(cat "$out")"
printf '%s\n' "$old_order" >"$pamd/sudo"
run_fido2 || fail "FIDO2 setup succeeds on the old order" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$face_sudo"$'\n'"$fb"$'\n#%PAM-1.0\nauth include system-auth' ]] || fail "a FIDO2 setup rerun turns the FIDO2 line into the key line below the face line" "$(cat "$pamd/sudo")"
printf 'auth sufficient pam_u2f.so pinverification=1\n%s\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
rc=0; run_fido2 || rc=$?
(( rc == 2 )) && [[ $(cat "$pamd/sudo") == 'auth sufficient pam_u2f.so pinverification=1'$'\n'"$face_sudo"$'\nauth include system-auth' ]] || fail "with face set up, FIDO2 setup stops on a FIDO2 line it did not write and changes nothing" "rc=$rc $(cat "$pamd/sudo")"
grep -q 'sudo has a FIDO2 line face authentication cannot take over' "$out" || fail "FIDO2 setup says why" "$(cat "$out")"
pass "a rerun of either setup puts the face line first and the key line below it on the old orders"

# Every order of fingerprint, face and FIDO2 setup ends in the same stacks:
# fingerprint, face, the face daemon's key line, then the password, with no
# pam_u2f line in either. The sudo face line is `sufficient`, so a refusal
# goes on to the key line and then the password; polkit's keeps
# auth_err=die, so a refusal there ends the request. Reruns change nothing.
fp_stack='auth      [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed
auth      sufficient pam_fprintd.so'
# Whichever setup runs last, the lock screen ends with the face daemon's key
# lane: FIDO2 setup writes it when face is set up, and face setup when
# FIDO2 is.
key_lane_expected='#%PAM-1.0
auth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock key-unlock
auth       required                    pam_deny.so
account    include                     system-local-login'
order_case() {
  local name=$1 step
  shift
  rm -rf "$backups"; mkdir -p "$backups"
  rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  printf '%s\nauth include system-auth\n' "$fp_stack" >"$pamd/sudo"
  printf '#%%PAM-1.0\n%s\nauth       include      system-auth\naccount    include      system-auth\n' "$fp_stack" >"$pamd/polkit-1"
  for step in "$@"; do
    case $step in
      face) keep_pam=1 run_script "$setup" present ok match || fail "$name: face setup succeeds" "$(cat "$out")" ;;
      fido2) run_fido2 || fail "$name: FIDO2 setup succeeds" "$(cat "$out")" ;;
    esac
  done
  [[ $(cat "$pamd/sudo") == "$fp_stack"$'\n'"$face_sudo"$'\n'"$fb"$'\nauth include system-auth' ]] || fail "$name: sudo ends fingerprint, face, the key line, password" "$(cat "$pamd/sudo")"
  [[ $(grep -E '^[^#]*pam_(fprintd|faceauth|u2f)\.so' "$pamd/polkit-1") == "${fp_stack#*$'\n'}"$'\n'"$pam_example_polkit"$'\n'"$fb" ]] || fail "$name: polkit-1 ends fingerprint, face, the key line" "$(cat "$pamd/polkit-1")"
  no_u2f "$pamd/sudo" "$pamd/polkit-1"
  (( $(grep -cxF "$pam_example_polkit" "$pamd/polkit-1") == 1 )) || fail "$name: the polkit face line keeps auth_err=die" "$(cat "$pamd/polkit-1")"
  [[ $(cat "$pamd/omarchy-lock-fido2" 2>&1) == "$key_lane_expected" ]] || fail "$name: the lock screen takes the key through the daemon's key-unlock lane" "$(cat "$pamd/omarchy-lock-fido2" 2>&1)"
  ! grep -q pam_u2f "$pamd"/omarchy-lock-* || fail "$name: no lock screen service asks the key through pam_u2f" "$(grep pam_u2f "$pamd"/omarchy-lock-*)"
}
order_case "fingerprint, face, FIDO2" face fido2
before_sudo=$(cat "$pamd/sudo"); before_polkit=$(cat "$pamd/polkit-1")
keep_pam=1 run_script "$setup" present ok match || fail "a face rerun succeeds" "$(cat "$out")"
grep -q 'sudo is already configured' "$out" || fail "a face rerun finds sudo in place" "$(cat "$out")"
run_fido2 || fail "a FIDO2 rerun succeeds" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" ]] || fail "reruns change neither stack" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
# A pam_u2f line added by hand anywhere in sudo or polkit-1 reads the key
# outside the daemon: the next setup stops with status 2 and says which line
# and how to fix it, changing nothing (the daemon meanwhile offers the key
# nowhere, which doctor reports).
before_polkit=$(cat "$pamd/polkit-1")
printf 'auth      sufficient pam_u2f.so cue authfile=/home/someone/keys\n' >>"$pamd/polkit-1"
rc=0; run_fido2 || rc=$?
(( rc == 2 )) || fail "FIDO2 setup stops beside a hand-added pam_u2f line" "rc=$rc $(cat "$out")"
grep -q 'polkit-1 has a FIDO2 line face authentication cannot take over' "$out" && grep -qF 'authfile=/home/someone/keys' "$out" || fail "setup names the file and the line" "$(cat "$out")"
grep -q 'cue authfile=/home/someone/keys' "$pamd/polkit-1" || fail "the hand-added line itself is left alone"
printf '%s\n' "$before_polkit" >"$pamd/polkit-1"
order_case "fingerprint, FIDO2, face" fido2 face
# Face removal turns the key line back into our pam_u2f line, so the key
# keeps working for sudo without face, takes the face lines and the lock
# screen's key lane, under the lock, and leaves fingerprint where it was.
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds with the key lane set up" "$(cat "$out")"
[[ ! -e $pamd/omarchy-lock-fido2 ]] || fail "face removal deletes the key lane" "$(cat "$pamd/omarchy-lock-fido2")"
grep -Fxq $'sudo\trm\t-f\t--\t'"$pamd/omarchy-lock-fido2" "$calls" || fail "the key lane is removed under the PAM edit lock" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "$fp_stack"$'\n'"$u2f_sudo"$'\nauth include system-auth' ]] || fail "face removal restores our pam_u2f line where the key line was" "$(cat "$pamd/sudo")"
[[ $(grep -E '^[^#]*pam_(fprintd|faceauth|u2f)\.so' "$pamd/polkit-1") == "${fp_stack#*$'\n'}"$'\n'"$u2f_polkit" ]] || fail "and in polkit-1" "$(cat "$pamd/polkit-1")"
grep -q 'the security key goes back to its own FIDO2 line' "$out" || fail "removal says the key keeps working" "$(cat "$out")"
# The options the key line mirrored come back with it.
printf '%s\n%s\nauth include system-auth\n' "$face_sudo" "$fb pinverification=1 userverification=1" >"$pamd/sudo"
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds on a key line with options" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$u2f_sudo pinverification=1 userverification=1"$'\nauth include system-auth' ]] || fail "the PIN and user verification come back on the pam_u2f line" "$(cat "$pamd/sudo")"
rm -f "$pamd/polkit-1"
pass "every order of fingerprint, face and FIDO2 setup ends fingerprint, face, the daemon's key line and the password, no pam_u2f, polkit's auth_err=die and the key lane; a hand-added pam_u2f line stops setup; face removal restores pam_u2f"

# The polkit line's controls are pinned: success ends the stack, the user's
# no ends the request with no key and no password, and anything else goes
# on to the key line. Sudo's face line is `sufficient`: a no at a card the
# user saw goes on to the key line and the password (the shake-then-key
# path); the key line itself is refused by the daemon while locked.
[[ $pam_example_polkit == 'auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent' ]] || fail "polkit's face line ends the request on a refusal" "$pam_example_polkit"
[[ $face_sudo == 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent' ]] || fail "sudo's face line is sufficient, so a refusal goes on to the key line" "$face_sudo"
[[ $fb == 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue' ]] || fail "the key line is the daemon's, sufficient, so its failure goes on to the password" "$fb"
printf '%s\n%s\nauth include system-auth\n' "$face_jump" "$fb" >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on the old jump form" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$new_order" ]] || fail "the jump form is written back sufficient" "$(cat "$pamd/sudo")"
pass "the polkit face line keeps auth_err=die, and the sudo one and the key line are sufficient"

# Each change replaces the whole file in one step: when the root-owned copy
# cannot be written, the stack is left exactly as it was, setup says so,
# and no stage is left behind.
printf '%s\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
TEST_INSTALL_FAIL=1 keep_pam=1 run_script "$setup" present ok match && fail "setup fails when the stack cannot be replaced"
[[ $(cat "$pamd/sudo") == "$u2f_sudo"$'\nauth include system-auth' ]] || fail "a stack that could not be replaced is left as it was" "$(cat "$pamd/sudo")"
grep -q 'sudo could not be changed as intended and was left as it was' "$out" || fail "setup says the stack was left as it was" "$(cat "$out")"
[[ -z $(ls -A "$pamd" | grep '\.omarchy\.') ]] || fail "no stage is left behind" "$(ls -A "$pamd")"
pass "a stack that cannot be replaced is left exactly as it was"

# The lock screen's key lane that cannot be written fails setup, said out
# loud, rather than leave an older lane standing while setup reports done
# (Codex 6).
printf '%s\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-fido2"
printf '#%%PAM-1.0\nauth       required                    pam_u2f.so cue authfile=/etc/fido2/fido2\n' >"$pamd/omarchy-lock-fido2"
TEST_INSTALL_FAIL_FOR=omarchy-lock-fido2 keep_pam=1 run_script "$setup" present ok match && fail "setup fails when the key lane cannot be written"
grep -q "security key lane could not be changed as intended" "$out" || fail "setup says the lane failed" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$new_order" ]] || fail "the stacks themselves were written" "$(cat "$pamd/sudo")"
rm -f "$pamd/omarchy-lock-fido2" "$pamd/polkit-1"
pass "a key lane that cannot be written fails setup"
# Round 5 (Codex 1, Opus F2; Mike: faceauth takes over the key lines): face
# setup never leaves a pam_u2f line above face. A key line it cannot take
# over exactly (a word outside cue, pinverification= and userverification=,
# another key file or control, a second pam_u2f line, or a pam_u2f line
# beside a key-fallback line) stops setup with status 2 before anything is
# installed or changed, naming the file and the line and the way out.
for bad in \
  'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2 nodetect' \
  'auth sufficient pam_u2f.so cue authfile=/home/someone/keys' \
  'auth required pam_u2f.so cue authfile=/etc/fido2/fido2' \
  "$u2f_sudo"$'\n'"$u2f_sudo" \
  "$u2f_sudo"$'\n'"$fb" \
  "$fb"$'\n'"$fb"; do
  printf '%s\nauth include system-auth\n' "$bad" >"$pamd/sudo"
  before_sudo=$(cat "$pamd/sudo")
  printf '#%%PAM-1.0\nauth       include      system-auth\n' >"$pamd/polkit-1"
  before_polkit=$(cat "$pamd/polkit-1")
  rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  rc=0
  keep_pam=1 run_script "$setup" present ok match || rc=$?
  (( rc == 2 )) || fail "setup stops with status 2 on a key line it cannot take over ($bad)" "rc=$rc $(cat "$out")"
  [[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" ]] || fail "nothing is changed ($bad)" "$(cat "$pamd/sudo")"
  [[ ! -e $pamd/omarchy-lock-face ]] || fail "no lock service is written ($bad)"
  ! grep -q 'omarchy-pkg-add' "$calls" || fail "nothing is installed ($bad)" "$(cat "$calls")"
  ! grep -qE $'sudo\t(install|mv|mktemp)' "$calls" || fail "no stack is staged ($bad)" "$(cat "$calls")"
  grep -q 'sudo has a FIDO2 line face authentication cannot take over' "$out" || fail "setup names the file ($bad)" "$(cat "$out")"
  grep -qF "${bad##*$'\n'}" "$out" || fail "setup names the line ($bad)" "$(cat "$out")"
  grep -q 'Remove > Security > Fido2' "$out" || fail "setup says how to fix it ($bad)" "$(cat "$out")"
done
# The same in polkit-1, with sudo in order.
printf '%s\nauth include system-auth\n' "$u2f_sudo" >"$pamd/sudo"
printf '#%%PAM-1.0\nauth      sufficient pam_u2f.so cue authfile=/etc/fido2/fido2 interactive\nauth       include      system-auth\n' >"$pamd/polkit-1"
before_sudo=$(cat "$pamd/sudo"); before_polkit=$(cat "$pamd/polkit-1")
rc=0
keep_pam=1 run_script "$setup" present ok match || rc=$?
(( rc == 2 )) && [[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" ]] || fail "a line polkit-1 cannot take over stops setup before sudo is touched" "rc=$rc $(cat "$pamd/sudo")"
grep -q 'polkit-1 has a FIDO2 line face authentication cannot take over' "$out" || fail "setup names polkit-1" "$(cat "$out")"
rm -f "$pamd/polkit-1"
pass "face setup stops with status 2 before changing anything on a key line it cannot take over, and says which and how to fix it"

# Round 5 (Codex 2, Opus F1): a key-fallback line with a word the scripts do
# not mirror, or one said twice, is never rewritten with defaults: every
# mode leaves the stack as it is and returns 2. And a rewrite must carry the
# key line's policy exactly (pam_stack_landed).
(
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  for odd in "$fb pinverification=1 userverification=1 timeout=45" "$fb pinverification=1 pinverification=0" "$fb cue"; do
    for mode in face fido2 unface; do
      printf '%s\n%s\nauth include system-auth\n' "$face_sudo" "$odd" >"$pamd/sudo"
      before=$(cat "$pamd/sudo")
      rc=0; pam_stack_place "$pamd/sudo" "$mode" "$face_sudo" || rc=$?
      (( rc == 2 )) || { echo "$mode on '$odd': rc=$rc"; cat "$pamd/sudo"; exit 1; }
      [[ $(cat "$pamd/sudo") == "$before" ]] || { echo "$mode on '$odd' changed the stack"; cat "$pamd/sudo"; exit 1; }
    done
  done
  old="$face_sudo"$'\n'"$fb pinverification=1 userverification=1"$'\nauth include system-auth'
  new="$face_sudo"$'\n'"$fb"$'\nauth include system-auth'
  ! pam_stack_landed face "$face_sudo" "$old" "$new" "$pamd/sudo" || { echo "landed took a dropped PIN"; exit 1; }
  new="$face_sudo"$'\n'"$fb pinverification=1 userverification=1"$'\nauth include system-auth'
  pam_stack_landed face "$face_sudo" "$old" "$new" "$pamd/sudo" || { echo "landed refused the same policy"; exit 1; }
) >"$out" 2>&1 || fail "a key line with an odd word is left alone with status 2, and a rewrite keeps the policy exactly" "$(cat "$out")"
pass "a key line with a word the scripts do not mirror, or one said twice, is never rewritten with defaults"

# Round 5 (Codex 4): a word absent, `=0` and `=1` are three different things
# to pam_u2f, and each comes through face setup and face removal as it was.
for words in '' ' pinverification=0' ' userverification=0' ' pinverification=1 userverification=0' ' pinverification=0 userverification=1'; do
  printf '%s\nauth include system-auth\n' "$u2f_sudo$words" >"$pamd/sudo"
  rm -f "$pamd/polkit-1"
  keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on '$words'" "$(cat "$out")"
  [[ $(sed -n 2p "$pamd/sudo") == "$fb$words" ]] || fail "the key line keeps '$words' exactly" "$(cat "$pamd/sudo")"
  keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds on '$words'" "$(cat "$out")"
  [[ $(cat "$pamd/sudo") == "$u2f_sudo$words"$'\nauth include system-auth' ]] || fail "removal restores '$words' exactly" "$(cat "$pamd/sudo")"
done
rm -f "$pamd/polkit-1"
pass "absent, =0 and =1 stay distinct through face setup and removal"

# Round 5 (Codex 6): the lock file is made private first, under umask 077,
# and only then root:wheel 0640, so no other account can open it while it
# is being made.
rm -f "$test_tmp/pam-stack.lock" "$test_tmp/pam-stack.lock.chowned"
(
  umask 022
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  : >"$calls"
  pam_stack_locked true || exit 1
  grep -Fxq $'touch-umask\t0077' "$calls" || exit 2
  [[ $(stat -c '%a' -- "$pam_stack_lock") == "640" ]] || exit 3
) >"$out" 2>&1 || fail "the lock file is made private first, then root:wheel 0640 (step $?)" "$(cat "$out" "$calls")"
pass "the lock file is made private first, then root:wheel 0640"

# Two edits at once are serialized: each reads, renders and publishes the
# stack under one lock, from a stage of its own, so neither writes over the
# other's change. Face and FIDO2 setup race here on one stack, with every
# root copy slowed down.
printf 'auth include system-auth\n' >"$pamd/sudo"
(
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store" TEST_INSTALL_SLOW=0.3
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  pam_stack_place "$pamd/sudo" face "$face_sudo" &
  first=$!
  pam_stack_place "$pamd/sudo" fido2 "" &
  second=$!
  wait "$first"
  wait "$second"
) >"$out" 2>&1 || true
[[ $(cat "$pamd/sudo") == "$new_order" ]] || fail "two edits at once both land, one after the other" "$(cat "$pamd/sudo")"
[[ -z $(ls -A "$pamd" | grep '\.omarchy\.') ]] || fail "no stage is left behind after the race" "$(ls -A "$pamd")"
pass "two edits at once are serialized, from stages of their own"

# The lock is the machine's, not a user's: a run from another account (its
# own runtime directory) waits for a holder of the one root-made lock file.
(
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  [[ $pam_stack_lock == "$test_tmp/pam-stack.lock" ]] || exit 1
  flock "$pam_stack_lock" sleep 1.5 &
  holder=$!
  sleep 0.3
  start=$(date +%s%N)
  XDG_RUNTIME_DIR="$test_tmp/another-user" pam_stack_locked true
  waited=$(( ($(date +%s%N) - start) / 1000000 ))
  wait "$holder"
  (( waited >= 900 ))
) >"$out" 2>&1 || fail "a run from another account waits for the machine-wide lock" "$(cat "$out")"
pass "the PAM edit lock is one root-made file for the whole machine"

# The lock file is made root:wheel 0640 whatever the umask, and checked on
# every use: under umask 077 root's touch makes it 0600, which nobody in
# wheel could open, so setup chowns and chmods it; a file that is not so is
# put right before any edit, and one that cannot be is refused.
rm -f "$test_tmp/pam-stack.lock" "$test_tmp/pam-stack.lock.chowned"
(
  umask 077
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  : >"$calls"
  pam_stack_locked true || exit 1
  [[ $(stat -c '%a' -- "$pam_stack_lock") == "640" ]] || exit 2
  grep -Fxq $'sudo\ttouch\t'"$pam_stack_lock" "$calls" || exit 3
  grep -Fxq $'sudo\tchown\troot:wheel\t'"$pam_stack_lock" "$calls" || exit 4
  grep -Fxq $'sudo\tchmod\t0640\t'"$pam_stack_lock" "$calls" || exit 5
  : >"$calls"
  pam_stack_locked true || exit 6
  ! grep -q $'sudo\t' "$calls" || exit 7
  /usr/bin/chmod 0644 "$pam_stack_lock"
  pam_stack_locked true || exit 8
  [[ $(stat -c '%a' -- "$pam_stack_lock") == "640" ]] || exit 9
  /usr/bin/chmod 0644 "$pam_stack_lock"
  TEST_CHMOD_FAIL=1 pam_stack_locked true && exit 10
  exit 0
) >"$out" 2>&1 || fail "the lock file is root:wheel 0640 under umask 077 and checked on every use (step $?)" "$(cat "$out" "$calls")"
pass "the lock file is made root:wheel 0640 whatever the umask and checked on every use"

# Removing face lines replaces the stack whole and keeps every other line
# where it was, and the key line turns back into our pam_u2f line; a
# polkit-1 that appears while setup waits for the lock gets our line rather
# than being written over.
(
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  printf '%s\n%s\n%s\n# pam_faceauth.so kept\nauth include system-auth\n' "$fp_stack" "$face_jump" "$fb" >"$pamd/sudo"
  pam_stack_place "$pamd/sudo" unface ""
  [[ $(cat "$pamd/sudo") == "$fp_stack"$'\n'"$u2f_sudo"$'\n# pam_faceauth.so kept\nauth include system-auth' ]] || { cat "$pamd/sudo"; exit 1; }
  rc=0; pam_stack_place "$pamd/sudo" unface "" || rc=$?
  (( rc == 1 )) || exit 1
  printf '#%%PAM-1.0\nauth       include      system-auth\n' >"$pamd/polkit-1"
  rc=0; pam_stack_create "$pamd/polkit-1" "not this" face "$pam_example_polkit" || rc=$?
  (( rc == 0 )) && [[ $(cat "$pamd/polkit-1") == $'#%PAM-1.0\n'"$pam_example_polkit"$'\nauth       include      system-auth' ]] || { cat "$pamd/polkit-1"; exit 1; }
  rm -f "$pamd/polkit-1"
  pam_stack_create "$pamd/polkit-1" $'#%PAM-1.0\nauth include system-auth' face "$pam_example_polkit"
  [[ $(cat "$pamd/polkit-1") == $'#%PAM-1.0\nauth include system-auth' ]] || exit 1
  rm -f "$pamd/polkit-1"
) >"$out" 2>&1 || fail "face lines come out whole, and a stack that appears meanwhile is edited, not replaced" "$(cat "$out")"
[[ -z $(ls -A "$pamd" | grep '\.omarchy\.') ]] || fail "no stage is left behind" "$(ls -A "$pamd")"
pass "face lines come out of a stack whole, and a stack that appears meanwhile is edited rather than written over"

# A face line setup did not write, one without consent for instance, would
# approve sudo on a plain look with no window; setup replaces it with its own
# instead of reporting the stack as already configured.
printf 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock\nauth include system-auth\n' >"$pamd/sudo"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds on a stack with a hand-added face line" "$(cat "$calls")"
(( $(grep -c pam_faceauth.so "$pamd/sudo") == 1 )) || fail "one face line remains" "$(cat "$pamd/sudo")"
grep -q 'pam_faceauth.so socket=/run/faceauth/sock consent' "$pamd/sudo" || fail "the remaining line is the consent one" "$(cat "$pamd/sudo")"
grep -q 'Replacing a face line in sudo' "$out" || fail "setup says it replaced the line" "$(cat "$out")"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds again on its own line" "$(cat "$calls")"
grep -q 'sudo is already configured' "$out" || fail "an exact match reads as already configured" "$(cat "$out")"
(( $(grep -c pam_faceauth.so "$pamd/sudo") == 1 )) || fail "a re-run adds no second line" "$(cat "$pamd/sudo")"
pass "setup replaces a face line it did not write and recognizes only its own"

# A polkit-1 that setup created is deleted only while it is still exactly what
# setup wrote. Fingerprint setup inserts pam_fprintd.so into
# the same file; deleting the file would take the fingerprint with it, so
# removal must strip only our line and keep the rest.
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds before a later fingerprint setup" "$(cat "$calls")"
[[ -f $backups/polkit-1.created-by-faceauth ]] || fail "setup remembers that it created polkit-1"
/usr/bin/cmp -s "$pamd/polkit-1" "$backups/polkit-1.created-by-faceauth" || fail "the marker is a copy of exactly what setup wrote" "$(cat "$backups/polkit-1.created-by-faceauth")"
/usr/bin/sed -i '1i auth      sufficient pam_fprintd.so' "$pamd/polkit-1"
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds after a fingerprint setup" "$(cat "$calls")"
[[ -f $pamd/polkit-1 ]] || fail "removal keeps a created polkit-1 that gained a fingerprint line"
grep -q pam_fprintd.so "$pamd/polkit-1" || fail "removal keeps the pam_fprintd line" "$(cat "$pamd/polkit-1")"
! grep -q pam_faceauth "$pamd/polkit-1" || fail "removal still takes our line out of the changed polkit-1" "$(cat "$pamd/polkit-1")"
grep -q '^auth       include      system-auth' "$pamd/polkit-1" || fail "the rest of the created stack stays" "$(cat "$pamd/polkit-1")"
[[ ! -e $backups/polkit-1.created-by-faceauth ]] || fail "removal drops its claim on a polkit-1 it no longer owns"
pass "removal keeps a created polkit-1 that gained a fingerprint line and strips only ours"

# A marker from an older setup is an empty file, so it never matches: the
# file is stripped, not deleted.
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds before an old-marker removal" "$(cat "$calls")"
: >"$backups/polkit-1.created-by-faceauth"
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds with an empty marker" "$(cat "$calls")"
[[ -f $pamd/polkit-1 ]] || fail "an empty marker does not license deleting polkit-1"
! grep -q pam_faceauth "$pamd/polkit-1" || fail "our line still goes with an empty marker" "$(cat "$pamd/polkit-1")"
pass "an empty marker from an older setup strips the face line instead of deleting the file"

# A polkit-1 that setup found gets the example's polkit-1 line, the same one a
# created file carries, and no marker: the file stays someone else's.
rm -rf "$backups"; mkdir -p "$backups"
printf '#%%PAM-1.0\nauth       include      system-auth\naccount    include      system-auth\n' >"$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup succeeds on a polkit-1 it found" "$(cat "$out")"
(( $(grep -cxF "$pam_example_polkit" "$pamd/polkit-1") == 1 )) || fail "setup puts the example's polkit-1 line into a stack it found" "$(cat "$pamd/polkit-1")"
(( $(grep -c . "$pamd/polkit-1") == 4 )) || fail "setup adds that one line and nothing else" "$(cat "$pamd/polkit-1")"
[[ ! -e $backups/polkit-1.created-by-faceauth ]] || fail "setup claims no polkit-1 it found"
rm -f "$pamd/polkit-1"
pass "setup puts the example's polkit-1 line into a polkit-1 it found, and claims no file"

# With the daemon stopped, the templates cannot go through it, so removal
# deletes the files itself: the template, sealed or plaintext (a machine
# without a TPM keeps <user>.json), and the blobs set aside as unreadable,
# this user's only. A neighbor whose name extends or hyphenates this one
# keeps everything.
seed_store() {
  rm -rf "$store"; mkdir -p "$store/gestures"
  : >"$store/$USER.cred"; : >"$store/$USER.json"; : >"$store/$USER.cred.unreadable-1700000000"
  : >"$store/other.cred"; : >"$store/$USER-x.json"; : >"$store/${USER}2.cred"; : >"$store/gestures/nod-other-1.txt"
}
seed_store
TEST_ACTIVE=no run_script "$remove" present ok match || fail "removal succeeds with the daemon stopped" "$(cat "$out")"
! grep -q $'faceauth\ttemplates\tdelete' "$calls" || fail "a stopped daemon is not asked to delete" "$(cat "$calls")"
[[ ! -e $store/$USER.cred ]] || fail "removal deletes the template directly when the daemon is stopped"
[[ ! -e $store/$USER.json ]] || fail "removal deletes the plaintext template of a machine without a TPM"
[[ ! -e $store/$USER.cred.unreadable-1700000000 ]] || fail "removal deletes the set-aside blob"
[[ -e $store/other.cred && -e $store/$USER-x.json && -e $store/${USER}2.cred && -e $store/gestures/nod-other-1.txt ]] || fail "removal leaves other users' templates and recordings alone"
grep -q 'Face authentication has been removed' "$out" || fail "the success line is printed when the templates went" "$(cat "$out")"
pass "with the daemon stopped, removal deletes this user's template files itself"

# The daemon is running but its delete does not happen (busy, or a caller
# it refused as remote): the CLI exits non-zero, so removal falls through
# to the direct deletion instead of reporting a deletion that did not run.
seed_store
TEST_DELETE=busy run_script "$remove" present ok match || fail "removal succeeds when the daemon's delete fails and the fallback runs" "$(cat "$out")"
grep -q $'faceauth\ttemplates\tdelete' "$calls" || fail "a running daemon is asked to delete first" "$(cat "$calls")"
grep -q $'sudo\tfind' "$calls" || fail "a failed daemon delete falls through to the direct deletion" "$(cat "$calls")"
[[ ! -e $store/$USER.cred && ! -e $store/$USER.json ]] || fail "the fallback deletes the templates the daemon did not"
grep -q 'Face authentication has been removed' "$out" || fail "the success line is printed once the fallback deleted them" "$(cat "$out")"
pass "a daemon that answers busy is not taken at its word: the direct deletion runs"

# The daemon's delete succeeding is taken at its word: no direct deletion.
seed_store
run_script "$remove" present ok match || fail "removal succeeds through the daemon" "$(cat "$out")"
! grep -q $'sudo\tfind' "$calls" || fail "a daemon delete that succeeded needs no fallback" "$(cat "$calls")"
pass "a daemon delete that succeeded is not repeated by hand"

# A deletion that fails is said out loud and the success line is withheld.
seed_store
TEST_ACTIVE=no TEST_FIND_FAIL=1 run_script "$remove" present ok match && fail "removal fails when the templates could not be deleted"
grep -q 'templates remain' "$out" || fail "removal warns that the templates remain" "$(cat "$out")"
! grep -q 'Face authentication has been removed\.' "$out" || fail "the success line is withheld when the templates remain" "$(cat "$out")"
[[ -e $store/$USER.cred ]] || fail "the failed deletion left the template (the stub deleted nothing)"
pass "removal withholds the success line when the templates could not be deleted"

# The daemon's delete failing falls back to the direct deletion too.
seed_store
: >"$calls"
TEST_ACTIVE=no run_script "$remove" present ok match --keep-templates || fail "removal with --keep-templates succeeds with the daemon stopped"
[[ -e $store/$USER.cred ]] || fail "--keep-templates keeps the template with the daemon stopped"
pass "--keep-templates keeps the template files with the daemon stopped"

# After enrollment and verification setup asks for both obscured face lock
# times, the shipped ones selected, and saves them with `presence
# obscured-lock`, which never switches the walk-away lock. Without a
# terminal, or with a question canceled, it saves nothing and says the
# times stay as they are.
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok match || fail "setup without a terminal succeeds" "$(cat "$out")"
! grep -q $'^gum\|obscured-lock' "$calls" || fail "setup without a terminal asks nothing and saves nothing" "$(cat "$calls")"
grep -q 'Obscured face lock time left as it was (as shipped: never in default mode, 2 minutes in secure mode)' "$out" || fail "setup without a terminal says the times stay as shipped" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_setup_tty '10 minutes|5 minutes' || fail "setup with a terminal succeeds" "$(cat "$out")"
grep -qF $'gum\tchoose\t--header\tObscured face lock time, default mode\t--selected\tNever (locks only when the chair empties)\t' "$calls" || fail "the default-mode question preselects the shipped Never" "$(cat "$calls")"
grep -qF $'gum\tchoose\t--header\tObscured face lock time, secure mode\t--selected\t2 minutes\t' "$calls" || fail "the secure-mode question preselects the shipped 2 minutes" "$(cat "$calls")"
grep -q $'^sudo\tfaceauth\tpresence\tobscured-lock\t--default\t10\t--secure\t5$' "$calls" || fail "the answers are saved with presence obscured-lock" "$(cat "$calls")"
! grep -q $'presence\ton\|presence\toff' "$calls" || fail "saving the times never switches the walk-away lock" "$(cat "$calls")"
auth_line=$(grep -n $'^faceauth\tauth' "$calls" | head -1 | cut -d: -f1)
save_line=$(grep -n $'^sudo\tfaceauth\tpresence\tobscured-lock' "$calls" | head -1 | cut -d: -f1)
(( auth_line < save_line )) || fail "the times are asked for only after a verified enrollment" "$(cat "$calls")"
grep -q 'Obscured face lock time saved: 10 minutes in default mode, 5 minutes in secure mode' "$out" || fail "setup says what it saved" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_setup_tty cancel || fail "setup succeeds when the question is canceled" "$(cat "$out")"
grep -q $'^gum\tchoose' "$calls" || fail "the canceled run was asked" "$(cat "$calls")"
! grep -q 'obscured-lock' "$calls" || fail "a canceled question saves nothing" "$(cat "$calls")"
grep -q 'Obscured face lock time left as it was' "$out" || fail "a canceled question says the times stay" "$(cat "$out")"
pass "setup asks for the obscured face lock times with a terminal, saves them without switching the lock, and keeps them otherwise"

# Setup closes with where the walk-away controls live: the bar icon, the
# chord and the menu rows for the times. It promises nothing unbuilt, even
# on a machine with a fingerprint reader and a FIDO2 key.
hw_bin="$test_tmp/hw-bin"
mkdir -p "$hw_bin"
printf '#!/bin/bash\nexit 0\n' >"$hw_bin/omarchy-hw-fingerprint"
printf '#!/bin/bash\necho "/dev/hidraw3: vendor=0x1050, product=0x0407 (Yubico YubiKey OTP+FIDO+CCID)"\n' >"$hw_bin/fido2-token"
chmod +x "$hw_bin"/*
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
PATH="$hw_bin:$PATH" run_script "$setup" present ok match || fail "setup succeeds for the closing note" "$(cat "$out")"
grep -q 'Walk-away lock: enable it, and change its away times and obscured face lock times, under Setup > Security > Face > Walk-Away Lock (Enable, Away Time, Obscured Face)' "$out" || fail "the note says where the walk-away lock is enabled and its times change" "$(cat "$out")"
! grep -q $'presence\ton\|presence\taway-time' "$calls" || fail "setup never enables the walk-away lock or sets an away time by itself" "$(cat "$calls")"
grep -q 'its icon sits in the top bar: a left click switches between default and secure mode, a right click lists the modes, and Super + Ctrl + Shift + L switches them from the keyboard' "$out" || fail "the note explains the bar icon and the chord" "$(cat "$out")"
! sed -n '/^Walk-away lock:/,$p' "$out" | grep -qi 'two-factor\|mfa\|fingerprint\|security key\|fido' || fail "the note never mentions two-factor mode or second-factor hardware, whatever is present" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
run_script "$setup" present ok nomatch && fail "a failed verification still fails"
! grep -q 'Walk-away lock:' "$out" || fail "a failed setup prints no closing note" "$(cat "$out")"
pass "setup closes with the walk-away controls, and only after a verified enrollment"

# Tune Gestures and the Walk-Away Lock rows in the menu run the setup
# command with a flag, so the menu file names no sudo: the command's own root
# guard and requires-sudo header cover them, as omarchy-sudo-passwordless
# does. Each flag runs its one faceauth call and nothing else of setup.
# Enable and Disable are `--walk-away on|off`, which switch the watch and
# keep the saved away times.
run_script "$setup" present ok match --gestures || fail "setup --gestures succeeds" "$(cat "$out")"
[[ $(cat "$calls") == $'sudo\tfaceauth\tcalibrate\t--user\t'"$USER"$'\t--guided\nfaceauth\tcalibrate\t--user\t'"$USER"$'\t--guided' ]] || fail "--gestures runs the guided calibration for the user and nothing else" "$(cat "$calls")"
# Then the walk-away widget is refreshed (round 8, K-4): the daemon's read
# first, as the widget will make it, then the shell's best-effort refresh.
refresh_calls=$'\nfaceauth\tpresence\tmode\nomarchy-shell\t-q\tomarchy.faceauth.presence\trefresh'
for v in on off; do
  rm -f "$calls.modes"
  run_script "$setup" present ok match --walk-away "$v" || fail "setup --walk-away $v succeeds" "$(cat "$out")"
  [[ $(cat "$calls") == $'sudo\tfaceauth\tpresence\t'"$v"$'\t--user\t'"$USER"$'\nfaceauth\tpresence\t'"$v"$'\t--user\t'"$USER""$refresh_calls" ]] || fail "--walk-away $v switches the watch $v for the user, then refreshes the widget, and nothing else" "$(cat "$calls")"
done
# The restart returns before the new daemon listens, and a read nobody
# answers hides the widget, so the refresh waits for the daemon to answer
# one, up to twenty reads half a second apart, and goes anyway after that.
# A switch that fails refreshes nothing and fails the command.
rm -f "$calls.modes"
TEST_MODE_FAILS=2 run_script "$setup" present ok match --walk-away on || fail "setup --walk-away on succeeds while the daemon restarts" "$(cat "$out")"
reads=$(grep -cx $'faceauth\tpresence\tmode' "$calls") || reads=0
[[ $reads == 3 && $(tail -1 "$calls") == $'omarchy-shell\t-q\tomarchy.faceauth.presence\trefresh' ]] || fail "the widget is refreshed only once the restarted daemon answers a read" "$(cat "$calls")"
sleep_bin="$test_tmp/sleep-bin"
mkdir -p "$sleep_bin"
printf '#!/bin/bash\nprintf "sleep\\t%%s\\n" "$*" >>"$TEST_LOG"\n' >"$sleep_bin/sleep"
chmod +x "$sleep_bin/sleep"
rm -f "$calls.modes"
PATH="$sleep_bin:$PATH" TEST_MODE_FAILS=99 run_script "$setup" present ok match --walk-away off || fail "setup --walk-away off succeeds with a daemon that never answers" "$(cat "$out")"
reads=$(grep -cx $'faceauth\tpresence\tmode' "$calls") || reads=0
sleeps=$(grep -cx $'sleep\t0.5' "$calls") || sleeps=0
[[ $reads == 20 && $sleeps == 19 && $(tail -1 "$calls") == $'omarchy-shell\t-q\tomarchy.faceauth.presence\trefresh' ]] || fail "the wait for the daemon is bounded at twenty reads, and the refresh goes after it" "reads=$reads sleeps=$sleeps $(tail -3 "$calls")"
rm -f "$calls.modes"
TEST_PRESENCE=fail run_script "$setup" present ok match --walk-away on && fail "a walk-away switch the daemon refuses fails the command"
! grep -q $'presence\tmode\|^omarchy-shell' "$calls" || fail "a failed switch refreshes nothing" "$(cat "$calls")"
TEST_PRESENCE=fail run_script "$setup" present ok match --away-time 30 && fail "an away time the daemon refuses fails the command"
! grep -q '^omarchy-shell' "$calls" || fail "a failed away time save refreshes nothing" "$(cat "$calls")"
pass "the walk-away and time flags refresh the walk-away widget once the daemon answers, and only after a change it took"
run_script "$setup" present ok match --bogus && fail "an unknown flag is refused"
[[ ! -s $calls ]] || fail "an unknown flag runs nothing" "$(cat "$calls")"
pass "the menu's gesture, Enable and Disable rows run through the setup command"

# Add Look is `--add [label]`: one enrollment under a label cut to letters,
# digits, - and _, with no leading dash so faceauth cannot read it as an
# option, opened at the distance step, and nothing else of setup.
# It never writes a PAM file. Without the package face authentication is not
# set up; a stopped service is said as such.
add_expect() { printf 'systemctl\tis-active\t--quiet\tfaceauth.service\nsudo\tfaceauth\tenroll\t--user\t%s\t--label\t%s\t--guided\t--start\tdistance\nfaceauth\tenroll\t--user\t%s\t--label\t%s\t--guided\t--start\tdistance' "$USER" "$1" "$USER" "$1"; }
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face"
TEST_PKG=present run_script "$setup" present ok match --add 'my glasses!; rm -rf ~' || fail "setup --add succeeds" "$(cat "$out")"
[[ $(cat "$calls") == "$(add_expect myglassesrm-rf)" ]] || fail "--add enrolls under the sanitized label from the distance step and runs nothing else" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "auth include system-auth" && ! -e $pamd/polkit-1 && ! -e $pamd/omarchy-lock-face ]] || fail "--add writes no PAM file" "$(ls -A "$pamd")"
[[ -z $(ls -A "$backups") ]] || fail "--add keeps no marker" "$(ls -A "$backups")"
TEST_PKG=present run_script "$setup" present ok match --add '!!!' || fail "setup --add with a label of symbols succeeds" "$(cat "$out")"
[[ $(cat "$calls") == "$(add_expect extra)" ]] || fail "a label with nothing left after sanitizing becomes extra" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present ok match --add -h || fail "setup --add -h succeeds" "$(cat "$out")"
[[ $(cat "$calls") == "$(add_expect h)" ]] || fail "a label of -h loses its dash and never reaches faceauth as an option" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present ok match --add --x || fail "setup --add --x succeeds" "$(cat "$out")"
[[ $(cat "$calls") == "$(add_expect x)" ]] || fail "a label of --x loses both dashes" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present ok match --add --- || fail "setup --add --- succeeds" "$(cat "$out")"
[[ $(cat "$calls") == "$(add_expect extra)" ]] || fail "a label of dashes only becomes extra" "$(cat "$calls")"
rm -f "$calls.gum"
TEST_PKG=present TEST_GUM='lamp light' run_script "$setup" present ok match --add || fail "setup --add without a label asks for one" "$(cat "$out")"
grep -q $'^gum\tinput' "$calls" && grep -q $'\t--label\tlamplight\t' "$calls" || fail "a label asked for is sanitized too" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present ok match --add && fail "a canceled label question fails"
! grep -q $'faceauth\tenroll' "$calls" || fail "a canceled label question enrolls nothing" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present fail match --add glasses && fail "a failed --add enrollment fails"
grep -q 'Enrollment failed' "$out" || fail "a failed --add enrollment says so" "$(cat "$out")"
run_script "$setup" present ok match --add glasses && fail "--add without the package fails"
grep -q 'not set up yet' "$out" && [[ ! -s $calls ]] || fail "--add without the package says face authentication is not set up and runs nothing" "$(cat "$out")"
TEST_PKG=present TEST_ACTIVE=no run_script "$setup" present ok match --add glasses && fail "--add with the service stopped fails"
grep -q 'service is not running' "$out" && ! grep -q 'not set up' "$out" || fail "a stopped service is said as stopped, not as not set up" "$(cat "$out")"
! grep -q $'faceauth\tenroll' "$calls" || fail "--add with the service stopped enrolls nothing" "$(cat "$calls")"
TEST_PKG=present run_script "$setup" present ok match --add glasses beard && fail "--add with two labels is refused"
[[ ! -s $calls ]] || fail "--add with two labels runs nothing" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "auth include system-auth" && ! -e $pamd/polkit-1 && ! -e $pamd/omarchy-lock-face ]] || fail "no --add case writes a PAM file" "$(ls -A "$pamd")"
pass "setup --add enrolls another look under a sanitized label and writes no PAM file"

# The away time flags save one mode's away time each through `presence
# away-time` and take only the menu's values: never, 20, 30 or 60 seconds in
# default mode, and 20, 30 or 60 in secure mode, where an empty chair always
# locks. They never run `presence on` or `off`, so the walk-away lock stays
# as it was. The old `--walk-away 20|30|60`, which also turned the watch on,
# is refused.
for v in never 20 30 60; do
  run_script "$setup" present ok match --away-time "$v" || fail "setup --away-time $v succeeds" "$(cat "$out")"
  [[ $(cat "$calls") == $'sudo\tfaceauth\tpresence\taway-time\t--default\t'"$v"$'\nfaceauth\tpresence\taway-time\t--default\t'"$v""$refresh_calls" ]] || fail "--away-time $v saves the default-mode away time, refreshes the widget, and nothing else" "$(cat "$calls")"
done
for v in 20 30 60; do
  run_script "$setup" present ok match --secure-away-time "$v" || fail "setup --secure-away-time $v succeeds" "$(cat "$out")"
  [[ $(cat "$calls") == $'sudo\tfaceauth\tpresence\taway-time\t--secure\t'"$v"$'\nfaceauth\tpresence\taway-time\t--secure\t'"$v""$refresh_calls" ]] || fail "--secure-away-time $v saves the secure-mode away time, refreshes the widget, and nothing else" "$(cat "$calls")"
done
for bad in "--walk-away 20" "--walk-away 30" "--walk-away 60" "--walk-away 45" "--walk-away never" "--walk-away enable" "--walk-away" "--walk-away on off" "--away-time 45" "--away-time 200" "--away-time 0" "--away-time none" "--away-time" "--away-time 20 30" "--secure-away-time never" "--secure-away-time 45" "--secure-away-time 0" "--secure-away-time" "--secure-away-time 20 30"; do
  read -ra bad_args <<<"$bad"
  run_script "$setup" present ok match "${bad_args[@]}" && fail "setup $bad is refused"
  [[ ! -s $calls ]] || fail "setup $bad runs nothing" "$(cat "$calls")"
done
pass "the away time flags take exactly the menu's choices and save one time each"

# The obscured face lock flags save one mode's time each through `presence
# obscured-lock` and take only the menu's values. They never run `presence
# on` or `off`, so the walk-away lock stays as it was.
for v in never 240 120 60 30 10 5 2 1; do
  run_script "$setup" present ok match --obscured-face-lock "$v" || fail "setup --obscured-face-lock $v succeeds" "$(cat "$out")"
  [[ $(cat "$calls") == $'sudo\tfaceauth\tpresence\tobscured-lock\t--default\t'"$v"$'\nfaceauth\tpresence\tobscured-lock\t--default\t'"$v""$refresh_calls" ]] || fail "--obscured-face-lock $v saves the default-mode time, refreshes the widget, and nothing else" "$(cat "$calls")"
done
for v in 10 5 2 1; do
  run_script "$setup" present ok match --secure-obscured-face-lock "$v" || fail "setup --secure-obscured-face-lock $v succeeds" "$(cat "$out")"
  [[ $(cat "$calls") == $'sudo\tfaceauth\tpresence\tobscured-lock\t--secure\t'"$v"$'\nfaceauth\tpresence\tobscured-lock\t--secure\t'"$v""$refresh_calls" ]] || fail "--secure-obscured-face-lock $v saves the secure-mode time, refreshes the widget, and nothing else" "$(cat "$calls")"
done
for bad in "--obscured-face-lock 45" "--obscured-face-lock 0" "--obscured-face-lock none" "--obscured-face-lock" "--obscured-face-lock never 5" "--secure-obscured-face-lock 20" "--secure-obscured-face-lock never" "--secure-obscured-face-lock 0" "--secure-obscured-face-lock" "--hidden-hold none"; do
  read -ra bad_args <<<"$bad"
  run_script "$setup" present ok match "${bad_args[@]}" && fail "setup $bad is refused"
  [[ ! -s $calls ]] || fail "setup $bad runs nothing" "$(cat "$calls")"
done
pass "the obscured face lock flags take exactly the menu's choices and save one time each"

menu="$ROOT/default/omarchy/omarchy-menu.jsonc"
face_rows=$(grep -E '^\s*"(setup|remove)\.security\.face' "$menu")
[[ -n $face_rows ]] || fail "the menu carries the face rows"
! grep -q 'sudo' <<<"$face_rows" || fail "no face menu row runs sudo itself" "$face_rows"
while read -r row; do
  [[ $row =~ \"icon\":\"[^\"]+\" ]] || fail "every face menu row has an icon" "$row"
done <<<"$face_rows"
while read -r label; do
  (( ${#label} <= 16 )) || fail "face menu labels fit the menu with a check mark: $label"
done < <(grep -o '"label":"[^"]*"' <<<"$face_rows" | sed 's/"label":"//; s/"$//')
grep -q '"setup.security.face.add".*omarchy-setup-security-face --add' <<<"$face_rows" || fail "Add Look runs setup --add" "$face_rows"
grep -q '"setup.security.face.gestures".*omarchy-setup-security-face --gestures' <<<"$face_rows" || fail "Tune Gestures runs setup --gestures" "$face_rows"
# Walk-Away Lock is a switch and two panels: Enable while the watch is off,
# and Disable, Away Time and Obscured Face while it is on. The rows hide with
# `when` on the daemon's config; none of them is a choice already made, so
# none is dimmed or checked. The old Off and time rows are gone.
! grep -qE '"setup\.security\.face\.lock\.(off|20|30|60)":' "$menu" || fail "the old Off and time rows are gone" "$(grep 'face.lock' "$menu")"
[[ $(grep -oE '"setup\.security\.face\.lock\.[a-z0-9]+":' "$menu" | tr -d '":' | sed 's/.*\.//' | tr '\n' ' ') == "enable disable away obscured " ]] || fail "Walk-Away Lock holds Enable, Disable, Away Time and Obscured Face, in that order" "$(grep 'face.lock' "$menu")"
[[ $(grep '"setup.security.face.lock.enable":' "$menu") == *'"label":"Enable",'*"omarchy-setup-security-face --walk-away on'"* ]] || fail "Enable runs setup --walk-away on"
[[ $(grep '"setup.security.face.lock.disable":' "$menu") == *'"label":"Disable",'*"omarchy-setup-security-face --walk-away off'"* ]] || fail "Disable runs setup --walk-away off"
for id in enable disable away obscured; do
  row=$(grep "\"setup.security.face.lock.$id\":" "$menu")
  [[ $row == *'"when":"'* ]] || fail "the $id row hides by the watch's state" "$row"
  [[ $row != *'"checked"'* && $row != *'"disabled"'* ]] || fail "the $id row is shown or hidden, never checked or dimmed" "$row"
done
# The guards read the daemon's config, which presence on|off rewrites with
# enabled; each runs as a bash condition against a scratch copy.
conf="$test_tmp/config.toml"
when_of() { grep "\"setup.security.face.lock.$1\":" "$menu" | sed 's/.*"when":"\([^"]*\)".*/\1/' | sed "s|/etc/faceauth/config.toml|$conf|g"; }
shown_rows() {
  local id rows=()
  for id in enable disable away obscured; do
    bash -c "$(when_of "$id")" && rows+=("$id")
  done
  echo "${rows[*]}"
}
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 30.0\n' "$USER" >"$conf"
[[ $(shown_rows) == "disable away obscured" ]] || fail "with the watch on, Disable, Away Time and Obscured Face show" "$(shown_rows)"
printf '[presence]\nenabled = false\nuser = "%s"\naway_seconds = 30.0\n' "$USER" >"$conf"
[[ $(shown_rows) == "enable" ]] || fail "with the watch off, only Enable shows" "$(shown_rows)"
printf '[presence]\n# enabled = true\nuser = "%s"\n' "$USER" >"$conf"
[[ $(shown_rows) == "enable" ]] || fail "a commented-out enabled line reads as off" "$(shown_rows)"
rm -f "$conf"
[[ $(shown_rows) == "enable" ]] || fail "with no config at all, only Enable shows" "$(shown_rows)"
pass "Walk-Away Lock shows Enable while the watch is off, and Disable, Away Time and Obscured Face while it is on"

# Away Time opens one panel per mode, each titled with its mode, with one
# sentence of help as its search description. Default mode offers Never and
# 20, 30 and 60 seconds; secure mode offers 20, 30 and 60 seconds and no
# Never, since an empty chair always locks there. Every time row runs setup
# with its value and marks itself from the daemon's config, with the shipped
# 20 seconds checked while the key is unset.
guard_of() { grep "\"setup.security.face.lock.$1\"" "$menu" | sed 's/.*"checked":"\(.*\)","action".*/\1/' | sed 's/\\"/"/g; s/\\\\/\\/g' | sed "s|/etc/faceauth/config.toml|$conf|g"; }
away=$(grep '"setup.security.face.lock.away":' "$menu")
[[ $away == *'"label":"Away Time","title":"Away time","description":"How long the chair stays empty before the session locks, in default mode and in secure mode."'* ]] || fail "Away Time opens a panel titled Away time that says what the time is for" "$away"
[[ $(grep '"setup.security.face.lock.away.default":' "$menu") == *'"label":"Default mode","title":"Away, default mode","description":"How long the chair stays empty before the session locks in default mode."'* ]] || fail "the default-mode away panel is named for its mode"
[[ $(grep '"setup.security.face.lock.away.secure":' "$menu") == *'"label":"Secure mode","title":"Away, secure mode","description":"How long the chair stays empty before the session locks in secure mode, where an empty chair always locks."'* ]] || fail "the secure-mode away panel is named for its mode and says an empty chair always locks there"
(( $(grep -cE '"setup\.security\.face\.lock\.away\.[a-z]+":' "$menu") == 2 )) || fail "Away Time holds exactly the two mode panels" "$(grep 'lock.away' "$menu")"
[[ $(grep '"setup.security.face.lock.away.default.never":' "$menu") == *'"label":"Never","description":"Default mode never locks the session, even with the chair empty; only secure mode does."'* ]] || fail "the Never row says what never means"
for v in never 20 30 60; do
  grep -q "\"setup.security.face.lock.away.default.$v\".*\"checked\".*omarchy-setup-security-face --away-time $v'" <<<"$face_rows" || fail "the default-mode $v row runs setup --away-time $v and marks itself" "$face_rows"
done
for v in 20 30 60; do
  grep -q "\"setup.security.face.lock.away.secure.$v\".*\"checked\".*omarchy-setup-security-face --secure-away-time $v'" <<<"$face_rows" || fail "the secure-mode $v row runs setup --secure-away-time $v and marks itself" "$face_rows"
done
(( $(grep -c '"setup.security.face.lock.away.default\.' <<<"$face_rows") == 4 && $(grep -c '"setup.security.face.lock.away.secure\.' <<<"$face_rows") == 3 )) || fail "the away panels offer exactly the menu's choices" "$face_rows"
away_rows() {
  local id rows=()
  for id in default.never default.20 default.30 default.60 secure.20 secure.30 secure.60; do
    bash -c "$(guard_of "away.$id")" && rows+=("$id")
  done
  echo "${rows[*]}"
}
printf '[presence]\nenabled = true\nuser = "%s"\n' "$USER" >"$conf"
[[ $(away_rows) == "default.20 secure.20" ]] || fail "with no away time set the shipped 20 seconds are checked in each mode" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 20.0\nsecure_away_seconds = 20.0\n' "$USER" >"$conf"
[[ $(away_rows) == "default.20 secure.20" ]] || fail "the written shipped values read the same" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 30.0\nsecure_away_seconds = 60.0\n' "$USER" >"$conf"
[[ $(away_rows) == "default.30 secure.60" ]] || fail "30 and 60 seconds are checked in their modes and nothing else" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = "never"\nsecure_away_seconds = 30.0\n' "$USER" >"$conf"
[[ $(away_rows) == "default.never secure.30" ]] || fail "never is checked instead of the shipped 20 seconds" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 200.0\nsecure_away_seconds = 200\n' "$USER" >"$conf"
[[ -z $(away_rows) ]] || fail "200 seconds checks no row, not the 20 row it starts with" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 20.5\nsecure_away_seconds = 60\n' "$USER" >"$conf"
[[ $(away_rows) == "secure.60" ]] || fail "20.5 seconds checks no default row, and a whole 60 checks the secure one" "$(away_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\nsecure_away_seconds = 30.0\n' "$USER" >"$conf"
[[ $(away_rows) == "default.20 secure.30" ]] || fail "the secure away time is not read as the default one" "$(away_rows)"
rm -f "$conf"
[[ $(away_rows) == "default.20 secure.20" ]] || fail "with no config at all the shipped 20 seconds are checked" "$(away_rows)"
pass "Away Time opens a panel per mode, runs through setup and shows the current time from the daemon's config"

# The obscured face lock time is one Obscured Face row under Walk-Away Lock,
# titled with the full name, opening one panel per mode. It shows while the
# walk-away lock is on, as Away Time does. Each panel keeps one sentence of
# help as its search description. Every time row runs setup with its value
# and marks itself from the daemon's config.
obscured=$(grep '"setup.security.face.lock.obscured":' "$menu")
[[ $obscured == *'"label":"Obscured Face","title":"Obscured face lock time"'* ]] || fail "one Obscured Face row opens a panel titled with the full name" "$obscured"
(( $(grep -c '"setup.security.face.lock.[a-z-]*obscured[a-z-]*":' "$menu") == 1 )) || fail "Walk-Away Lock holds one obscured face row" "$(grep 'obscured' "$menu")"
[[ $(grep '"setup.security.face.lock.obscured.default":' "$menu") == *'"label":"Default mode","title":"Obscured, default mode"'* ]] || fail "the default-mode panel is named for its mode"
[[ $(grep '"setup.security.face.lock.obscured.secure":' "$menu") == *'"label":"Secure mode","title":"Obscured, secure mode"'* ]] || fail "the secure-mode panel is named for its mode"
(( $(grep -cE '"setup\.security\.face\.lock\.obscured\.[a-z]+":' "$menu") == 2 )) || fail "Obscured Face holds exactly the two mode panels" "$(grep 'obscured' "$menu")"
for g in obscured obscured.default obscured.secure; do
  group=$(grep "\"setup.security.face.lock.$g\":" "$menu")
  [[ -n $group ]] || fail "the $g panel is in the menu"
  [[ $group == *'"description":"How long a partly covered or turned-away face keeps the session open '* ]] || fail "the $g panel says what the time is for" "$group"
done
[[ $obscured == *'in default mode and in secure mode.'* ]] || fail "the Obscured Face description names both modes" "$obscured"
[[ $(grep '"setup.security.face.lock.obscured.default.never":' "$menu") == *'"label":"Never","description":"Locks only when the chair empties."'* ]] || fail "the shipped default-mode row says what never means"
for v in never 240 120 60 30 10 5 2 1; do
  grep -q "\"setup.security.face.lock.obscured.default.$v\".*\"checked\".*omarchy-setup-security-face --obscured-face-lock $v'" <<<"$face_rows" || fail "the default-mode $v row runs setup --obscured-face-lock $v and marks itself" "$face_rows"
done
for v in 10 5 2 1; do
  grep -q "\"setup.security.face.lock.obscured.secure.$v\".*\"checked\".*omarchy-setup-security-face --secure-obscured-face-lock $v'" <<<"$face_rows" || fail "the secure-mode $v row runs setup --secure-obscured-face-lock $v and marks itself" "$face_rows"
done
(( $(grep -c '"setup.security.face.lock.obscured.default\.' <<<"$face_rows") == 9 && $(grep -c '"setup.security.face.lock.obscured.secure\.' <<<"$face_rows") == 4 )) || fail "the mode panels offer exactly the menu's choices" "$face_rows"
checked_rows() {
  local id rows=()
  for id in default.never default.240 default.120 default.60 default.30 default.10 default.5 default.2 default.1 secure.10 secure.5 secure.2 secure.1; do
    bash -c "$(guard_of "obscured.$id")" && rows+=("$id")
  done
  echo "${rows[*]}"
}
printf '[presence]\nenabled = false\nuser = "%s"\naway_seconds = 30.0\n' "$USER" >"$conf"
[[ $(checked_rows) == "default.never secure.2" ]] || fail "with no time set the shipped choices are checked" "$(checked_rows)"
printf '[presence]\nenabled = false\nuser = "%s"\naway_seconds = 30.0\nobscured_face_lock = "never"\nsecure_obscured_face_lock = 2\n' "$USER" >"$conf"
[[ $(checked_rows) == "default.never secure.2" ]] || fail "the written shipped values read the same" "$(checked_rows)"
printf '[presence]\nenabled = false\nuser = "%s"\naway_seconds = 30.0\nobscured_face_lock = 240\nsecure_obscured_face_lock = 10\n' "$USER" >"$conf"
[[ $(checked_rows) == "default.240 secure.10" ]] || fail "4 hours and 10 minutes are checked with the lock off, and no row whose number they start with" "$(checked_rows)"
printf '[presence]\nenabled = true\nuser = "%s"\naway_seconds = 30.0\nobscured_face_lock = 1\nsecure_obscured_face_lock = 1\n' "$USER" >"$conf"
[[ $(checked_rows) == "default.1 secure.1" ]] || fail "1 minute is checked in each mode and nothing longer" "$(checked_rows)"
rm -f "$conf"
[[ $(checked_rows) == "default.never secure.2" ]] || fail "with no config at all the shipped choices are checked" "$(checked_rows)"
pass "Obscured Face opens a panel per mode, runs through setup and shows the current time from the daemon's config"

# The IR camera lister reads sysfs, never a device node: it lists an ov7251
# sensor only beside an ipu3-cio2 capture node, because that graph is the
# one the daemon drives. A UVC module or an IPU6 sensor never appears, so the
# menu entry and setup never admit a camera that would fail after the
# download. The guard is the lister's exit status.
lister="$ROOT/bin/omarchy-hw-ir-camera"
lister_list="$ROOT/bin/omarchy-hw-ir-camera-list"
fake_sysfs="$test_tmp/v4l"
seed_sysfs() {
  rm -rf "$fake_sysfs"
  local entry
  for entry in "$@"; do
    mkdir -p "$fake_sysfs/${entry%%=*}"
    printf '%s\n' "${entry#*=}" >"$fake_sysfs/${entry%%=*}/name"
  done
}
seed_sysfs video0="ipu3-cio2 0" video1="ipu3-cio2 1" v4l-subdev2="ipu3-csi2 0" v4l-subdev6="ov7251 3-0060" v4l-subdev8="ov8865 3-0010"
listed=$(OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" bash "$lister_list") || fail "the lister exits 0 with an ov7251 on an ipu3-cio2 graph"
[[ $listed == "/dev/v4l-subdev6  ov7251 3-0060 (Intel IPU3)" ]] || fail "the lister names the ov7251 sensor" "$listed"
OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" PATH="$ROOT/bin:$PATH" bash "$lister" || fail "the guard is true with an ov7251 on an ipu3-cio2 graph"
pass "the lister finds an ov7251 sensor on an ipu3-cio2 graph from sysfs"

# Same graph, RGB sensor only: nothing.
seed_sysfs video0="ipu3-cio2 0" v4l-subdev2="ipu3-csi2 0" v4l-subdev8="ov8865 3-0010"
listed=$(OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" bash "$lister_list") && fail "the lister exits 1 without an ov7251"
[[ -z $listed ]] || fail "the lister prints nothing without an ov7251" "$listed"
OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" PATH="$ROOT/bin:$PATH" bash "$lister" && fail "the guard is false without an ov7251"
pass "the lister lists nothing on an IPU3 graph without an ov7251"

# An IR sensor on another graph (IPU6, or a UVC module with a grayscale
# node): the daemon cannot drive it, so it is not listed.
seed_sysfs video0="Intel IPU6 ISYS Capture 0" v4l-subdev0="Intel IPU6 CSI2 0" v4l-subdev1="ov7251 1-0060" video2="Integrated IR Camera: Integrated I"
listed=$(OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" bash "$lister_list") && fail "the lister exits 1 without an ipu3-cio2 graph"
[[ -z $listed ]] || fail "the lister prints nothing without an ipu3-cio2 graph" "$listed"
pass "the lister lists nothing for an IR sensor the daemon cannot drive"

seed_sysfs
OMARCHY_V4L_SYSFS_PATH="$fake_sysfs/missing" bash "$lister_list" && fail "the lister exits 1 with no sysfs tree"
pass "the lister exits 1 with no sysfs tree at all"

# Regression (SX-2): non-regular files (FIFOs or symlinks to FIFOs) fail or
# skip promptly instead of hanging readers in camera listing and pam-stack.sh.
seed_sysfs video0="wrong" v4l-subdev0="ov7251 1-0060"
mkfifo "$fake_sysfs/name.fifo"
mkdir -p "$fake_sysfs/video1"
ln -s "$fake_sysfs/name.fifo" "$fake_sysfs/video1/name"
rc=0
timeout 2 env OMARCHY_V4L_SYSFS_PATH="$fake_sysfs" bash "$lister_list" >/dev/null 2>&1 || rc=$?
(( rc == 1 )) || fail "the lister skips a FIFO name node promptly without hanging (expected 1, got $rc)"
pass "the lister skips non-regular FIFO nodes promptly"

# Regression (SX-1 & SX-2): pam-stack.sh identifies the PAM module field only
# (preserving unrelated required lines whose arguments or custom module names
# contain pam_faceauth.so/pam_u2f.so) and refuses non-regular FIFO files promptly.
sx_tmp="$test_tmp/sx-pam"
mkdir -p "$sx_tmp"
cp "$test_tmp/system-auth" "$sx_tmp/system-auth"
(
  source "$ROOT/install/helpers/pam-stack.sh"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  for spec in \
    'unface|auth required pam_exec.so quiet /opt/checks/pam_faceauth.so' \
    'unface|auth required otherpam_faceauth.so' \
    'unfido2|auth required pam_exec.so quiet /opt/checks/pam_u2f.so' \
    'unfido2|auth required otherpam_u2f.so'; do
    mode=${spec%%|*}
    unrelated=${spec#*|}
    p="$sx_tmp/case.pam"
    printf '%s\nauth include system-auth\n' "$unrelated" >"$p"
    new=$(pam_stack_render "$p" "$mode" "$face") || fail "pam_stack_render failed on $mode ($unrelated)"
    grep -qxF "$unrelated" <<<"$new" || fail "pam_stack_render ($mode) stripped unrelated line: $unrelated" "$new"
    pam_stack_landed "$mode" "$face" "$(<"$p")" "$new" "$p" || fail "pam_stack_landed rejected preserved line ($mode)"
  done

  mkfifo "$sx_tmp/pipe.pam"
  rc=0
  timeout 2 bash -c 'source "$1"; pam_stack_render "$2" face "$3"' _ "$ROOT/install/helpers/pam-stack.sh" "$sx_tmp/pipe.pam" "$face" >/dev/null 2>&1 || rc=$?
  (( rc != 0 && rc != 124 )) || fail "pam_stack_render refuses FIFO promptly without hanging (got $rc)"

  rc=0
  timeout 2 bash -c 'source "$1"; pam_stack_u2f_extras "$2"' _ "$ROOT/install/helpers/pam-stack.sh" "$sx_tmp/pipe.pam" >/dev/null 2>&1 || rc=$?
  (( rc != 0 && rc != 124 )) || fail "pam_stack_u2f_extras refuses FIFO promptly without hanging (got $rc)"
)
pass "pam-stack matches only the PAM module field and refuses non-regular files promptly"

# Regression (round 7, SX-1): Linux-PAM joins a line that ends in a
# backslash with the next one, so a stack with such a line is one the
# scripts cannot read line by line. Every mode refuses it (status 3, the
# reason on stderr), pam_stack_landed refuses it, the key checks report it,
# and pam_stack_has_line cannot tell (2). The conservative rule also counts
# a backslash after a `#` and one followed by spaces or tabs.
cont_tmp="$test_tmp/sx-cont"
mkdir -p "$cont_tmp"
(
  source "$ROOT/install/helpers/pam-stack.sh"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  bad=""
  i=0
  for stack in \
    $'auth required pam_exec.so quiet \\\nauth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth' \
    $'auth required pam_exec.so quiet \\\n/usr/local/bin/x --module /usr/lib/security/pam_u2f.so\nauth include system-auth' \
    $'auth sufficient \\\npam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth' \
    $'auth required pam_exec.so quiet \\ \t\nauth sufficient pam_faceauth.so socket=/run/faceauth/sock consent\nauth include system-auth' \
    $'auth required pam_unix.so # note \\\nauth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth'; do
    i=$((i + 1))
    p="$cont_tmp/stack$i"
    printf '%s\n' "$stack" >"$p"
    for mode in unfido2 unface face fido2; do
      rc=0
      err=$(pam_stack_render "$p" "$mode" "$face" 2>&1 >/dev/null) || rc=$?
      (( rc == 3 )) && [[ -n $err ]] || bad+="render $mode stack$i rc=$rc; "
    done
    pam_stack_key_problem "$p" >/dev/null || bad+="key_problem stack$i reports nothing; "
    ! pam_stack_u2f_extras "$p" >/dev/null || bad+="u2f_extras stack$i reads a key line; "
    rc=0
    pam_stack_has_line "$p" pam_u2f || rc=$?
    (( rc == 2 )) || bad+="has_line stack$i rc=$rc; "
  done
  # What a line-by-line reading would have written, which pam_stack_landed
  # accepted: the continuation dropped (unfido2, unface), or the face line
  # put above a continued line (face).
  exec_line='auth required pam_exec.so quiet \'
  old=$(printf '%s\n%s\nauth include system-auth' "$exec_line" 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2')
  ! pam_stack_landed unfido2 "" "$old" "$(printf '%s\nauth include system-auth' "$exec_line")" "$cont_tmp/sudo" || bad+="landed unfido2; "
  old=$(printf '%s\n%s\nauth include system-auth' "$exec_line" "$face")
  ! pam_stack_landed unface "" "$old" "$(printf '%s\nauth include system-auth' "$exec_line")" "$cont_tmp/sudo" || bad+="landed unface; "
  old=$(printf '%s\nauth include system-auth' "$exec_line")
  ! pam_stack_landed face "$face" "$old" "$(printf '%s\n%s\nauth include system-auth' "$face" "$exec_line")" "$cont_tmp/sudo" || bad+="landed face; "
  [[ -z $bad ]] || fail "a stack with a line continued by a backslash is refused everywhere" "$bad"
)
pass "a stack with a line continued by a backslash is refused by every mode and check"

# Regression (round 7, SX-1): a module counts only on an auth line (the
# type compared without case, one leading `-` allowed). A session or
# account line that runs pam_u2f or pam_faceauth is someone else's: the
# removals keep it and pam_stack_has_line does not count it.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  bad=""
  p="$test_tmp/sx-type.pam"
  for spec in \
    'unfido2|pam_u2f|session sufficient pam_u2f.so' \
    'unfido2|pam_u2f|account required pam_u2f.so cue authfile=/etc/fido2/fido2' \
    'unface|pam_faceauth|session required pam_faceauth.so'; do
    mode=${spec%%|*}
    rest=${spec#*|}
    mod=${rest%%|*}
    other=${rest#*|}
    printf '%s\nauth include system-auth\n' "$other" >"$p"
    rc=0
    new=$(pam_stack_render "$p" "$mode" "$face") || rc=$?
    (( rc == 0 )) && grep -qxF "$other" <<<"$new" || bad+="render $mode drops '$other' (rc=$rc); "
    pam_stack_landed "$mode" "$face" "$(<"$p")" "$(<"$p")" "$p" || bad+="landed $mode refuses '$other' kept; "
    rc=0
    pam_stack_has_line "$p" "$mod" || rc=$?
    (( rc == 1 )) || bad+="has_line counts '$other' (rc=$rc); "
  done
  printf 'session sufficient pam_u2f.so\nauth include system-auth\n' >"$p"
  ! pam_stack_has_fido2 "$p" || bad+="has_fido2 counts a session line; "
  for line in '-AUTH sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' 'Auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'; do
    printf '%s\nauth include system-auth\n' "$line" >"$p"
    pam_stack_has_line "$p" pam_u2f || bad+="has_line misses '$line'; "
  done
  [[ -z $bad ]] || fail "only auth lines count for pam_u2f and pam_faceauth" "$bad"
)
pass "only auth lines count for pam_u2f and pam_faceauth, whatever the type's case"

# Regression (round 7, SX-7): the key lane is written only when the checks
# say for certain that no pam_u2f line reads the key outside the daemon. A
# polkit-1 or sudo stack it cannot read (unreadable, a FIFO, a continued
# line) writes nothing and fails with 2. pam_stack_has_line answers 0 for
# found, 1 for absent (a missing file included) and 2 for cannot tell.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  writes="$test_tmp/sx7-writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  pam_stack_remove_locked() { echo "remove $1" >>"$writes"; return 1; }
  d="$test_tmp/sx7"
  mkdir -p "$d"
  bad=""
  printf 'face\n' >"$d/lock-face"
  # The key lane includes system-local-login, which is checked right before
  # the lane is written (round 11): Arch's here, as on a machine, so each
  # case below is refused for its own stack.
  cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$d/"
  printf 'auth required pam_unix.so\naccount required pam_unix.so\n' >"$d/system-auth"
  printf '%s\nauth include system-auth\n' 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue' >"$d/sudo"
  u2f_stack=$'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth'
  lane() {
    : >"$writes"
    rc=0
    pam_stack_key_lane_locked "$d/lane" "$d/lock-face" "$d/sudo" "$d/polkit-1" 2>/dev/null || rc=$?
    (( rc == 2 )) && [[ ! -s $writes ]] || bad+="$1: rc=$rc $(tr '\n' ' ' <"$writes"); "
  }
  has() {
    rc=0
    pam_stack_has_line "$2" pam_u2f 2>/dev/null || rc=$?
    (( rc == $3 )) || bad+="has_line $1: rc=$rc, want $3; "
  }
  has missing "$d/none" 1
  printf '%s\n' "$u2f_stack" >"$d/polkit-1"
  chmod 000 "$d/polkit-1"
  if [[ -r $d/polkit-1 ]]; then
    echo "# an unreadable stack cannot be made while running as root; that case is skipped" >&2
  else
    lane "unreadable polkit-1"
    has unreadable "$d/polkit-1" 2
  fi
  rm -f "$d/polkit-1"
  mkfifo "$d/polkit-1"
  lane "FIFO polkit-1"
  has FIFO "$d/polkit-1" 2
  rm -f "$d/polkit-1"
  printf 'auth required pam_exec.so quiet \\\nauth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth\n' >"$d/polkit-1"
  lane "continued polkit-1"
  has continued "$d/polkit-1" 2
  rm -f "$d/polkit-1"
  printf 'auth include system-auth\n' >"$d/polkit-1"
  mv "$d/sudo" "$d/sudo.real"
  mkfifo "$d/sudo"
  lane "FIFO sudo"
  rm -f "$d/sudo"
  mv "$d/sudo.real" "$d/sudo"
  [[ -z $bad ]] || fail "the key lane is written only when every stack reads as safe" "$bad"
)
pass "the key lane is written only when every stack reads as safe, and fails with 2 otherwise"

# Regression (round 7, SX-2): a polkit-1 that exists but is not a regular
# file (a FIFO) is never taken for a missing one and written over: the
# shared create refuses it with 2, and face and FIDO2 setup fail on it with
# nothing written in its place.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  writes="$test_tmp/sx2-writes"
  : >"$writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  d="$test_tmp/sx2"
  mkdir -p "$d"
  mkfifo "$d/polkit-1"
  rc=0
  pam_stack_create_locked "$d/polkit-1" 'auth include system-auth' fido2 "" 2>/dev/null || rc=$?
  (( rc == 2 )) && [[ ! -s $writes && -p $d/polkit-1 ]] || fail "pam_stack_create refuses a FIFO polkit-1 with 2 and writes nothing" "rc=$rc $(cat "$writes")"
)
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
mkfifo "$pamd/polkit-1"
rc=0
run_script "$setup" present ok match || rc=$?
(( rc != 0 )) && [[ -p $pamd/polkit-1 ]] || fail "face setup fails on a FIFO polkit-1 and leaves it in place" "rc=$rc $(cat "$out")"
grep -q 'polkit-1 (not a regular file)' "$out" || fail "face setup says polkit-1 is not a regular file it can read (round 10: before anything is installed)" "$(cat "$out")"
! grep -q '\.polkit-1\.omarchy\.' "$calls" || fail "face setup stages nothing for a FIFO polkit-1" "$(cat "$calls")"
printf 'auth include system-auth\n' >"$pamd/sudo"
rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
rc=0
run_fido2 || rc=$?
(( rc != 0 )) && [[ -p $pamd/polkit-1 ]] || fail "FIDO2 setup fails on a FIFO polkit-1 and leaves it in place" "rc=$rc $(cat "$out")"
grep -q 'polkit' "$out" || fail "FIDO2 setup names polkit-1" "$(cat "$out")"
! grep -q '\.polkit-1\.omarchy\.' "$calls" || fail "FIDO2 setup stages nothing for a FIFO polkit-1" "$(cat "$calls")"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "a FIFO polkit-1 is refused, never written over, by the shared create and by face and FIDO2 setup"

# Regression (round 7, SX-3): face setup runs bare; an empty first argument
# followed by anything else is a usage error, refused before setup does
# anything.
rc=0
run_script "$setup" present ok match "" --bogus || rc=$?
(( rc != 0 )) || fail "face setup refuses an empty argument followed by --bogus" "$(cat "$out")"
grep -q '^Usage: omarchy setup security face' "$out" || fail "face setup prints its usage for an empty argument followed by --bogus" "$(cat "$out")"
[[ ! -s $calls ]] || fail "face setup does nothing for an empty argument followed by --bogus" "$(cat "$calls")"
pass "face setup refuses an empty argument followed by another before doing anything"

# Regression (round 7, SX-8): Linux-PAM runs the stack an auth line names
# with `include` or `substack`, so whether a stack has a line is answered
# for the stack as PAM runs it: included files are followed (a bare name
# beside the stack, an absolute path as given), to a depth cap and without
# loops, and anything on the way it cannot read makes it cannot tell (2).
# The key lane then stays off while an included file reads the key outside
# the daemon. An Arch-style chain (sudo and polkit-1 including
# system-auth) still answers for certain, so the lane is written there.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/sx8"
  mkdir -p "$d"
  bad=""
  has() {
    local rc=0
    pam_stack_has_line "$2" "$3" ${4:+"$4"} 2>/dev/null || rc=$?
    (( rc == $5 )) || bad+="$1: rc=$rc, want $5; "
  }
  fb='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue'
  u2f='auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2'
  # The Arch-style chain, synthetic: no pam_u2f anywhere.
  cat >"$d/system-auth" <<'PAM'
#%PAM-1.0

auth       required                    pam_faillock.so      preauth
-auth      [success=2 default=ignore]  pam_systemd_home.so
auth       [success=1 default=bad]     pam_unix.so          try_first_pass nullok
auth       [default=die]               pam_faillock.so      authfail
auth       optional                    pam_permit.so
auth       required                    pam_env.so
auth       required                    pam_faillock.so      authsucc

-account   [success=1 default=ignore]  pam_systemd_home.so
account    required                    pam_unix.so
account    optional                    pam_permit.so
account    required                    pam_time.so

-password  [success=1 default=ignore]  pam_systemd_home.so
password   required                    pam_unix.so          try_first_pass nullok shadow
password   optional                    pam_permit.so

-session   optional                    pam_systemd_home.so
session    required                    pam_limits.so
session    required                    pam_unix.so
session    optional                    pam_permit.so
PAM
  printf '#%%PAM-1.0\n%s\nauth\t\tinclude\t\tsystem-auth\naccount\t\tinclude\t\tsystem-auth\nsession\t\tinclude\t\tsystem-auth\n' "$fb" >"$d/sudo"
  printf '#%%PAM-1.0\nauth       include      system-auth\naccount    include      system-auth\npassword   include      system-auth\nsession    include      system-auth\n' >"$d/polkit-1"
  has "arch sudo pam_u2f" "$d/sudo" pam_u2f "" 1
  has "arch sudo key-fallback" "$d/sudo" pam_faceauth key-fallback 0
  has "arch polkit-1 pam_u2f" "$d/polkit-1" pam_u2f "" 1
  has "arch polkit-1 pam_unix, through the include" "$d/polkit-1" pam_unix "" 0

  # include and substack of a file with pam_u2f in it, by name and by path.
  printf '%s\n' "$u2f" >"$d/other"
  for line in 'auth include other' 'auth substack other' "auth include $d/other" '-auth [success=ok] pam_unix.so' 'AUTH Include other'; do
    printf '%s\nauth include system-auth\n' "$line" >"$d/case"
    want=0
    [[ $line == '-auth [success=ok] pam_unix.so' ]] && want=1
    has "'$line'" "$d/case" pam_u2f "" "$want"
  done
  # A non-auth include is not part of the auth stack.
  printf 'account include other\nauth include system-auth\n' >"$d/case"
  has "account include" "$d/case" pam_u2f "" 1

  # What it cannot follow is cannot tell.
  printf 'auth include absent\n' >"$d/case"; has "missing include" "$d/case" pam_u2f "" 2
  mkfifo "$d/fifo"; printf 'auth include fifo\n' >"$d/case"; has "FIFO include" "$d/case" pam_u2f "" 2
  printf 'auth required pam_exec.so quiet \\\nauth include system-auth\n' >"$d/cont"
  printf 'auth include cont\n' >"$d/case"; has "continued include" "$d/case" pam_u2f "" 2
  printf 'auth include loop-b\n' >"$d/loop-a"; printf 'auth include loop-a\n' >"$d/loop-b"
  has "include loop" "$d/loop-a" pam_u2f "" 2
  for i in $(seq 1 20); do printf 'auth include deep%d\n' $((i + 1)) >"$d/deep$i"; done
  printf 'auth required pam_unix.so\n' >"$d/deep21"
  has "include past the depth cap" "$d/deep1" pam_u2f "" 2
  # `@include` is Debian's: Arch's libpam reads it as a bad type, never an
  # include, and it is off the allowlist (round 10), so it cannot tell.
  printf '@include common-auth\nauth include system-auth\n' >"$d/case"; has "@include" "$d/case" pam_u2f "" 2
  # A bare name is looked up in the config directory (the top stack's), as
  # libpam does, even from a stack included by its absolute path.
  mkdir -p "$d/elsewhere"
  printf 'auth include other\n' >"$d/elsewhere/by-path"
  printf 'auth required pam_unix.so\n' >"$d/elsewhere/other"
  printf "auth include $d/elsewhere/by-path\n" >"$d/case"; has "bare name under an absolute include" "$d/case" pam_u2f "" 0

  # The key lane: off while polkit-1 includes a file with pam_u2f, on for
  # the plain Arch-style chain.
  writes="$test_tmp/sx8-writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  pam_stack_remove_locked() { echo "remove $1" >>"$writes"; return 1; }
  printf 'face\n' >"$d/lock-face"
  # The key lane includes system-local-login, which is checked right before
  # the lane is written (round 11): Arch's here, as on a machine.
  cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$d/"
  printf '#%%PAM-1.0\nauth include other\nauth include system-auth\n' >"$d/polkit-u2f"
  : >"$writes"
  rc=0; pam_stack_key_lane_locked "$d/lane" "$d/lock-face" "$d/sudo" "$d/polkit-u2f" 2>/dev/null || rc=$?
  ! grep -q '^write' "$writes" || bad+="lane written while polkit-1 includes pam_u2f (rc=$rc); "
  : >"$writes"
  rc=0; pam_stack_key_lane_locked "$d/lane" "$d/lock-face" "$d/sudo" "$d/polkit-1" 2>/dev/null || rc=$?
  (( rc == 0 )) && grep -q "^write $d/lane" "$writes" || bad+="lane not written for the Arch-style chain (rc=$rc $(tr '\n' ' ' <"$writes")); "
  [[ -z $bad ]] || fail "pam_stack_has_line answers for the stack as PAM runs it, includes and substacks followed" "$bad"
)
pass "pam_stack_has_line follows auth includes and substacks, and cannot tell where it cannot follow them"

# Regression (round 8, SX-8 brackets, SC-1, SC-2): libpam takes the brackets
# off any field (`[auth]`, `[include]`, `[pam_u2f.so]` all run) and reads a
# line only up to a NUL byte. Where the checks here would read a line
# differently from libpam, they cannot tell (2), the key lane is not
# written, and render and landed refuse the stack; a control of key=value
# actions, as Arch's system-auth has, stays readable.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/sc1"
  mkdir -p "$d"
  bad=""
  printf 'auth optional pam_exec.so quiet /usr/bin/true\nauth required pam_permit.so\n' >"$d/inc"
  printf 'auth sufficient pam_u2f.so cue\n' >"$d/u2f"
  row() {
    local rc=0
    printf '%b\n' "$2" >"$d/case"
    pam_stack_has_line "$d/case" "$3" ${4:+"$4"} 2>/dev/null || rc=$?
    (( rc == $5 )) || bad+="'$1': rc=$rc, want $5; "
  }
  row '[auth] optional pam_exec' '[auth] optional pam_exec.so quiet /usr/bin/true' pam_exec "" 2
  row '[-auth] optional pam_exec' '[-auth] optional pam_exec.so quiet /usr/bin/true' pam_exec "" 2
  row 'auth optional [pam_exec.so]' 'auth optional [pam_exec.so] quiet /usr/bin/true' pam_exec "" 2
  row 'auth [include] inc' 'auth [include] inc' pam_exec "" 2
  row 'auth [substack] inc' 'auth [substack] inc\nauth required pam_permit.so' pam_exec "" 2
  row '[auth] include inc' '[auth] include inc' pam_exec "" 2
  row 'auth include [inc]' 'auth include [inc]' pam_exec "" 2
  row 'auth required pam_deny.so<NUL>x' 'auth required pam_deny.so\0x\nauth required pam_permit.so' pam_deny "" 2
  row 'auth include inc<NUL>x' 'auth include inc\0x' pam_exec "" 2
  row '[auth] sufficient pam_u2f.so' '[auth] sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' pam_u2f "" 2
  row 'auth sufficient [pam_u2f.so]' 'auth sufficient [pam_u2f.so] cue' pam_u2f "" 2
  row 'auth [include] u2f' 'auth [include] u2f' pam_u2f "" 2
  row 'auth sufficient pam_u2f.so<NUL>x' 'auth sufficient pam_u2f.so\0x cue' pam_u2f "" 2
  row '[consent]' 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock [consent]' pam_faceauth consent 2
  row '[key-fallback]' 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock [key-fallback]' pam_faceauth key-fallback 2
  row 'a key=value control' 'auth [success=1 default=bad] pam_unix.so try_first_pass' pam_unix "" 0
  row 'a plain line' 'auth optional pam_exec.so quiet /usr/bin/true' pam_exec "" 0
  row 'brackets in a session line' 'session optional pam_exec.so [a b]\nauth optional pam_exec.so quiet' pam_exec "" 2

  line='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  for text in '[auth] sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' 'auth sufficient [pam_u2f.so] cue' 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\0x' 'auth [include] u2f'; do
    printf '%b\nauth required pam_unix.so\n' "$text" >"$d/stack"
    for mode in face fido2 unfido2 unface; do
      rc=0; pam_stack_render "$d/stack" "$mode" "$line" >/dev/null 2>&1 || rc=$?
      (( rc != 0 )) || bad+="render $mode accepted '$text'; "
    done
  done
  old=$'[auth] sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth required pam_unix.so'
  printf '%s\n' "$old" >"$d/stack"
  rc=0; pam_stack_landed face "$line" "$old" "$line"$'\n'"$old" "$d/stack" || rc=$?
  (( rc != 0 )) || bad+="landed accepted a bracketed type; "

  writes="$test_tmp/sc1-writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  pam_stack_remove_locked() { echo "remove $1" >>"$writes"; return 1; }
  printf 'face\n' >"$d/lock-face"
  # The key lane includes system-local-login, which is checked right before
  # the lane is written (round 11): Arch's here, as on a machine, so each
  # case below is refused for polkit-1.
  cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$d/"
  printf 'auth required pam_unix.so\naccount required pam_unix.so\n' >"$d/system-auth"
  printf '%s\nauth required pam_unix.so\n' 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue' >"$d/sudo"
  for text in '[auth] sufficient pam_u2f.so cue' 'auth sufficient [pam_u2f.so] cue' 'auth [include] u2f' 'auth sufficient pam_u2f.so\0x cue'; do
    printf '%b\nauth required pam_unix.so\n' "$text" >"$d/polkit-1"
    : >"$writes"
    rc=0; pam_stack_key_lane_locked "$d/lane" "$d/lock-face" "$d/sudo" "$d/polkit-1" 2>/dev/null || rc=$?
    (( rc == 2 )) && ! grep -q '^write' "$writes" || bad+="key lane rc=$rc for polkit-1 '$text'; "
  done
  [[ -z $bad ]] || fail "a line libpam reads differently (a bracket outside a control field, a NUL byte) is cannot tell, and no edit takes it" "$bad"
)
pass "a line libpam reads differently (a bracket outside a control field, a NUL byte) is cannot tell, and no edit takes it"

# Regression (round 8, SX-10): render and landed validate an edit against
# the stack as libpam runs it. A stack whose auth include or substack
# names one with a pam_faceauth or pam_u2f line, which no edit here would
# see or change, or one it cannot read, is refused in every mode; the
# included stack is never edited. Arch's sudo and polkit-1, including a
# system-auth with neither module, still take every edit.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/sx10"
  mkdir -p "$d"
  bad=""
  cp "$test_tmp/system-auth" "$d/system-auth"
  line='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  for how in include substack; do
    printf 'auth %s child\nauth required pam_unix.so\n' "$how" >"$d/sudo"
    old=$(<"$d/sudo")
    for child in 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock' 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' 'auth sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue' absent; do
      rm -f "$d/child"
      [[ $child == absent ]] || printf '%s\n' "$child" >"$d/child"
      before=$(cat "$d/child" 2>/dev/null || true)
      for mode in face fido2 unfido2 unface; do
        rc=0; pam_stack_render "$d/sudo" "$mode" "$line" >/dev/null 2>&1 || rc=$?
        (( rc != 0 )) || bad+="render $mode accepted $how of '$child'; "
      done
      rc=0; pam_stack_landed face "$line" "$old" "$line"$'\n'"$old" "$d/sudo" || rc=$?
      (( rc != 0 )) || bad+="landed accepted $how of '$child'; "
      rc=0; problem=$(pam_stack_included_problem "$d/sudo") || rc=$?
      (( rc == 0 )) && [[ $problem == "$d/child "* ]] || bad+="included_problem rc=$rc '$problem' for $how of '$child'; "
      [[ $(cat "$d/child" 2>/dev/null || true) == "$before" ]] || bad+="child edited; "
    done
  done
  printf 'auth include system-auth\naccount include system-auth\n' >"$d/sudo"
  rc=0; new=$(pam_stack_render "$d/sudo" face "$line") || rc=$?
  (( rc == 0 )) && [[ $new == "$line"$'\nauth include system-auth\naccount include system-auth' ]] || bad+="the Arch-style stack does not take the face line (rc=$rc); "
  rc=0; pam_stack_landed face "$line" "$(<"$d/sudo")" "$new" "$d/sudo" || rc=$?
  (( rc == 0 )) || bad+="landed refuses the Arch-style stack (rc=$rc); "
  rc=0; pam_stack_included_problem "$d/sudo" >/dev/null || rc=$?
  (( rc == 1 )) || bad+="included_problem finds one in the Arch-style stack (rc=$rc); "
  [[ -z $bad ]] || fail "render and landed refuse a stack whose includes hold a pam_faceauth or pam_u2f line or cannot be read, and never edit them" "$bad"
)
pass "render and landed refuse a stack whose includes hold a pam_faceauth or pam_u2f line or cannot be read, and never edit them"

# Regression (round 8, 8-X-15 for face setup): every stack sudo and
# polkit-1 include is checked before either is changed, and before
# anything is installed. A child holding a pam_u2f line, or missing, stops
# setup with 2 and the stacks as they were. Face removal checks the same
# before it changes anything, and stops with 1.
for child in 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2' absent; do
  rm -f "$pamd/child" "$pamd/polkit-1" "$pamd/omarchy-lock-face"
  [[ $child == absent ]] || printf '%s\n' "$child" >"$pamd/child"
  printf 'auth include child\nauth include system-auth\n' >"$pamd/sudo"
  rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
  (( rc == 2 )) || fail "face setup stops with 2 when sudo includes '$child'" "rc=$rc $(cat "$out")"
  # Round 10: a missing child is now a stack off the allowlist, refused by
  # pam_stack_check with its own message, before the include check runs.
  grep -q 'cannot be changed by this setup\|is not one this setup can read as libpam reads it' "$out" && grep -q "$pamd/child" "$out" || fail "face setup names the included stack" "$(cat "$out")"
  ! grep -q 'omarchy-pkg-add\|sudo.*install' "$calls" || fail "face setup installs and writes nothing for an include it cannot change around" "$(cat "$calls")"
  [[ $(cat "$pamd/sudo") == $'auth include child\nauth include system-auth' && ! -e $pamd/polkit-1 ]] || fail "face setup leaves the stacks as they were" "$(cat "$pamd/sudo")"
done
printf 'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\n' >"$pamd/child"
printf '%s\nauth include child\nauth include system-auth\n' 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent' >"$pamd/sudo"
before_sudo=$(cat "$pamd/sudo")
rc=0; keep_pam=1 TEST_PKG=present run_script "$remove" present ok match || rc=$?
(( rc == 1 )) || fail "face removal stops with 1 when sudo includes a stack with a pam_u2f line" "rc=$rc $(cat "$out")"
grep -q "$pamd/child" "$out" || fail "face removal names the included stack" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$before_sudo" ]] && ! grep -q 'omarchy-pkg-drop' "$calls" || fail "face removal changes nothing" "$(cat "$calls")"
rm -f "$pamd/child"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face setup and removal check every included stack before changing anything"

# Regression (round 10, Mike's allowlist): an edit reads a stack only when
# every line of it, and of every stack it includes, fits a short allowlist
# of plain forms (pam_stack_check). Stock Arch stacks (test/shell.d/pam-stack,
# copied from pambase, polkit and sudo) and FaceAuth's own lines pass;
# anything else is refused with the stack and the line named, and then
# every check cannot tell (2) and every edit refuses and writes nothing.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r10-allow"
  mkdir -p "$d"
  writes="$d/writes"
  : >"$writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  bad=""
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$SHELL_TEST_DIR/pam-stack/polkit-1" "$SHELL_TEST_DIR/pam-stack/sudo" "$d/"
  for f in system-auth polkit-1 sudo; do
    pam_stack_check "$d/$f" 2>"$d/err" || bad+="stock $f refused: $(cat "$d/err"); "
  done
  face_polkit='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  for top in \
    "#%PAM-1.0\n$face_polkit\nauth       include      system-auth\naccount    include      system-auth\npassword   include      system-auth\nsession    include      system-auth" \
    "auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent\nauth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue\n#%PAM-1.0\nauth\t\tinclude\t\tsystem-auth" \
    "auth    sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth" \
    "auth [success=1\tdefault=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed\nauth sufficient pam_fprintd.so\n  # an indented comment, [brackets] in it\n\n-AUTH Sufficient pam_unix.so\nauth INCLUDE system-auth\nauth Substack $d/system-auth\nauth [ignore=ignore abort=reset new_authtok_reqd=999999999] pam_permit.so"; do
    printf '%b\n' "$top" >"$d/top"
    pam_stack_check "$d/top" 2>"$d/err" || bad+="allowed form refused: $(cat "$d/err"); "
  done
  refuse() {
    local name=$1 rc=0 where=${3:-$d/top}
    pam_stack_check "$d/top" 2>"$d/err" || rc=$?
    (( rc != 0 )) && grep -qF "$where (" "$d/err" || bad+="$name: check rc=$rc '$(cat "$d/err")'; "
    rc=0; pam_stack_has_line "$d/top" pam_unix || rc=$?
    (( rc == 2 )) || bad+="$name: has_line rc=$rc; "
    for mode in face fido2 unfido2 unface; do
      rc=0; pam_stack_render "$d/top" "$mode" "$face_polkit" >/dev/null 2>&1 || rc=$?
      (( rc != 0 )) || bad+="$name: render $mode accepted; "
    done
    rc=0; pam_stack_place_locked "$d/top" face "$face_polkit" 2>/dev/null || rc=$?
    (( rc == 2 )) || bad+="$name: place rc=$rc; "
    if [[ $2 != nul ]]; then
      old=$(<"$d/top")
      rc=0; pam_stack_landed face "$face_polkit" "$old" "$face_polkit"$'\n'"$old" "$d/top" || rc=$?
      (( rc != 0 )) || bad+="$name: landed accepted; "
    fi
  }
  while IFS='|' read -r name text; do
    [[ -n $name ]] || continue
    printf '%b\nauth required pam_unix.so\n' "$text" >"$d/top"
    refuse "$name" line
    grep -qF "$d/top (line 1:" "$d/err" || bad+="$name: line not named '$(cat "$d/err")'; "
  done <<'CASES'
bracket in the type|[auth] required pam_unix.so
bracket in the module|auth required [pam_unix.so]
bracket in an argument|auth required pam_unix.so [arg]
stray ] in an argument|auth required pam_unix.so arg]
escaped ] (SC-1)|auth [success=ok\\] pam_u2f.so cue authfile=/etc/fido2/fido2
line continued|auth required pam_exec.so quiet \\
backslash in an argument|auth required pam_exec.so /usr/bin/a\\ b
backslash in a comment|# a comment \\
nested brackets|auth [[success=ok]] pam_unix.so
bracket inside brackets|auth [success=ok [default=bad]] pam_unix.so
stray [|auth [success=ok pam_unix.so
stray ] as the control|auth success=ok] pam_unix.so
# inside brackets|auth [success=ok#] pam_unix.so
# partway through|auth required pam_unix.so # note
unknown return code|auth [succes=ok] pam_unix.so
return code in capitals|auth [SUCCESS=ok] pam_unix.so
unknown action|auth [success=okay] pam_unix.so
zero jump|auth [success=0] pam_unix.so
word with no action|auth [success] pam_unix.so
empty brackets|auth [] pam_unix.so
space inside the bracket|auth [ success=ok] pam_unix.so
two spaces between words|auth [success=ok  default=bad] pam_unix.so
carriage return|auth required pam_unix.so\r
control character|auth required pam_unix.so\001
@include|@include common-auth
nameless include|auth include
nameless substack|auth substack
nameless INCLUDE|auth INCLUDE
include by a relative path|auth include ./system-auth
no control|auth
no module|auth required
unknown type|authx required pam_unix.so
unknown control|auth requisitex pam_unix.so
CASES
  printf 'auth required pam_unix.so\0suffix\nauth include system-auth\n' >"$d/top"
  refuse "NUL byte" nul
  # Includes: loops by every spelling, a self-include, targets that are
  # missing or not regular files, an included stack off the allowlist,
  # and depth past libpam's (16 stacks, the top one counted). A refusal
  # names the stack as the include spells it, where the third field says.
  ln -sf top "$d/top-link"
  mkdir -p "$d/dir"
  rm -f "$d/fifo"; mkfifo "$d/fifo"
  printf '[auth] sufficient pam_u2f.so cue\n' >"$d/odd-child"
  printf 'auth required pam_unix.so\0x\n' >"$d/nul-child"
  printf 'auth include top\n' >"$d/back"
  while IFS='|' read -r name text where; do
    [[ -n $name ]] || continue
    printf '%b\nauth required pam_unix.so\n' "$text" >"$d/top"
    refuse "$name" include "${where:+$d/$where}"
  done <<CASES
include self|auth include top
substack self|auth substack top
INCLUDE self|AUTH INCLUDE top
self by its absolute path|auth include $d/top
self by a dotted absolute path|auth include $d/./top|./top
self through a link|auth include top-link|top-link
loop through another stack (SX-10)|auth include back
account include loop|account include back
missing include|auth include absent|absent
FIFO include|auth include fifo|fifo
directory include|auth include dir|dir
included stack off the allowlist|auth include odd-child|odd-child
included stack with a NUL|auth substack nul-child|nul-child
CASES
  for i in $(seq 1 17); do printf 'auth include c%d\n' $((i + 1)) >"$d/c$i"; done
  printf 'auth required pam_permit.so\n' >"$d/c18"
  pam_stack_check "$d/c3" 2>"$d/err" || bad+="16 stacks deep refused: $(cat "$d/err"); "
  rc=0; pam_stack_check "$d/c2" 2>"$d/err" || rc=$?
  (( rc != 0 )) && grep -q 'deeper than' "$d/err" || bad+="17 stacks deep rc=$rc; "
  printf 'auth include c11\nauth include c2\n' >"$d/top"
  rc=0; pam_stack_check "$d/top" 2>/dev/null || rc=$?
  (( rc != 0 )) || bad+="a stack reached again deeper than the limit passed; "
  [[ ! -s $writes ]] || bad+="a refused stack was written: $(cat "$writes"); "
  [[ -z $bad ]] || fail "the allowlist passes stock and FaceAuth stacks and refuses everything else, naming the stack and line" "$bad"
)
pass "the allowlist passes stock and FaceAuth stacks and refuses everything else, naming the stack and line"

# Regression (round 10, SX-10, SC-1): the seats' inputs that a check
# answered "cannot tell" for while the edit went ahead. A loop back to the
# top stack, a self-include by any spelling and a nameless include each
# now fail has_line (2), the included-problem check (0), render and
# landed, and nothing is written. SC-1's escaped bracket, which libpam
# 1.7.3 fails, is refused instead of read as a pam_u2f line.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r10-sx10"
  mkdir -p "$d"
  cp "$test_tmp/system-auth" "$d/system-auth"
  writes="$d/writes"
  : >"$writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  bad=""
  line='auth sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  for scenario in 'include self' 'substack self' 'INCLUDE self' "include $d/self" 'include' 'substack' 'include other'; do
    printf 'auth %s\nauth required pam_unix.so\n' "$scenario" >"$d/self"
    printf 'auth include self\n' >"$d/other"
    rc_has=0; pam_stack_has_line "$d/self" pam_u2f || rc_has=$?
    rc_guard=0; pam_stack_included_problem "$d/self" >/dev/null || rc_guard=$?
    rc_render=0; pam_stack_render "$d/self" face "$line" >/dev/null 2>&1 || rc_render=$?
    rc_place=0; pam_stack_place_locked "$d/self" face "$line" 2>/dev/null || rc_place=$?
    old=$(<"$d/self")
    rc_landed=0; pam_stack_landed face "$line" "$old" "$line"$'\n'"$old" "$d/self" || rc_landed=$?
    (( rc_has == 2 && rc_guard == 0 && rc_render != 0 && rc_place == 2 && rc_landed != 0 )) ||
      bad+="'$scenario': has=$rc_has guard=$rc_guard render=$rc_render place=$rc_place landed=$rc_landed; "
  done
  printf '%s\n%s\n' 'auth [success=ok\] pam_u2f.so cue authfile=/etc/fido2/fido2' 'auth include system-auth' >"$d/sudo"
  old=$(<"$d/sudo")
  rc=0; pam_stack_has_line "$d/sudo" pam_u2f || rc=$?
  (( rc == 2 )) || bad+="SC-1 has_line rc=$rc; "
  rc=0; new=$(pam_stack_render "$d/sudo" unfido2 "" 2>/dev/null) || rc=$?
  (( rc != 0 )) || bad+="SC-1 render unfido2 stripped the line; "
  rc=0; pam_stack_landed unfido2 "" "$old" 'auth include system-auth' "$d/sudo" || rc=$?
  (( rc != 0 )) || bad+="SC-1 landed accepted the strip; "
  [[ ! -s $writes ]] || bad+="written: $(cat "$writes"); "
  [[ -z $bad ]] || fail "loops, self-includes, nameless includes and SC-1's escaped bracket are refused by every check, and nothing is written" "$bad"
)
pass "loops, self-includes, nameless includes and SC-1's escaped bracket are refused by every check, and nothing is written"

# Regression (round 10, SX-10): a new polkit-1 runs the stack it includes
# (system-auth), so creating one checks that stack the way an edit checks
# what it includes: missing, off the allowlist or holding a pam_u2f line
# refuses, before anything is written. Face setup stops on it before
# anything is installed, and again right before the stacks are written,
# so a system-auth that changes during enrollment still stops it there;
# face setup's own creation checks once more under the lock.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r10-create"
  mkdir -p "$d"
  writes="$d/writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  bad=""
  for sa in missing u2f odd; do
    rm -f "$d/system-auth" "$d/polkit-1"
    case $sa in
      u2f) printf 'auth sufficient pam_u2f.so cue\nauth required pam_unix.so\n' >"$d/system-auth" ;;
      odd) printf 'auth [success=ok\\] pam_unix.so\n' >"$d/system-auth" ;;
    esac
    : >"$writes"
    rc=0; pam_stack_create_locked "$d/polkit-1" $'auth sufficient pam_u2f.so cue authfile=/etc/fido2/fido2\nauth include system-auth' fido2 "" 2>"$d/err" || rc=$?
    (( rc == 2 )) && [[ ! -s $writes && ! -e $d/polkit-1 ]] && grep -q "$d/system-auth" "$d/err" || bad+="create over $sa system-auth: rc=$rc $(cat "$writes" "$d/err"); "
  done
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$d/system-auth"
  : >"$writes"
  rc=0; pam_stack_create_locked "$d/polkit-1" $'auth include system-auth' fido2 "" || rc=$?
  (( rc == 0 )) && grep -qx "write $d/polkit-1" "$writes" || bad+="create over stock system-auth: rc=$rc $(cat "$writes"); "
  [[ -z $bad ]] || fail "a new polkit-1 is created only over a system-auth that passes the same checks as an edit" "$bad"
)
for sa in missing u2f odd; do
  rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face"
  rm -rf "$backups"; mkdir -p "$backups"
  mv "$pamd/system-auth" "$pamd/system-auth.keep"
  case $sa in
    u2f) printf 'auth sufficient pam_u2f.so cue\nauth required pam_unix.so\n' >"$pamd/system-auth" ;;
    odd) printf 'auth required pam_unix.so # trailing\n' >"$pamd/system-auth" ;;
  esac
  # Already configured, so sudo itself needs no change and is not what stops setup.
  printf '%s\nauth required pam_unix.so\n' "$face_sudo" >"$pamd/sudo"
  rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
  [[ -s $calls ]] && saw="$(cat "$calls")" || saw=""
  rm -f "$pamd/system-auth"; mv "$pamd/system-auth.keep" "$pamd/system-auth"
  (( rc == 2 )) || fail "face setup stops with 2 when the polkit-1 it would create includes a $sa system-auth" "rc=$rc $(cat "$out")"
  [[ -z $saw ]] || fail "face setup installs, enrolls and writes nothing first ($sa system-auth)" "$saw"
  grep -q 'polkit-1 cannot be created by this setup' "$out" && grep -q "$pamd/system-auth" "$out" || fail "face setup names system-auth ($sa)" "$(cat "$out")"
  [[ ! -e $pamd/polkit-1 && $(cat "$pamd/sudo") == "$face_sudo"$'\nauth required pam_unix.so' ]] || fail "face setup leaves the stacks as they were ($sa)"
done
# system-auth goes while enrollment runs: the second check, right before
# the stacks are written, stops setup with nothing written.
cp "$stub_bin/faceauth" "$test_tmp/faceauth-real"
cat >"$stub_bin/faceauth" <<SH
#!/bin/bash
[[ \${1:-} == enroll ]] && rm -f "\$TEST_PAMD/system-auth"
exec "$test_tmp/faceauth-real" "\$@"
SH
cp "$pamd/system-auth" "$test_tmp/system-auth.keep"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face"
rc=0; run_script "$setup" present ok match || rc=$?
cp "$test_tmp/faceauth-real" "$stub_bin/faceauth"
cp "$test_tmp/system-auth.keep" "$pamd/system-auth"
(( rc == 2 )) && grep -q $'^faceauth\tenroll' "$calls" || fail "face setup checks the stacks again right before writing them" "rc=$rc $(cat "$out")"
! grep -q '\.sudo\.omarchy\.\|\.polkit-1\.omarchy\.\|omarchy-lock-face' "$calls" && [[ ! -e $pamd/polkit-1 && $(cat "$pamd/sudo") == 'auth include system-auth' ]] || fail "nothing is written when the second check fails" "$(cat "$calls")"
# Face setup's own creation, under the lock, checks once more.
(
  export TEST_LOG="$calls" TEST_PAMD="$pamd" TEST_BACKUPS="$backups" TEST_STORE="$store"
  export OMARCHY_PATH="$omarchy_tree" XDG_RUNTIME_DIR="$test_tmp" PATH="$stub_bin:$PATH"
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  eval "$(sed -n -e '/^marker_dir=/p' -e '/^created_marker=/p' -e '/^polkit_face_line=/p' "$setup_copy")"
  eval "$(sed -n '/^polkit_stack="/,/"$/p' "$setup_copy")"
  eval "$(sed -n '/^create_polkit_locked() {$/,/^}$/p' "$setup_copy")"
  rm -f "$pamd/polkit-1"; rm -rf "$backups"; mkdir -p "$backups"
  mv "$pamd/system-auth" "$test_tmp/system-auth.away"
  : >"$calls"
  rc=0; create_polkit_locked 2>/dev/null || rc=$?
  mv "$test_tmp/system-auth.away" "$pamd/system-auth"
  (( rc == 2 )) && [[ ! -e $pamd/polkit-1 && ! -e $backups/polkit-1.created-by-faceauth ]] && ! grep -q 'install\|mktemp\|cp' "$calls" || exit 1
  rc=0; create_polkit_locked || rc=$?
  (( rc == 0 )) && [[ -f $pamd/polkit-1 ]] || exit 2
  rm -f "$pamd/polkit-1" "$backups/polkit-1.created-by-faceauth"
) >"$out" 2>&1 || fail "face setup's own polkit-1 creation refuses a missing system-auth and writes nothing (step $?)" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "a polkit-1 over a missing, unreadable-as-libpam or pam_u2f system-auth is refused before anything is installed, and again before anything is written"

# Regression (round 10, 8-X-15): face removal checks sudo and polkit-1 in
# full before writing either. With a valid sudo and a polkit-1 holding a
# bracketed include or a NUL byte, it stops with 1 and writes nothing at
# all: not sudo, not the lock screen's key lane, no package.
for kind in bracket nul; do
  printf '%s\nauth include system-auth\n' 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent' >"$pamd/sudo"
  if [[ $kind == bracket ]]; then
    printf '%s\nauth [include] system-auth\n' 'auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent' >"$pamd/polkit-1"
  else
    printf '%s\nauth required pam_unix.so\0suffix\nauth include system-auth\n' 'auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent' >"$pamd/polkit-1"
  fi
  printf '#%%PAM-1.0\nauth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock key-unlock\nauth       required                    pam_deny.so\n' >"$pamd/omarchy-lock-fido2"
  before_sudo=$(cat "$pamd/sudo"); before_polkit=$(md5sum <"$pamd/polkit-1")
  rc=0; keep_pam=1 TEST_PKG=present run_script "$remove" present ok match --keep-templates || rc=$?
  (( rc == 1 )) || fail "face removal stops with 1 on a polkit-1 with a $kind" "rc=$rc $(cat "$out")"
  grep -q "$pamd/polkit-1" "$out" || fail "face removal names polkit-1 ($kind)" "$(cat "$out")"
  [[ $(cat "$pamd/sudo") == "$before_sudo" && $(md5sum <"$pamd/polkit-1") == "$before_polkit" && -f $pamd/omarchy-lock-fido2 ]] || fail "face removal writes neither stack nor removes the key lane ($kind)" "$(cat "$calls")"
  ! grep -q $'omarchy-pkg-drop\\|^sudo\trm\\|^sudo\tinstall\\|^sudo\tmktemp' "$calls" || fail "face removal changes nothing at all ($kind)" "$(cat "$calls")"
done
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-fido2"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face removal checks both stacks in full before writing either, and stops with nothing written"

# Regression (round 10): the depth bound is libpam's own, and libpam and
# the allowlist agree on SC-1's escaped bracket. A tiny program runs the
# real libpam (pam_start_confdir, pam_permit only) on synthetic stacks in a
# private directory: a chain 16 stacks deep authenticates and passes
# pam_stack_check, 17 fails in both, a self-include fails in both, and
# `[success=ok\]` fails in libpam and is refused here while `[success=ok]`
# passes both. Skipped where no compiler or libpam headers are installed.
if command -v cc >/dev/null 2>&1 && [[ -f /usr/include/security/pam_appl.h ]]; then
  lp="$test_tmp/libpam"
  mkdir -p "$lp/conf"
  cat >"$lp/h.c" <<'C'
#include <security/pam_appl.h>
#include <stdio.h>
static int conv(int n, const struct pam_message **m, struct pam_response **r, void *d) { (void)n; (void)m; (void)d; *r = NULL; return PAM_CONV_ERR; }
int main(int argc, char **argv) {
  struct pam_conv c = { conv, NULL }; pam_handle_t *h = NULL;
  if (argc != 3) return 3;
  int rc = pam_start_confdir(argv[2], "nobody", &c, argv[1], &h);
  if (rc != PAM_SUCCESS) return 2;
  rc = pam_authenticate(h, 0);
  pam_end(h, rc);
  return rc == PAM_SUCCESS ? 0 : 1;
}
C
  if cc -o "$lp/h" "$lp/h.c" -lpam 2>"$lp/cc.err"; then
    (
      source "$ROOT/install/helpers/pam-stack.sh"
      c="$lp/conf"
      bad=""
      agree() {
        local name=$1 want=$2 lib=0 chk=0
        "$lp/h" "$c" "$name" || lib=$?
        pam_stack_check "$c/$name" 2>/dev/null || chk=$?
        if [[ $want == pass ]]; then (( lib == 0 && chk == 0 )) || bad+="$name: libpam=$lib check=$chk, want both to pass; "
        else (( lib != 0 && chk != 0 )) || bad+="$name: libpam=$lib check=$chk, want both to fail; "; fi
      }
      for i in $(seq 1 16); do printf 'auth include c%d\n' $((i + 1)) >"$c/c$i"; done
      printf 'auth required pam_permit.so\n' >"$c/c17"
      agree c2 pass
      agree c1 fail
      printf 'auth include self\nauth required pam_permit.so\n' >"$c/self"; agree self fail
      printf '%s\n' 'auth [success=ok\] pam_permit.so' 'auth required pam_permit.so' >"$c/esc"; agree esc fail
      printf '%s\n' 'auth [success=ok] pam_permit.so' 'auth required pam_permit.so' >"$c/ctl"; agree ctl pass
      (( pam_stack_include_depth == 16 )) || bad+="pam_stack_include_depth=$pam_stack_include_depth; "
      [[ -z $bad ]] || fail "the allowlist's depth bound and bracket reading agree with the real libpam" "$bad"
    )
    pass "the allowlist's depth bound and bracket reading agree with the real libpam"
  else
    skip "libpam agreement: the probe did not build ($(head -c 200 "$lp/cc.err"))"
  fi
else
  skip "libpam agreement: no C compiler or libpam headers"
fi

# Regression (round 11, SX-10): the lock screen's stacks (omarchy-lock-face,
# and the key lane omarchy-lock-fido2) include system-local-login. Setup
# checks both as new stacks, with every stack they include, before
# anything is installed, and again right before each is written: with
# system-local-login missing or off the allowlist, or a stack it includes
# missing, setup stops with 2, installs, enrolls and writes nothing, and
# names the stack it cannot read.
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
for sll in missing odd login-missing; do
  rm -rf "$backups"; mkdir -p "$backups"
  rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  case $sll in
    missing) rm -f "$pamd/system-local-login"; want="$pamd/system-local-login" ;;
    odd) printf 'account include system-login # trailing\n' >"$pamd/system-local-login"; want="$pamd/system-local-login" ;;
    login-missing) rm -f "$pamd/system-login"; want="$pamd/system-login" ;;
  esac
  rc=0; run_script "$setup" present ok match || rc=$?
  saw=$(cat "$calls")
  cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
  (( rc == 2 )) || fail "face setup stops with 2 when the lock screen's stacks include a $sll system-local-login" "rc=$rc $(cat "$out")"
  [[ -z $saw ]] || fail "face setup installs, enrolls and writes nothing first ($sll)" "$saw"
  [[ ! -e $pamd/omarchy-lock-face && ! -e $pamd/omarchy-lock-fido2 && ! -e $pamd/polkit-1 && $(cat "$pamd/sudo") == 'auth include system-auth' ]] || fail "face setup writes no stack ($sll)" "$(ls -A "$pamd")"
  grep -q 'omarchy-lock-' "$out" && grep -qF "$want" "$out" || fail "face setup names the lock screen's stack and the one it cannot read ($sll)" "$(cat "$out")"
done
# system-local-login goes while enrollment runs: the second check, right
# before the stacks are written, stops setup with nothing written.
cp "$stub_bin/faceauth" "$test_tmp/faceauth-real"
cat >"$stub_bin/faceauth" <<SH
#!/bin/bash
[[ \${1:-} == enroll ]] && rm -f "\$TEST_PAMD/system-local-login"
exec "$test_tmp/faceauth-real" "\$@"
SH
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
rc=0; run_script "$setup" present ok match || rc=$?
cp "$test_tmp/faceauth-real" "$stub_bin/faceauth"
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$pamd/"
(( rc == 2 )) && grep -q $'^faceauth\tenroll' "$calls" || fail "face setup checks the lock screen's stacks again right before writing" "rc=$rc $(cat "$out")"
! grep -q '\.sudo\.omarchy\.\|\.polkit-1\.omarchy\.\|omarchy-lock-' "$calls" && [[ ! -e $pamd/polkit-1 && ! -e $pamd/omarchy-lock-face ]] || fail "nothing is written when that check fails" "$(cat "$calls")"
# Each lock stack is checked once more as it is published, under the lock:
# the face lane, and the key lane FIDO2 or face setup writes.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r11-lock"
  mkdir -p "$d"
  writes="$d/writes"
  : >"$writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  lock=$'#%PAM-1.0\nauth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock timeout=8\nauth       required                    pam_deny.so\naccount    include                     system-local-login'
  cp "$test_tmp/system-auth" "$d/system-auth"
  printf 'face\n' >"$d/lock-face"
  printf '%s\nauth include system-auth\n' 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue' >"$d/sudo"
  printf 'auth include system-auth\n' >"$d/polkit-1"
  rc=0; pam_stack_publish_locked "$d/omarchy-lock-face" "$lock" 2>"$d/err" || rc=$?
  (( rc == 2 )) && [[ ! -s $writes ]] && grep -qF "$d/system-local-login" "$d/err" || { echo "face lane over a missing system-local-login: rc=$rc $(cat "$writes" "$d/err")"; exit 1; }
  rc=0; pam_stack_key_lane_locked "$d/omarchy-lock-fido2" "$d/lock-face" "$d/sudo" "$d/polkit-1" 2>"$d/err" || rc=$?
  (( rc == 2 )) && [[ ! -s $writes ]] && grep -qF "$d/system-local-login" "$d/err" || { echo "key lane over a missing system-local-login: rc=$rc $(cat "$writes" "$d/err")"; exit 2; }
  cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$d/"
  rc=0; pam_stack_publish_locked "$d/omarchy-lock-face" "$lock" || rc=$?
  (( rc == 0 )) && grep -qx "write $d/omarchy-lock-face" "$writes" || { echo "face lane over Arch's system-local-login: rc=$rc $(cat "$writes")"; exit 3; }
  rc=0; pam_stack_key_lane_locked "$d/omarchy-lock-fido2" "$d/lock-face" "$d/sudo" "$d/polkit-1" || rc=$?
  (( rc == 0 )) && grep -qx "write $d/omarchy-lock-fido2" "$writes" || { echo "key lane over Arch's system-local-login: rc=$rc $(cat "$writes")"; exit 4; }
) >"$out" 2>&1 || fail "each lock stack is checked, with system-local-login, right before it is published, and refused with nothing written" "$(cat "$out")"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "the lock screen's stacks are checked with system-local-login before anything is installed, again before they are written, and as they are published"

# Regression (round 11, 8-X-15): face setup makes its change to sudo and
# polkit-1 as a pair before anything is installed, without writing:
# sudo's render and landed check, then polkit-1's read against the sudo it
# would write, then both as they would stand. A polkit-1 that includes or
# substacks sudo (sudo would hold the face line), or a sudo that includes
# polkit-1 (polkit-1 would), stops setup with 2 and nothing installed,
# enrolled or written. Removal does the same: a polkit-1 holding only the
# face line, a stack with no password line, stops it with 1 before sudo is
# written.
r11_face_sudo='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
r11_face_polkit='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
for top in 'auth include sudo' 'auth substack sudo'; do
  rm -rf "$backups"; mkdir -p "$backups"
  rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  printf '#%%PAM-1.0\n%s\naccount include system-auth\n' "$top" >"$pamd/polkit-1"
  before_polkit=$(cat "$pamd/polkit-1")
  rc=0; run_script "$setup" present ok match || rc=$?
  (( rc == 2 )) || fail "face setup stops with 2 when polkit-1 has '$top'" "rc=$rc $(cat "$out")"
  [[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing for '$top'" "$(cat "$calls")"
  [[ $(cat "$pamd/sudo") == 'auth include system-auth' && $(cat "$pamd/polkit-1") == "$before_polkit" && ! -e $pamd/omarchy-lock-face ]] || fail "face setup leaves both stacks as they were ('$top')" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
  grep -qF "$pamd/polkit-1" "$out" && grep -q 'pam_faceauth' "$out" || fail "face setup names polkit-1 and the face line it would find in sudo ('$top')" "$(cat "$out")"
done
cp "$SHELL_TEST_DIR/pam-stack/polkit-1" "$pamd/polkit-1"
printf '%s\nauth include polkit-1\n' "$r11_face_sudo" >"$pamd/sudo"
rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
(( rc == 2 )) || fail "face setup stops with 2 when sudo includes polkit-1" "rc=$rc $(cat "$out")"
[[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing when sudo includes polkit-1" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "$r11_face_sudo"$'\nauth include polkit-1' ]] && cmp -s "$pamd/polkit-1" "$SHELL_TEST_DIR/pam-stack/polkit-1" || fail "face setup leaves both stacks as they were (sudo includes polkit-1)" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
grep -qF "$pamd/sudo" "$out" && grep -q 'once both stacks are changed' "$out" || fail "face setup names sudo, as it would stand" "$(cat "$out")"
# The same stacks without the cross include still take setup, both written.
printf '#%%PAM-1.0\nauth include system-auth\naccount include system-auth\n' >"$pamd/polkit-1"
rm -rf "$backups"; mkdir -p "$backups"
run_script "$setup" present ok match || fail "face setup goes ahead when neither stack includes the other" "$(cat "$out")"
grep -qxF "$r11_face_polkit" "$pamd/polkit-1" && grep -qxF "$r11_face_sudo" "$pamd/sudo" || fail "and writes both" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
# Removal: polkit-1 holds only the face line.
printf '%s\nauth include system-auth\n' "$r11_face_sudo" >"$pamd/sudo"
printf '%s\n' "$r11_face_polkit" >"$pamd/polkit-1"
rm -f "$pamd/omarchy-lock-fido2"
before_sudo=$(cat "$pamd/sudo"); before_polkit=$(cat "$pamd/polkit-1")
rc=0; keep_pam=1 TEST_PKG=present run_script "$remove" present ok match --keep-templates || rc=$?
(( rc == 1 )) || fail "face removal stops with 1 when polkit-1 holds only the face line" "rc=$rc $(cat "$out")"
[[ $(cat "$pamd/sudo") == "$before_sudo" && $(cat "$pamd/polkit-1") == "$before_polkit" ]] || fail "face removal writes neither stack" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
! grep -q $'omarchy-pkg-drop\\|^sudo\trm\\|^sudo\tinstall\\|^sudo\tmktemp\\|omarchy-restart-hyprctl' "$calls" || fail "face removal changes nothing at all when polkit-1 holds only the face line" "$(cat "$calls")"
grep -qF "$pamd/polkit-1" "$out" && grep -qF 'no `auth include system-auth` line' "$out" || fail "face removal names polkit-1 and what it lacks" "$(cat "$out")"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face setup and removal make their change to sudo and polkit-1 as a pair before anything is installed or written"

# Regression (round 11, 8-X-15): the pair check reads each stack the first
# step changes as changed by any name the kernel would follow to it once
# written (a link, a linked directory), and a hard link to the old file as
# the old file, which the write leaves behind; it writes nothing and
# leaves no proposal behind.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r11-pair"
  mkdir -p "$d"
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$d/"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  pface='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  bad=""
  pair() {
    local want=$1 name=$2 rc=0 before after
    before=$(cd "$d" && ls -lA --time-style=+%s.%N | md5sum)
    problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "") || rc=$?
    after=$(cd "$d" && ls -lA --time-style=+%s.%N | md5sum)
    (( rc == want )) || bad+="$name: rc=$rc ($problem), want $want; "
    [[ $before == "$after" ]] || bad+="$name: the directory changed; "
    (( ${#pam_stack_proposed[@]} == 0 )) || bad+="$name: a proposal was left behind; "
  }
  reset() { rm -rf "$d/polkit-1" "$d/alias" "$d/old" "$d/dirlink"; cp "$SHELL_TEST_DIR/pam-stack/sudo" "$d/sudo"; }
  reset; cp "$SHELL_TEST_DIR/pam-stack/polkit-1" "$d/polkit-1"; pair 1 "Arch's stacks"
  reset; printf 'auth include sudo\n' >"$d/polkit-1"; pair 0 "polkit-1 includes sudo"
  [[ $problem == "$d/polkit-1 "* && $problem == *pam_faceauth* ]] || bad+="polkit-1 includes sudo is named as '$problem'; "
  # These hold their face line already, so the include alone stops them.
  reset; printf '%s\nauth include %s\n' "$pface" "$d/sudo" >"$d/polkit-1"; pair 0 "polkit-1 includes sudo by its absolute path"
  reset; ln -s sudo "$d/alias"; printf '%s\nauth substack alias\n' "$pface" >"$d/polkit-1"; pair 0 "polkit-1 substacks a link to sudo"
  reset; mkdir "$d/sub"; ln -s .. "$d/sub/up"; printf '%s\nauth include %s\n' "$pface" "$d/sub/up/sudo" >"$d/polkit-1"; pair 0 "polkit-1 includes sudo through a linked directory"; rm -rf "$d/sub"
  reset; ln "$d/sudo" "$d/old"; printf '%s\nauth include old\n' "$pface" >"$d/polkit-1"; pair 1 "polkit-1 includes a hard link to the old sudo, which the write leaves as it was"
  reset; ln -s sudo "$d/polkit-1"; pair 1 "polkit-1 a link to sudo (setup writes sudo, then polkit-1 over the link)"
  reset; cp "$SHELL_TEST_DIR/pam-stack/polkit-1" "$d/polkit-1"; printf '%s\nauth include polkit-1\n' "$face" >"$d/sudo"; pair 0 "sudo includes polkit-1"
  [[ $problem == "$d/sudo "* && $problem == *'once both stacks are changed'* ]] || bad+="sudo includes polkit-1 is named as '$problem'; "
  reset; rm -f "$d/polkit-1"; problem=""; rc=0
  problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" $'auth include system-auth\naccount include system-auth') || rc=$?
  (( rc == 1 )) && [[ ! -e $d/polkit-1 ]] || bad+="a polkit-1 to be created over Arch's system-auth: rc=$rc ($problem); "
  rc=0; problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "" "$d/omarchy-lock-face" $'auth required pam_deny.so\naccount include system-local-login') || rc=$?
  (( rc == 1 )) || bad+="a lock stack over Arch's system-local-login: rc=$rc ($problem); "
  mv "$d/system-local-login" "$d/sll.away"
  rc=0; problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "" "$d/omarchy-lock-face" $'auth required pam_deny.so\naccount include system-local-login') || rc=$?
  mv "$d/sll.away" "$d/system-local-login"
  (( rc == 0 )) && [[ $problem == "$d/omarchy-lock-face "* && $problem == *"$d/system-local-login"* ]] || bad+="a lock stack over a missing system-local-login: rc=$rc ($problem); "
  [[ -z $bad ]] || fail "the pair check reads the stacks as the write path would leave them, and writes nothing" "$bad"
)
pass "the pair check reads the stacks as the write path would leave them, through links and not through hard links, and writes nothing"

# Regression (round 11, Codex P2): Hyprland binds Super+Ctrl+Shift+L
# (default/hypr/bindings/faceauth.lua) only where the faceauth program is
# installed, and reads that once, when it loads its config. Setup reloads
# Hyprland once the package is there, and removal once it is gone, so the
# shortcut comes and goes with face authentication.
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
run_script "$setup" present ok match || fail "setup succeeds for the reload check" "$(cat "$out")"
add_line=$(grep -nx $'omarchy-pkg-add\tomarchy-faceauth' "$calls" | head -1 | cut -d: -f1) || add_line=""
reload_line=$(grep -nxE $'omarchy-restart-hyprctl\t?' "$calls" | head -1 | cut -d: -f1) || reload_line=""
[[ -n $add_line && -n $reload_line ]] && (( add_line < reload_line )) || fail "setup reloads Hyprland after it installs the faceauth package" "$(cat "$calls")"
(( $(grep -cxE $'omarchy-restart-hyprctl\t?' "$calls") == 1 )) || fail "setup reloads Hyprland once" "$(cat "$calls")"
keep_pam=1 run_script "$remove" present ok match || fail "removal succeeds for the reload check" "$(cat "$out")"
drop_line=$(grep -n $'^omarchy-pkg-drop\tomarchy-faceauth' "$calls" | head -1 | cut -d: -f1) || drop_line=""
reload_line=$(grep -nxE $'omarchy-restart-hyprctl\t?' "$calls" | head -1 | cut -d: -f1) || reload_line=""
[[ -n $drop_line && -n $reload_line ]] && (( drop_line < reload_line )) || fail "removal reloads Hyprland after it drops the faceauth package" "$(cat "$calls")"
rm -f "$pamd/omarchy-lock-face"
run_script "$setup" absent ok match && fail "setup without an IR camera still fails"
! grep -q 'omarchy-restart-hyprctl' "$calls" || fail "setup that installs nothing reloads nothing" "$(cat "$calls")"
rm -rf "$backups"; mkdir -p "$backups"; rm -f "$pamd/polkit-1"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "setup and removal reload Hyprland around the faceauth package, so its shortcut follows it"

# Regression (round 11, SC-5): the shell's allowlist, like the agent's,
# counts a control only in ASCII letters, before it folds case. In a UTF-8
# locale awk lowercases `substac\u212A` (a Kelvin sign) to `substack`,
# which libpam fails, so a reader running in the person's locale (the key
# line check, here) would otherwise take the line for a substack.
r11_utf8=""
for r11_loc in C.UTF-8 en_US.UTF-8; do
  [[ $(printf 'substac\xe2\x84\xaa\n' | LC_ALL=$r11_loc awk '{ print tolower($0) }' 2>/dev/null) == substack ]] && { r11_utf8=$r11_loc; break; }
done
if [[ -z $r11_utf8 ]]; then
  skip "the shell's allowlist counts a control only in ASCII letters (no UTF-8 locale in which awk folds a Kelvin sign)"
else
  (
    source "$ROOT/install/helpers/pam-stack.sh"
    d="$test_tmp/r11-sc5"
    mkdir -p "$d"
    bad=""
    K=$'\xe2\x84\xaa'
    for ctl in "substac$K" "SUBSTAC$K" "requisite$K" "inc"$'\xc4\xb1'"ude"; do
      printf 'auth %s other\nauth include system-auth\n' "$ctl" >"$d/case"
      rc=0; problem=$(LC_ALL=$r11_utf8 pam_stack_key_problem "$d/case") || rc=$?
      (( rc == 0 )) && [[ $problem == *"a control other than"* ]] || bad+="'$ctl' read as a control under $r11_utf8 (rc=$rc: $problem); "
      rc=0; LC_ALL=$r11_utf8 pam_stack_check "$d/case" 2>/dev/null || rc=$?
      (( rc != 0 )) || bad+="pam_stack_check took '$ctl' under $r11_utf8; "
    done
    printf 'auth SubStack other\nauth include system-auth\n' >"$d/case"
    rc=0; problem=$(LC_ALL=$r11_utf8 pam_stack_key_problem "$d/case") || rc=$?
    (( rc == 1 )) || bad+="an ASCII control in any case is a problem under $r11_utf8 (rc=$rc: $problem); "
    [[ -z $bad ]] || fail "the shell's allowlist counts a control only in ASCII letters, in any locale" "$bad"
  )
  pass "the shell's allowlist counts a control only in ASCII letters, in any locale, as libpam does"
fi

# Regression (round 12, SX-10): a stack written whole in place of the one
# there (a lock screen's) is checked as the stack it will become. A stack
# it would include that includes it back, by any name the kernel would
# follow to the entry the write replaces (its bare name, its absolute path,
# spelled with a leading or a doubled /, a link to it, a link to its
# directory, or its own name when that is a link, which the write's rename
# replaces), is an include loop: the new-stack check, the pair check and
# the publish refuse it, naming it, and nothing is written. A hard link to
# the old stack, and the file a link at its name leads to, stay stacks of
# their own, which the write leaves as they were: they are read as they
# are, the stack is written, and it then passes pam_stack_check.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r12-loop"
  mkdir -p "$d"
  pam_stack_write() { printf '%s\n' "$2" >"$1.r12" && mv -Tf -- "$1.r12" "$1"; }
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  pface='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  new=$'auth sufficient pam_faceauth.so socket=/run/faceauth/sock\nauth required pam_deny.so\naccount include system-local-login'
  lock=$d/omarchy-lock-face
  bad=""
  reset() {
    rm -rf "${d:?}"/*
    cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$SHELL_TEST_DIR/pam-stack/sudo" "$SHELL_TEST_DIR/pam-stack/polkit-1" "$d/"
    printf 'auth required pam_deny.so\n' >"$lock"
  }
  listing() { { (cd "$d" && ls -lAi --time-style=+%s.%N && cat -- * 2>/dev/null) || true; } | md5sum; }
  one() {
    local want=$1 name=$2 inc=$3 rc before problem
    printf 'account include %s\n' "$inc" >"$d/system-local-login"
    before=$(listing)
    rc=0; problem=$(pam_stack_new_problem "$lock" "$new") || rc=$?
    if (( want == 0 )); then
      (( rc == 0 )) && [[ $problem == *"include loop"* ]] || bad+="$name: new-stack check rc=$rc ($problem), want the loop; "
    else
      (( rc == 1 )) || bad+="$name: new-stack check rc=$rc ($problem), want none; "
    fi
    rc=0; problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "" "$lock" "$new") || rc=$?
    if (( want == 0 )); then
      (( rc == 0 )) && [[ $problem == "$lock (it cannot be written: "*"include loop"* ]] || bad+="$name: pair check rc=$rc ($problem), want the lock stack named; "
    else
      (( rc == 1 )) || bad+="$name: pair check rc=$rc ($problem), want none; "
    fi
    [[ $(listing) == "$before" ]] || bad+="$name: a check changed the directory; "
    rc=0; pam_stack_publish_locked "$lock" "$new" 2>"$d.err" || rc=$?
    if (( want == 0 )); then
      (( rc == 2 )) && [[ $(listing) == "$before" ]] && grep -q 'include loop' "$d.err" || bad+="$name: publish rc=$rc, want 2 with nothing written ($(cat "$d.err")); "
    else
      (( rc == 0 )) && [[ -f $lock && ! -L $lock && $(<"$lock") == "$new" ]] || bad+="$name: publish rc=$rc, want it written; "
      rc=0; pam_stack_check "$lock" 2>"$d.err" || rc=$?
      (( rc == 0 )) || bad+="$name: the stack written fails pam_stack_check ($(cat "$d.err")); "
    fi
  }
  reset; one 0 "its bare name" omarchy-lock-face
  reset; one 0 "its absolute path" "$lock"
  reset; one 0 "its path with a leading and a doubled /" "/$d//omarchy-lock-face"
  reset; ln -s omarchy-lock-face "$d/alias"; one 0 "a link to it" alias
  reset; mkdir "$d/sub"; ln -s .. "$d/sub/up"; one 0 "a link to its directory" "$d/sub/up/omarchy-lock-face"
  reset; mv "$lock" "$d/real"; ln -s real "$lock"; one 0 "its own name, a link the write replaces" omarchy-lock-face
  reset; ln "$lock" "$d/old"; one 1 "a hard link to the old stack" old
  reset; mv "$lock" "$d/real"; ln -s real "$lock"; one 1 "the file a link at its name leads to" real
  # The key lane, written when face is set up and the key goes through the
  # daemon, the same way.
  reset
  printf 'face\n' >"$d/lock-face"
  printf 'auth      sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback cue\nauth include system-auth\n' >"$d/sudo"
  printf 'auth required pam_deny.so\n' >"$d/omarchy-lock-fido2"
  printf 'account include omarchy-lock-fido2\n' >"$d/system-local-login"
  before=$(listing)
  rc=0; pam_stack_key_lane_locked "$d/omarchy-lock-fido2" "$d/lock-face" "$d/sudo" "$d/polkit-1" 2>"$d.err" || rc=$?
  (( rc == 2 )) && [[ $(listing) == "$before" ]] && grep -q 'include loop' "$d.err" || bad+="the key lane over a stack that includes it: rc=$rc ($(cat "$d.err")); "
  [[ -z $bad ]] || fail "a stack written in place of one is checked as the stack it will become" "$bad"
)
pass "a lock screen stack is checked as the stack it will become: a stack it would include that includes it back, by any name, is a loop, refused with nothing written"

# Regression (round 12, 8-X-15): the pair check keys the stacks it would
# write by their directory's identity and their name, so any spelling of
# one (a leading //, a doubled /, a link whose target starts with //, a
# linked directory whose target does) reads the stack as the first step
# would leave it; a hard link stays the old file, which the write leaves
# behind.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r12-spell"
  mkdir -p "$d"
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$d/"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  pface='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  bad=""
  pair() {
    local want=$1 name=$2 rc=0 before after
    before=$(cd "$d" && ls -lA --time-style=+%s.%N | md5sum)
    problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "") || rc=$?
    after=$(cd "$d" && ls -lA --time-style=+%s.%N | md5sum)
    (( rc == want )) || bad+="$name: rc=$rc ($problem), want $want; "
    [[ $before == "$after" ]] || bad+="$name: the directory changed; "
  }
  reset() { rm -rf "$d/polkit-1" "$d/alias" "$d/old" "$d/dirlink"; cp "$SHELL_TEST_DIR/pam-stack/sudo" "$d/sudo"; }
  reset; printf 'auth include /%s//sudo\n' "$d" >"$d/polkit-1"; pair 0 "polkit-1 includes sudo by a leading and a doubled /"
  [[ $problem == "$d/polkit-1 "* && $problem == *pam_faceauth* ]] || bad+="the leading // is named as '$problem'; "
  # These hold their face line already, so the include alone stops them.
  reset; printf '%s\nauth substack /%s/sudo\n' "$pface" "$d" >"$d/polkit-1"; pair 0 "polkit-1 substacks sudo by a leading //"
  reset; ln -s "/$d/sudo" "$d/alias"; printf '%s\nauth include alias\n' "$pface" >"$d/polkit-1"; pair 0 "polkit-1 includes a link to sudo whose target starts with //"
  reset; ln -s "/$d" "$d/dirlink"; printf '%s\nauth include %s/dirlink/sudo\n' "$pface" "$d" >"$d/polkit-1"; pair 0 "polkit-1 includes sudo through a linked directory whose target starts with //"
  reset; cp "$SHELL_TEST_DIR/pam-stack/polkit-1" "$d/polkit-1"; printf '%s\nauth include /%s/polkit-1\n' "$face" "$d" >"$d/sudo"; pair 0 "sudo includes polkit-1 by a leading //"
  [[ $problem == "$d/sudo "* && $problem == *'once both stacks are changed'* ]] || bad+="sudo including //polkit-1 is named as '$problem'; "
  reset; ln "$d/sudo" "$d/old"; printf '%s\nauth include /%s//old\n' "$pface" "$d" >"$d/polkit-1"; pair 1 "polkit-1 includes a hard link to the old sudo by a leading //, which the write leaves as it was"
  reset; ln -s "/$d" "$d/dirlink"; ln "$d/sudo" "$d/old"
  e=$(pam_stack_entry "$d/sudo")
  [[ -n $e && $(pam_stack_entry "/$d//sudo") == "$e" && $(pam_stack_entry "$d/dirlink/sudo") == "$e" && $(pam_stack_entry "$d/old") != "$e" ]] || bad+="pam_stack_entry is spelling-free and keeps hard links apart: $e $(pam_stack_entry "/$d//sudo") $(pam_stack_entry "$d/dirlink/sudo") $(pam_stack_entry "$d/old"); "
  [[ -z $bad ]] || fail "the pair check reads a stack it would write by any spelling" "$bad"
)
pass "the pair check reads a stack it would write by any spelling of it, a leading // included, and a hard link as the old file"
# Face setup, then: a polkit-1 that includes sudo, or a sudo that includes
# polkit-1, by a leading //, stops setup with 2 before anything is
# installed or written.
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
for top in "auth include /$pamd//sudo" "auth substack /$pamd/sudo"; do
  rm -rf "$backups"; mkdir -p "$backups"
  rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  printf '#%%PAM-1.0\n%s\naccount include system-auth\n' "$top" >"$pamd/polkit-1"
  before_polkit=$(cat "$pamd/polkit-1")
  rc=0; run_script "$setup" present ok match || rc=$?
  (( rc == 2 )) || fail "face setup stops with 2 when polkit-1 has '$top'" "rc=$rc $(cat "$out")"
  [[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing for '$top'" "$(cat "$calls")"
  [[ $(cat "$pamd/sudo") == 'auth include system-auth' && $(cat "$pamd/polkit-1") == "$before_polkit" && ! -e $pamd/omarchy-lock-face ]] || fail "face setup leaves both stacks as they were ('$top')" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
  grep -qF "$pamd/polkit-1" "$out" && grep -q 'pam_faceauth' "$out" || fail "face setup names polkit-1 and the face line it would find in sudo ('$top')" "$(cat "$out")"
done
cp "$SHELL_TEST_DIR/pam-stack/polkit-1" "$pamd/polkit-1"
printf '%s\nauth include /%s/polkit-1\n' "$r11_face_sudo" "$pamd" >"$pamd/sudo"
rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
(( rc == 2 )) || fail "face setup stops with 2 when sudo includes polkit-1 by a leading //" "rc=$rc $(cat "$out")"
[[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing when sudo includes //polkit-1" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == "$r11_face_sudo"$'\n'"auth include /$pamd/polkit-1" ]] && cmp -s "$pamd/polkit-1" "$SHELL_TEST_DIR/pam-stack/polkit-1" || fail "face setup leaves both stacks as they were (sudo includes //polkit-1)" "$(cat "$pamd/sudo" "$pamd/polkit-1")"
grep -qF "$pamd/sudo" "$out" && grep -q 'once both stacks are changed' "$out" || fail "face setup names sudo, as it would stand (//polkit-1)" "$(cat "$out")"
rm -f "$pamd/polkit-1"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face setup stops before anything is installed or written when sudo and polkit-1 include each other by a leading //"

# Regression (round 12, 11-X-21): with no fingerprint line to go after,
# the face line goes first but below a leading #%PAM-1.0 header, so the
# polkit-1 setup creates (the header, the consent line, the vendor stack)
# renders as it was: a second setup leaves it exactly as created, still
# the copy its marker kept, and removal then deletes it whole, returning
# polkit to the vendor stack. Arch's sudo keeps its header first through
# setup, a second setup and removal. FIDO2's line goes below a leading
# header too, and a face line an older run left above the header goes
# below it.
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
cp "$SHELL_TEST_DIR/pam-stack/sudo" "$pamd/sudo"
r12_sudo=$'#%PAM-1.0\n'"$face_sudo"$'\n'"$(sed 1d "$SHELL_TEST_DIR/pam-stack/sudo")"
keep_pam=1 run_script "$setup" present ok match || fail "setup succeeds over Arch's sudo" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$r12_sudo" ]] || fail "setup puts the consent line below Arch's sudo header" "$(cat "$pamd/sudo")"
[[ $(cat "$pamd/polkit-1") == "$polkit_expected" ]] && /usr/bin/cmp -s "$pamd/polkit-1" "$backups/polkit-1.created-by-faceauth" || fail "setup creates polkit-1 and keeps its copy" "$(cat "$pamd/polkit-1")"
keep_pam=1 run_script "$setup" present ok match || fail "a second setup succeeds" "$(cat "$out")"
[[ $(cat "$pamd/polkit-1") == "$polkit_expected" ]] && /usr/bin/cmp -s "$pamd/polkit-1" "$backups/polkit-1.created-by-faceauth" || fail "a second setup leaves the polkit-1 it created as it was, still its marker's copy" "$(cat "$pamd/polkit-1")"
[[ $(cat "$pamd/sudo") == "$r12_sudo" ]] || fail "a second setup leaves sudo as the first wrote it" "$(cat "$pamd/sudo")"
grep -q 'polkit-1 is already configured' "$out" && grep -q 'sudo is already configured' "$out" || fail "a second setup finds both stacks in place" "$(cat "$out")"
keep_pam=1 run_script "$remove" present ok match || fail "removal after a second setup succeeds" "$(cat "$out")"
[[ ! -e $pamd/polkit-1 && ! -e $backups/polkit-1.created-by-faceauth ]] || fail "removal after a second setup deletes the polkit-1 setup created, whole, so polkit runs the vendor stack" "$(cat "$pamd/polkit-1" 2>&1)"
grep -q 'Removing the polkit override that setup created' "$out" || fail "removal says it deleted the override" "$(cat "$out")"
[[ $(cat "$pamd/sudo") == "$(cat "$SHELL_TEST_DIR/pam-stack/sudo")" ]] || fail "removal restores Arch's sudo as it was" "$(cat "$pamd/sudo")"
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r12-head"
  mkdir -p "$d"
  cp "$test_tmp/system-auth" "$d/system-auth"
  bad=""
  printf '%s\n' "$polkit_expected" >"$d/polkit-1"
  [[ $(pam_stack_render "$d/polkit-1" face "$pam_example_polkit") == "$polkit_expected" ]] || bad+="the created polkit-1 renders changed: $(pam_stack_render "$d/polkit-1" face "$pam_example_polkit"); "
  rc=0; pam_stack_needed "$d/polkit-1" face "$pam_example_polkit" || rc=$?
  (( rc == 1 )) || bad+="the created polkit-1 needs a change; "
  printf '%s\n#%%PAM-1.0\nauth       include      system-auth\n' "$pam_example_polkit" >"$d/older"
  [[ $(pam_stack_render "$d/older" face "$pam_example_polkit") == $'#%PAM-1.0\n'"$pam_example_polkit"$'\nauth       include      system-auth' ]] || bad+="a face line above the header does not go below it: $(pam_stack_render "$d/older" face "$pam_example_polkit"); "
  plain=$'#%PAM-1.0\nauth       include      system-auth\naccount    include      system-auth'
  printf '%s\n' "$plain" >"$d/plain"
  keyed=$(pam_stack_render "$d/plain" fido2 "")
  [[ $keyed == $'#%PAM-1.0\n'"$u2f_polkit"$'\nauth       include      system-auth\naccount    include      system-auth' ]] || bad+="FIDO2's line does not go below the header: $keyed; "
  printf '%s\n' "$keyed" >"$d/plain"
  [[ $(pam_stack_render "$d/plain" fido2 "") == "$keyed" ]] || bad+="FIDO2's line moves on a rerun; "
  [[ $(pam_stack_render "$d/plain" unfido2 "") == "$plain" ]] || bad+="FIDO2's removal does not restore the stack; "
  printf '%s\nauth include system-auth\n' "$u2f_polkit" >"$d/bare"
  [[ $(pam_stack_render "$d/bare" fido2 "") == "$u2f_polkit"$'\nauth include system-auth' ]] || bad+="without a header FIDO2's line still goes first; "
  [[ -z $bad ]] || fail "a line with nothing to go after goes below a leading header" "$bad"
)
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "a second face setup leaves the polkit-1 it created as it was, and removal then deletes it whole; a line with nothing to go after goes below a leading header"

# Regression (round 12, 8-X-15 nit): a lock screen stack whose name holds
# something the write's rename cannot replace (a directory, a link to one,
# a FIFO, a dangling link) is refused by the pair check and the publish
# before anything is written, with the stack named; a link to a regular
# file goes on as before. Face setup with omarchy-lock-face a directory
# stops with 2 before anything is installed or written.
(
  source "$ROOT/install/helpers/pam-stack.sh"
  d="$test_tmp/r12-lockdir"
  mkdir -p "$d"
  writes="$d.writes"
  : >"$writes"
  pam_stack_write() { echo "write $1" >>"$writes"; }
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$SHELL_TEST_DIR/pam-stack/sudo" "$SHELL_TEST_DIR/pam-stack/polkit-1" "$d/"
  face='auth      sufficient pam_faceauth.so socket=/run/faceauth/sock consent'
  pface='auth      [success=done auth_err=die default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  lock_stack=$'#%PAM-1.0\nauth       sufficient                  pam_faceauth.so socket=/run/faceauth/sock timeout=8\nauth       required                    pam_deny.so\naccount    include                     system-local-login'
  bad=""
  for name in omarchy-lock-face omarchy-lock-fido2; do
    for kind in dir dirlink fifo dangling filelink; do
      rm -rf "${d:?}/$name" "$d/target"
      case $kind in
        dir) mkdir "$d/$name" ;;
        dirlink) mkdir "$d/target"; ln -s target "$d/$name" ;;
        fifo) mkfifo "$d/$name" ;;
        dangling) ln -s target "$d/$name" ;;
        filelink) printf 'auth required pam_deny.so\n' >"$d/target"; ln -s target "$d/$name" ;;
      esac
      want=0; [[ $kind == filelink ]] && want=1
      rc=0; problem=$(pam_stack_pair_problem "$d/sudo" face "$face" "$d/polkit-1" face "$pface" "" "$d/$name" "$lock_stack") || rc=$?
      (( rc == want )) || bad+="$name as a $kind: pair rc=$rc ($problem), want $want; "
      (( want == 1 )) || [[ $problem == "$d/$name (it cannot be written: "*"not a regular file"* ]] || bad+="$name as a $kind is named as '$problem'; "
      : >"$writes"
      rc=0; pam_stack_publish_locked "$d/$name" "$lock_stack" 2>"$d.err" || rc=$?
      if (( want == 0 )); then
        (( rc == 2 )) && [[ ! -s $writes ]] && grep -qF "$d/$name" "$d.err" || bad+="$name as a $kind: publish rc=$rc ($(cat "$writes" "$d.err")); "
      else
        (( rc == 0 )) && grep -qx "write $d/$name" "$writes" || bad+="$name as a $kind: publish rc=$rc, want it written; "
      fi
    done
  done
  rm -rf "${d:?}/omarchy-lock-face" "$d/omarchy-lock-fido2" "$d/target"
  [[ -z $bad ]] || fail "a lock screen stack that is not a regular file is refused before anything is written" "$bad"
)
pass "a lock screen stack that is not a regular file, or a link to one, is refused by the pair check and the publish, with nothing written"
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-fido2"
rm -rf "$pamd/omarchy-lock-face"; mkdir "$pamd/omarchy-lock-face"
rc=0; run_script "$setup" present ok match || rc=$?
(( rc == 2 )) || fail "face setup stops with 2 when omarchy-lock-face is a directory" "rc=$rc $(cat "$out")"
[[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing when omarchy-lock-face is a directory" "$(cat "$calls")"
[[ $(cat "$pamd/sudo") == 'auth include system-auth' && ! -e $pamd/polkit-1 && -d $pamd/omarchy-lock-face ]] || fail "face setup writes neither sudo nor polkit-1 (omarchy-lock-face a directory)" "$(ls -A "$pamd")"
grep -qF "$pamd/omarchy-lock-face" "$out" || fail "face setup names omarchy-lock-face" "$(cat "$out")"
rmdir "$pamd/omarchy-lock-face"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face setup stops before anything is installed or written when omarchy-lock-face is a directory"

# Regression (round 12, SX-10 cross-include & 8-X-15 lock removal):
# pam_stack_pair_problem overlays lock-stack targets before post-checking
# sudo and polkit-1, so a sudo or polkit-1 that includes an existing plain
# omarchy-lock-face (or omarchy-lock-fido2) stops face setup with 2 before
# anything is installed, enrolled or written. Face removal also refuses a
# directory at omarchy-lock-face or omarchy-lock-fido2 before changing sudo
# or polkit-1, and cleans up a dangling symlink at omarchy-lock-face.
cp "$SHELL_TEST_DIR/pam-stack/system-local-login" "$SHELL_TEST_DIR/pam-stack/system-login" "$pamd/"
for lock_name in omarchy-lock-face omarchy-lock-fido2; do
  rm -rf "$backups"; mkdir -p "$backups"
  rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  printf 'auth required pam_permit.so\n' >"$pamd/$lock_name"
  printf '%s\nauth include %s\nauth include system-auth\n' "$face_sudo" "$lock_name" >"$pamd/sudo"
  rc=0; keep_pam=1 run_script "$setup" present ok match || rc=$?
  (( rc == 2 )) || fail "face setup stops with 2 when sudo includes existing plain $lock_name" "rc=$rc $(cat "$out")"
  [[ ! -s $calls ]] || fail "face setup installs, enrolls and writes nothing when sudo includes $lock_name" "$(cat "$calls")"
  [[ $(cat "$pamd/sudo") == "$face_sudo"$'\n'"auth include $lock_name"$'\nauth include system-auth' && $(cat "$pamd/$lock_name") == 'auth required pam_permit.so' && ! -e $pamd/polkit-1 ]] || fail "face setup leaves sudo and $lock_name untouched" "$(cat "$pamd/sudo" "$pamd/$lock_name")"
  grep -qF "$pamd/sudo" "$out" && grep -q 'pam_faceauth' "$out" || fail "face setup names sudo and the lock stack's pam_faceauth line ($lock_name)" "$(cat "$out")"
done
for lock_name in omarchy-lock-face omarchy-lock-fido2; do
  rm -rf "$backups"; mkdir -p "$backups"
  rm -rf "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
  printf '%s\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
  mkdir "$pamd/$lock_name"
  rc=0; keep_pam=1 run_script "$remove" present ok match || rc=$?
  (( rc == 1 )) || fail "face removal stops with 1 when $lock_name is a directory" "rc=$rc $(cat "$out")"
  [[ ! -s $calls ]] || fail "face removal writes nothing when $lock_name is a directory" "$(cat "$calls")"
  [[ $(cat "$pamd/sudo") == "$face_sudo"$'\nauth include system-auth' && -d $pamd/$lock_name ]] || fail "face removal leaves sudo and directory $lock_name untouched" "$(cat "$pamd/sudo")"
  grep -qF "$pamd/$lock_name" "$out" || fail "face removal names directory $lock_name" "$(cat "$out")"
  rmdir "$pamd/$lock_name"
done
rm -rf "$backups"; mkdir -p "$backups"
rm -f "$pamd/polkit-1" "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
printf '%s\nauth include system-auth\n' "$face_sudo" >"$pamd/sudo"
ln -s "$pamd/missing-target" "$pamd/omarchy-lock-face"
keep_pam=1 run_script "$remove" present ok match || fail "face removal cleans up a dangling symlink at omarchy-lock-face" "$(cat "$out")"
[[ ! -e $pamd/omarchy-lock-face && ! -L $pamd/omarchy-lock-face ]] || fail "dangling symlink at omarchy-lock-face is removed"
rm -rf "$backups"; mkdir -p "$backups"
printf 'auth include system-auth\n' >"$pamd/sudo"
pass "face setup refuses sudo including a lock stack before side effects; face removal refuses directory lock stacks and removes a dangling lock-face symlink"

# r13-face-start
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  d="$test_tmp/r13"
  mkdir "$d"
  printf 'auth required pam_unix.so\n' >"$d/system-auth"; printf 'auth include system-auth\n' >"$d/polkit-1"
  target=polkit-1
  for (( i = 40; i > 0; i-- )); do
    ln -s "$target" "$d/link$i"
    target=link$i
  done
  [[ -f $d/link1 ]] || fail "the kernel follows all 40 links"
  if reason=$(pam_stack_check_new "$d/polkit-1" 'account include link1' 2>&1); then
    fail "a stack cannot include its own replacement through 40 links"
  fi
  [[ $reason == *"include loop"* ]] || fail "40 links reach the proposed stack" "$reason"
  printf '%s\nauth include link1\n' "$r11_face_sudo" >"$d/sudo"
  reason=$(pam_stack_pair_problem "$d/sudo" face "$r11_face_sudo" "$d/polkit-1" face "$r11_face_polkit" "") ||
    fail "sudo sees the new polkit-1 through all 40 links"
  [[ $reason == *"$d/sudo"* && $reason == *pam_faceauth* ]] || fail "the pair check sees the included face line" "$reason"

  unlock='auth sufficient pam_faceauth.so key-unlock'
  printf '%s\n%s\n' "$unlock" "$u2f_sudo" >"$d/sudo"
  for mode in face fido2 unface unfido2; do
    rc=0
    reason=$(pam_stack_render "$d/sudo" "$mode" "$r11_face_sudo" 2>&1 >/dev/null) || rc=$?
    (( rc == 3 )) && [[ $reason == *key-unlock* ]] || fail "$mode refuses key-unlock in sudo" "rc=$rc $reason"
  done
  pam_stack_key_problem "$d/sudo" | grep -q key-unlock || fail "key policy flags a lock-only line"
  if pam_stack_u2f_extras "$d/sudo" >/dev/null; then fail "key options reject a lock-only line"; fi
  if pam_stack_landed unfido2 "" "$(<"$d/sudo")" "$unlock" "$d/sudo"; then fail "landed rejects a lock-only line"; fi
  printf 'account required pam_unix.so\n' >"$d/system-local-login"
  if reason=$(pam_stack_new_problem "$d/omarchy-lock-fido2" "$pam_stack_key_lane_stack"); then
    fail "the lock lane itself accepts key-unlock" "$reason"
  fi
  if grep -E '^[[:space:]]*[^#]*\bawk[[:space:]]' "$helper" | grep -vE '^[[:space:]]*LC_ALL=C awk '; then
    fail "every PAM awk invocation pins LC_ALL=C"
  fi
)
pass "PAM follows 40 links and keeps key-unlock on the lock screen"

r13_face_refused() {
  local rc=0 before_sudo before_polkit
  before_sudo=$(<"$pamd/sudo")
  before_polkit=$(<"$pamd/polkit-1")
  keep_pam=1 run_script "$1" present ok match || rc=$?
  (( rc == $2 )) && [[ ! -s $calls && $(<"$pamd/sudo") == "$before_sudo" && $(<"$pamd/polkit-1") == "$before_polkit" ]] ||
    fail "face preflight stops before changes ($3)" "rc=$rc $(cat "$out" "$calls")"
  grep -qF "$4" "$out" || fail "face preflight explains $3" "$(cat "$out")"
}
for target in omarchy-lock-face polkit-1; do
  rm -f "$pamd/sudo"
  printf 'auth include system-auth\n' >"$pamd/polkit-1"
  printf '%s\nauth include system-auth\n' "$r11_face_sudo" >"$pamd/$target"
  ln -s "$target" "$pamd/sudo"
  r13_face_refused "$setup" 2 "unchanged sudo points at $target" "$pamd/sudo"
  [[ -L $pamd/sudo ]] || fail "sudo stays a link to $target"
  rm -f "$pamd/sudo" "$pamd/omarchy-lock-face"
done
for service in sudo polkit-1; do
  for lock_name in omarchy-lock-fido2 omarchy-lock-face; do
    # Already configured, so setup's own lines need no change in either.
    printf '%s\nauth include system-auth\n' "$r11_face_sudo" >"$pamd/sudo"
    printf '%s\nauth include system-auth\n' "$r11_face_polkit" >"$pamd/polkit-1"
    printf 'account required pam_unix.so\n' >"$pamd/$lock_name"
    printf 'account include %s\n' "$lock_name" >>"$pamd/$service"
    if [[ $lock_name == omarchy-lock-fido2 ]]; then
      r13_face_refused "$setup" 2 "$service needs the key lane without FIDO2" "no such stack"
    fi
    # Removal would change both, so it names the line it does not know, and
    # with nothing to change there, the lock stack the line needs.
    r13_face_refused "$remove" 1 "$service has an account line it does not know" "account include $lock_name (line 3 "
    sed -i '/pam_faceauth/d' "$pamd/sudo" "$pamd/polkit-1"
    r13_face_refused "$remove" 1 "$service needs $lock_name" "$pamd/$lock_name"
    [[ -f $pamd/$lock_name ]] || fail "face preflight keeps $lock_name"
    rm -f "$pamd/$lock_name"
  done
done
printf 'auth sufficient pam_faceauth.so key-unlock\nauth include system-auth\n' >"$pamd/sudo"
printf 'auth include system-auth\n' >"$pamd/polkit-1"
r13_face_refused "$setup" 2 "key-unlock in sudo" key-unlock
r13_face_refused "$remove" 1 "key-unlock in sudo" key-unlock
pass "face changes refuse redirected service stacks, missing lock dependencies, and key-unlock in sudo"

printf 'auth include system-auth\naccount include %s/polkit-1\n' "$pamd" >"$pamd/sudo"
printf '%s\n' "$polkit_expected" >"$pamd/polkit-1"
cp "$pamd/polkit-1" "$backups/polkit-1.created-by-faceauth"
keep_pam=1 run_script "$remove" present ok match || fail "face removal keeps a required polkit stack" "$(cat "$out")"
[[ ! -e $backups/polkit-1.created-by-faceauth && -f $pamd/polkit-1 ]] || fail "only the marker goes"
! grep -q pam_faceauth "$pamd/sudo" "$pamd/polkit-1" || fail "both services lose face authentication"
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  pam_stack_check "$pamd/sudo" && pam_stack_check "$pamd/polkit-1"
) || fail "both services still resolve"
pass "face removal strips a matching polkit override that sudo still includes"
# r13-face-end

# r14-face-start
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  lane="$pamd/omarchy-lock-fido2"
  marker="$backups/polkit-1.created-by-faceauth"
  for variant in sudo fallback created modified; do
    printf 'auth include system-auth\n' >"$pamd/sudo"
    printf 'auth include system-auth\n' >"$pamd/polkit-1"
    case $variant in
      sudo|fallback)
        service="$pamd/sudo"
        printf '%s\n' "$r11_face_sudo" >"$lane"
        if [[ $variant == fallback ]]; then printf '%s\n' "$fb" >>"$lane"; fi
        printf 'auth include system-auth\n' >>"$lane"
        ;;
      created|modified)
        service="$pamd/polkit-1"
        mkdir -p "$backups"
        printf '%s\n' "$polkit_expected" >"$marker"
        cp "$marker" "$lane"
        if [[ $variant == modified ]]; then printf '# changed since\n' >>"$lane"; fi
        ;;
    esac
    ln -sf omarchy-lock-fido2 "$service"
    keep_pam=1 run_script "$remove" present ok match || fail "face removal handles a linked service ($variant)" "$(cat "$out")"
    [[ ! -e $lane && ! -L $lane && ! -e $marker ]] || fail "the key lane and marker are gone ($variant)"
    if [[ $variant == created ]]; then
      [[ ! -e $service && ! -L $service ]] || fail "the matching polkit override is removed with its link"
      continue
    fi
    [[ -f $service && ! -L $service ]] || fail "the service is a regular file after key lane removal ($variant)"
    ! grep -q pam_faceauth "$service" || fail "the service loses its face lines ($variant)"
    if [[ $variant == fallback ]]; then
      grep -Fq pam_u2f.so "$service" || fail "sudo keeps its security key through pam_u2f"
    fi
    pam_stack_check "$service" || fail "the service still resolves ($variant)"
  done
)
pass "face removal updates linked services before removing the lock screen's key lane"

(
  source <(sed -n '/^strip_face_line() {$/,/^}$/p' "$remove")
  f="$test_tmp/missing-service"
  strip_face_line "$f" || fail "an absent service needs no change"
  ln -s missing-target "$f"
  rc=0
  strip_face_line "$f" 2>"$test_tmp/strip.err" || rc=$?
  (( rc == 1 )) && [[ -L $f && ! -f $f ]] && grep -q 'missing-service is not a regular file' "$test_tmp/strip.err" ||
    fail "a dangling service link stops removal with a diagnostic" "rc=$rc $(cat "$test_tmp/strip.err")"
)
pass "face removal distinguishes an absent service from a dangling link"

combined='auth sufficient pam_faceauth.so socket=/run/faceauth/sock key-fallback key-unlock'
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  plain='auth required pam_unix.so'
  printf '%s\n%s\n' "$combined" "$plain" >"$pamd/sudo"
  printf '%s\n' "$plain" >"$pamd/polkit-1"
  for mode in face fido2 unface unfido2; do
    rc=0
    reason=$(pam_stack_render "$pamd/sudo" "$mode" "$r11_face_sudo" 2>&1 >/dev/null) || rc=$?
    (( rc == 3 )) && [[ $reason == *"lock-screen key-unlock"* ]] ||
      fail "$mode treats both flags as lock-only" "rc=$rc $reason"
  done
  pam_stack_key_problem "$pamd/sudo" | grep -q 'lock-screen key-unlock' || fail "key policy gives key-unlock precedence"
  if pam_stack_u2f_extras "$pamd/sudo" >/dev/null; then fail "a lock-only line supplies no key options"; fi
  for mode in unfido2 unface; do
    if pam_stack_landed "$mode" "" "$(<"$pamd/sudo")" "$plain" "$pamd/sudo"; then
      fail "$mode cannot silently drop the lock-only line"
    fi
  done
  for mode in unfido2 fido2; do
    reason=$(pam_stack_pair_problem "$pamd/sudo" "$mode" "" "$pamd/polkit-1" "$mode" "" "") &&
      [[ $reason == *key-unlock* ]] || fail "pair preflight refuses both flags ($mode)" "$reason"
  done
  lane="$pamd/omarchy-lock-fido2"
  if reason=$(pam_stack_new_problem "$lane" "$pam_stack_key_lane_stack"); then fail "the lock stack accepts key-unlock" "$reason"; fi
  printf '%s\n' "$pam_stack_key_lane_stack" >"$lane"
  pam_stack_check "$lane" || fail "the installed lock stack accepts key-unlock"
)
printf '%s\nauth include system-auth\n' "$combined" >"$pamd/sudo"
printf 'auth include system-auth\n' >"$pamd/polkit-1"
r13_face_refused "$setup" 2 "both key flags in sudo" "lock-screen key-unlock"
r13_face_refused "$remove" 1 "both key flags in sudo" "lock-screen key-unlock"
pass "key-fallback cannot turn a lock-only line into a service key line"
# r14-face-end

# r15-face-start
# Regression (round 14, 14-SC-1 and SX-1, and the rule that replaced a
# refusal for each odd case): an edit changes sudo or polkit-1 only when it
# knows every line and their order. Anything else fails every mode that
# would change the file (status 3), and the landed check, with the line
# named; a file that needs no change is printed as it is whatever it holds.
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  d="$test_tmp/r15"
  mkdir "$d"
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$d/system-auth"
  : >"$d/pam_faceauth.so"; : >"$d/pam_u2f.so"
  bad=""
  stock='auth include system-auth'
  gate='auth [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed'
  print='auth sufficient pam_fprintd.so'
  # NAME|lines above the password (`~` is a new line)|the line named
  while IFS='|' read -r name above named; do
    [[ -n $name ]] || continue
    printf '%s\n' "${above//\~/$'\n'}" "$r11_face_sudo" "$fb" "$stock" >"$d/sudo"
    for mode in face fido2 unface unfido2; do
      # FIDO2 setup only changes the stack when the key line is missing.
      [[ $mode != fido2 ]] || sed -i '/key-fallback/d' "$d/sudo"
      rc=0; why=$(pam_stack_render "$d/sudo" "$mode" "$pam_example_polkit" 2>&1 >/dev/null) || rc=$?
      (( rc == 3 )) && [[ $why == *"$named (line "* ]] || bad+="$name, $mode: rc=$rc '$why'; "
      [[ $mode != fido2 ]] || printf '%s\n' "${above//\~/$'\n'}" "$r11_face_sudo" "$fb" "$stock" >"$d/sudo"
    done
    old=$(<"$d/sudo")
    ! pam_stack_landed unface "" "$old" "${above//\~/$'\n'}"$'\n'"$u2f_sudo"$'\n'"$stock" "$d/sudo" || bad+="$name: landed; "
    # With no face or key line, removal has nothing to change and says nothing.
    printf '%s\n' "${above//\~/$'\n'}" "$stock" >"$d/sudo"
    for mode in unface unfido2; do
      [[ $(pam_stack_render "$d/sudo" "$mode" "" 2>&1) == "$(<"$d/sudo")" ]] || bad+="$name: $mode refuses a stack it leaves alone; "
      pam_stack_landed "$mode" "" "$(<"$d/sudo")" "$(<"$d/sudo")" "$d/sudo" || bad+="$name: $mode landed refuses no change; "
    done
  done <<CASES
a jump|auth [success=1 default=ignore] pam_succeed_if.so quiet user ingroup faceless|user ingroup faceless
a jump over two lines|auth [success=2 default=ignore] pam_unix.so try_first_pass|auth [success=2 default=ignore] pam_unix.so try_first_pass
an include named like the face module|auth include pam_faceauth.so|auth include pam_faceauth.so
a substack named like the key module|auth substack pam_u2f.so|auth substack pam_u2f.so
another module|auth sufficient pam_unix.so try_first_pass likeauth nullok|likeauth nullok
the lid gate with no fingerprint line|$gate|$gate
a line between the gate and what it skips|$gate~auth optional pam_echo.so~$print|$gate
a second fingerprint line|$print~$print|$print
a fingerprint line with options|$print max-tries=3|max-tries=3
an unknown session line|session required pam_limits.so|session required pam_limits.so
CASES
  # Orders and spacing Arch and Omarchy do write take every edit.
  while IFS= read -r stack; do
    [[ -n $stack ]] || continue
    printf '%s\n' "${stack//\~/$'\n'}" >"$d/sudo"
    for mode in face fido2; do
      old=$(<"$d/sudo")
      rc=0; new=$(pam_stack_render "$d/sudo" "$mode" "$r11_face_sudo" 2>"$d/err") || rc=$?
      (( rc == 0 )) && [[ $new != "$old" ]] && pam_stack_landed "$mode" "$r11_face_sudo" "$old" "$new" "$d/sudo" || bad+="$mode refuses '$stack': rc=$rc $(cat "$d/err"); "
      printf '%s\n' "$new" >"$d/taken"
      back=unface; [[ $mode == face ]] || back=unfido2
      [[ $(pam_stack_render "$d/taken" "$back" "" 2>&1) == "$old" ]] || bad+="$back does not undo $mode on '$stack'; "
    done
  done <<CASES
$stock
#%PAM-1.0~auth		include		system-auth~account		include		system-auth~session		include		system-auth~session		optional	pam_systemd.so class=none
#%PAM-1.0~~auth       include      system-auth~account    include      system-auth~password   include      system-auth~session    include      system-auth
$gate~$print~$stock~# a note
#%PAM-1.0~$print~$stock
account include system-auth~$print~$stock
CASES
  [[ -z $bad ]] || fail "an edit changes only a stack it knows whole, and names the line it does not" "$bad"
)
# The two scripts stop before anything runs, with the line on screen.
jump='auth [success=1 default=ignore] pam_succeed_if.so quiet user ingroup faceless'
rm -f "$pamd/omarchy-lock-face" "$pamd/omarchy-lock-fido2"
for service in sudo polkit-1; do
  printf '%s\nauth include system-auth\n' "$r11_face_sudo" >"$pamd/sudo"
  printf '%s\nauth include system-auth\n' "$r11_face_polkit" >"$pamd/polkit-1"
  sed -i "1i $jump" "$pamd/$service"
  r13_face_refused "$remove" 1 "a jump over the face line in $service" "$jump (line 1 "
  # Nothing changed in either file, and it never reads as done.
  grep -q 'Face login is still on:' "$out" || fail "removal says face still signs in ($service)" "$(cat "$out")"
  for file in sudo polkit-1; do
    at=1; [[ $file != "$service" ]] || at=2
    grep -qF "  $pamd/$file line $at: $(sed -n ${at}p "$pamd/$file")" "$out" || fail "removal shows the face line in $file" "$(cat "$out")"
  done
  printf '%s\nauth include system-auth\n' "$jump" >"$pamd/$service"
  r13_face_refused "$setup" 2 "a jump in $service" "$jump (line 1 "
done
printf 'auth include system-auth\n' >"$pamd/sudo"
rm -f "$pamd/polkit-1"
pass "face setup and removal change only stacks whose every line they know, and name the first line they do not"
# r15-face-end

# r16-face-start
# Regression (round 15, 15-SX-1): a face line above the fingerprint line is
# an order neither Arch nor Omarchy writes, so an edit that would change
# the file fails (status 3) with the fingerprint line named, whichever form
# the face line has and with or without the lid gate; one that would change
# nothing says nothing.
(
  source "$omarchy_tree/install/helpers/pam-stack.sh"
  d="$test_tmp/r16"
  mkdir "$d"
  cp "$SHELL_TEST_DIR/pam-stack/system-auth" "$d/system-auth"
  bad=""
  stock='auth include system-auth'
  gate='auth [success=1 default=ignore] pam_exec.so quiet /usr/bin/omarchy-hw-laptop-closed'
  print='auth sufficient pam_fprintd.so'
  jumped='auth [success=done authinfo_unavail=1 default=ignore] pam_faceauth.so socket=/run/faceauth/sock consent'
  for mine in "$r11_face_sudo" "$r11_face_polkit" "$jumped"; do
    for finger in "$print" "$gate"$'\n'"$print"; do
      for key in "" "$fb"; do
        old="$mine${key:+$'\n'$key}"$'\n'"$finger"$'\n'"$stock"
        at=$(( $(wc -l <<<"$old") - 1 ))
        printf '%s\n' "$old" >"$d/sudo"
        for mode in face fido2 unface unfido2; do
          rc=0; why=$(pam_stack_render "$d/sudo" "$mode" "$r11_face_sudo" 2>&1) || rc=$?
          if [[ $mode$key == unfido2 || $mode$key == "fido2$fb" ]] && [[ $mine != "$jumped" ]]; then
            (( rc == 0 )) && [[ $why == "$old" ]] || bad+="$mode does not leave '$old' alone: rc=$rc $why; "
          else
            (( rc == 3 )) && [[ $why == *"$print (line $at "* ]] || bad+="$mode on '$old': rc=$rc $why; "
          fi
        done
        ! pam_stack_landed unface "" "$old" "$finger"$'\n'"$stock" "$d/sudo" || bad+="landed takes '$old'; "
      done
    done
  done
  [[ -z $bad ]] || fail "an edit refuses a face line above the fingerprint line" "$bad"
)
printf '%s\nauth sufficient pam_fprintd.so\nauth include system-auth\n' "$r11_face_sudo" >"$pamd/sudo"
printf 'auth include system-auth\n' >"$pamd/polkit-1"
r13_face_refused "$remove" 1 "a face line above the fingerprint line" 'auth sufficient pam_fprintd.so (line 2 '
r13_face_refused "$setup" 2 "a face line above the fingerprint line" 'auth sufficient pam_fprintd.so (line 2 '
printf 'auth include system-auth\n' >"$pamd/sudo"
rm -f "$pamd/polkit-1"
pass "face setup and removal leave a file with the face line above the fingerprint line as it is, and name the line"
# r16-face-end
