# Builds an offscreen Quickshell config from PolkitAgent.qml's own PAM
# reading: pamConfDir, readPamStack, refreshPamConfig and pamIncludeReader,
# unchanged but for pamConfDir, which points at a scratch directory, and
# PolkitModel.js, copied unchanged. The scenario below (polkit-test.sh)
# drives the real code against stacks it rewrites between requests.
import os
import re
import shutil
import sys

root, out_dir, confdir, scenario_path = sys.argv[1:5]
agent = open(os.path.join(root, "shell/plugins/polkit/PolkitAgent.qml"), encoding="utf-8").read()


def grab(pattern):
    m = re.search(pattern, agent, re.S)
    assert m, pattern
    return m.group(0)


confdir_prop = grab(r'  readonly property string pamConfDir: "/etc/pam\.d"\n')
read_fn = grab(r"  function readPamStack\(path\) \{.*?\n  \}\n")
refresh_fn = grab(r"  function refreshPamConfig\(\) \{.*?\n  \}\n")
reader = grab(r"  FileView \{\n    id: pamIncludeReader\n.*?\n  \}\n")
body = confdir_prop.replace('"/etc/pam.d"', '"%s"' % confdir) + read_fn + refresh_fn + reader
assert "/etc/pam.d" not in body
os.makedirs(out_dir, exist_ok=True)
shutil.copy(os.path.join(root, "shell/plugins/polkit/PolkitModel.js"), os.path.join(out_dir, "PolkitModel.js"))
scenario = open(scenario_path, encoding="utf-8").read().replace("@CONFDIR@", confdir)
qml = """import QtQuick
import Quickshell
import Quickshell.Io
import "PolkitModel.js" as PolkitModel

ShellRoot {
  id: root
  property bool faceConfigured: false
  property bool fingerprintConfigured: false
%s%s}
""" % (body, scenario)
open(os.path.join(out_dir, "shell.qml"), "w", encoding="utf-8").write(qml)
