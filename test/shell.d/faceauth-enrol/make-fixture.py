"""Builds an offscreen Quickshell config from Enrol.qml's own logic.

Every property, function, process, socket and timer above its PanelWindow is
kept, unchanged but for the daemon's socket and CLI (pointed at scratch ones),
the i18n lookups and Style sizes (constants), and the Cancel button's and
Escape key's handlers, lifted from the window into functions the scenario
calls. The scenario drives the real code against a socket nobody listens on,
or a scratch SocketServer standing in for the daemon.
"""
import re
import sys
from pathlib import Path


def lift(pattern, src):
    """Return PATTERN's first group in SRC, or stop when Enrol.qml no longer has it."""
    match = re.search(pattern, src)
    if match is None:
        sys.exit(f"Enrol.qml has no match for {pattern}")
    return match.group(1)


qml_path, out_path, sock, cli, mode = sys.argv[1:6]
source = Path(qml_path).read_text(encoding="utf-8")
start = source.index("\nFaceAuthOverlay {\n") + 1
end = source.index("\n  PanelWindow {\n")
body = source[start:end]
escape = lift(r"event\.key === Qt\.Key_Escape\) \{ (.*?); event\.accepted = true \}", source)
cancel = lift(r'text: Commons\.I18n\.t\("common\.cancel"\)[\s\S]*?onClicked: (.*)\n', source)
body = body.replace("FaceAuthOverlay {", "ShellRoot {", 1)
body = re.sub(r'Commons\.I18n\.t\("([^"]*)"\)', r'"\1"', body)
body = re.sub(r"Style\.space\((\d+)\)", r"\1", body)
if body.count('"/run/faceauth/sock"') != 1 or body.count('"/usr/bin/faceauth"') != 1:
    sys.exit("Enrol.qml does not name the daemon's socket and CLI once each")
body = body.replace('"/run/faceauth/sock"', f'"{sock}"').replace('"/usr/bin/faceauth"', f'"{cli}"')
if "/run/faceauth" in body or "/usr/bin/faceauth" in body:
    sys.exit("the fixture still names the real daemon")
scenario = Path(sys.argv[6]).read_text(encoding="utf-8").replace("@MODE@", mode).replace("@SOCK@", sock)
head = "import QtQuick\nimport Quickshell\nimport Quickshell.Io\n\n"
handlers = f"\n  function pressEscape() {{ {escape} }}\n  function pressCancel() {{ {cancel} }}\n"
Path(out_path).write_text(head + body + handlers + scenario + "}\n", encoding="utf-8")
