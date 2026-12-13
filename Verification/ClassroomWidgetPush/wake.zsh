#!/bin/zsh
set -eu
cd "${0:A:h}/../.."
work=$(mktemp -d "${TMPDIR:-/tmp}/StudyBuddyWake.XXXXXX")
server=
trap '[[ -z "$server" ]] || kill "$server" 2>/dev/null || true; rm -rf "$work"' EXIT
mkdir -p "$work/Test.app/Contents/MacOS"
cat > "$work/Test.app/Contents/Info.plist" <<'PLIST'
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>local.studybuddy.verification.wake</string><key>CFBundleExecutable</key><string>Check</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
xcrun swiftc -parse-as-library Mobile/Widget/ClassroomWidgetWake.swift Verification/ClassroomWidgetPush/WakeChecks.swift -o "$work/Test.app/Contents/MacOS/Check"
codesign --force --sign - "$work/Test.app" >/dev/null 2>&1
python3 - "$work/port" <<'PY' &
from http.server import BaseHTTPRequestHandler,ThreadingHTTPServer
from pathlib import Path
import sys,time
class Receiver(BaseHTTPRequestHandler):
    def log_message(self,*args): pass
    def do_GET(self):
        assert self.path == '/widget-wake.txt'
        assert not any(key.lower().startswith(('x-studybuddy','authorization','cookie')) for key in self.headers)
        time.sleep(.1)
        self.send_response(200); self.send_header('Content-Length','1'); self.end_headers(); self.wfile.write(b'1')
with ThreadingHTTPServer(('127.0.0.1',0),Receiver) as server:
    Path(sys.argv[1]).write_text(str(server.server_port))
    server.serve_forever()
PY
server=$!
for _ in {1..50}; do [[ ! -s "$work/port" ]] || break; sleep .1; done
resource="http://127.0.0.1:$(cat "$work/port")/widget-wake.txt"
check="$work/Test.app/Contents/MacOS/Check"
"$check" "$resource" "$@"
if [[ "${1:-}" == --background ]]; then
  identifier="StudyBuddy.isolated.$(uuidgen)"
  "$check" "$resource" --issue "$identifier"
  "$check" "$resource" --reattach "$identifier"
fi
