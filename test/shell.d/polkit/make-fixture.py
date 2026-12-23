"""Builds an offscreen Quickshell config from PolkitAgent.qml's own PAM reading.

It keeps pamConfDir, readPamStack, refreshPamConfig and pamIncludeReader,
unchanged but for pamConfDir, which points at a scratch directory, and
PolkitModel.js, copied unchanged. The scenario (polkit-test.sh) drives the
real code against stacks it rewrites between requests.
"""
import re
import shutil
import sys
from pathlib import Path

root, out, confdir, scenario_path = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], Path(sys.argv[4])
agent = (root / "shell/plugins/polkit/PolkitAgent.qml").read_text(encoding="utf-8")


def grab(pattern):
    """Return the part of PolkitAgent.qml PATTERN matches, or stop when it has none."""
    match = re.search(pattern, agent, re.DOTALL)
    if match is None:
        sys.exit(f"PolkitAgent.qml has no match for {pattern}")
    return match.group(0)


confdir_prop = grab(r'  readonly property string pamConfDir: "/etc/pam\.d"\n')
read_fn = grab(r"  function readPamStack\(path\) \{.*?\n  \}\n")
refresh_fn = grab(r"  function refreshPamConfig\(\) \{.*?\n  \}\n")
reader = grab(r"  FileView \{\n    id: pamIncludeReader\n.*?\n  \}\n")
body = confdir_prop.replace('"/etc/pam.d"', f'"{confdir}"') + read_fn + refresh_fn + reader
if "/etc/pam.d" in body:
    sys.exit("the fixture still reads the real /etc/pam.d")
out.mkdir(parents=True, exist_ok=True)
shutil.copy(root / "shell/plugins/polkit/PolkitModel.js", out / "PolkitModel.js")
scenario = scenario_path.read_text(encoding="utf-8").replace("@CONFDIR@", confdir)
head = """import QtQuick
import Quickshell
import Quickshell.Io
import "PolkitModel.js" as PolkitModel

ShellRoot {
  id: root
  property bool faceConfigured: false
  property bool fingerprintConfigured: false
"""
(out / "shell.qml").write_text(head + body + scenario + "}\n", encoding="utf-8")
