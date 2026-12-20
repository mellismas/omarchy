# Builds an offscreen Quickshell config from Enrol.qml's own logic: every
# property, function, process, socket and timer above its PanelWindow,
# unchanged but for the daemon's socket and CLI (pointed at scratch ones),
# the i18n lookups and Style sizes (constants), and the Cancel button's and
# Escape key's handlers, lifted from the window into functions the scenario
# below calls. The scenario drives the real code against a socket nobody
# listens on, or a scratch SocketServer standing in for the daemon.
import re
import sys

qml_path, out_path, sock, cli, mode = sys.argv[1:6]
src = open(qml_path, encoding="utf-8").read()
start = src.index("\nFaceAuthOverlay {\n") + 1
end = src.index("\n  PanelWindow {\n")
body = src[start:end]
escape = re.search(r"event\.key === Qt\.Key_Escape\) \{ (.*?); event\.accepted = true \}", src).group(1)
cancel = re.search(r'text: Commons\.I18n\.t\("common\.cancel"\)[\s\S]*?onClicked: (.*)\n', src).group(1)
body = body.replace("FaceAuthOverlay {", "ShellRoot {", 1)
body = re.sub(r'Commons\.I18n\.t\("([^"]*)"\)', r'"\1"', body)
body = re.sub(r"Style\.space\((\d+)\)", r"\1", body)
assert body.count('"/run/faceauth/sock"') == 1 and body.count('"/usr/bin/faceauth"') == 1
body = body.replace('"/run/faceauth/sock"', '"%s"' % sock).replace('"/usr/bin/faceauth"', '"%s"' % cli)
assert "/run/faceauth" not in body and "/usr/bin/faceauth" not in body
scenario = open(sys.argv[6], encoding="utf-8").read().replace("@MODE@", mode).replace("@SOCK@", sock)
head = "import QtQuick\nimport Quickshell\nimport Quickshell.Io\n\n"
out = head + body + "\n  function pressEscape() { %s }\n  function pressCancel() { %s }\n" % (escape, cancel) + scenario + "}\n"
open(out_path, "w", encoding="utf-8").write(out)
