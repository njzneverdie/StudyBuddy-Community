#!/usr/bin/env python3
"""Read-only checks for the paired phone, its two containers, and the widget's last read."""

import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


def main():
    home = Path.home()
    launch_agent = home / 'Library/LaunchAgents/org.studybuddycommunity.StudyBuddy.USBReceiver.plist'
    args = plistlib.loads(launch_agent.read_bytes())['ProgramArguments']
    device, folder = args[1], Path(args[2]).parent
    settings = json.loads(Path(args[3]).read_bytes())
    scene = settings['scene']
    consent = json.loads((folder / scene['consentFilename']).read_bytes())
    if not consent['enabled'] or consent['device'].lower() != device.lower():
        sys.exit('This phone has no active scene-sharing permission.')
    expected = json.loads((folder / scene['filename']).read_bytes())
    with tempfile.TemporaryDirectory() as work:
        def run(arguments):
            return subprocess.run(['/usr/bin/xcrun', 'devicectl', *arguments, '--timeout', str(settings['commandTimeoutSeconds'])],
                                  capture_output=True).returncode == 0

        apps = Path(work) / 'apps'
        if not run(['device', 'info', 'apps', '--device', device, '--bundle-id', settings['bundleIdentifier'], '--json-output', str(apps)]):
            sys.exit('Could not read the paired iPhone application metadata.')
        installed = next((app for app in json.loads(apps.read_bytes())['result']['apps']
                          if app.get('bundleIdentifier') == settings['bundleIdentifier']), {})
        print('Phone build:', installed.get('version', 'unknown'), installed.get('bundleVersion', 'unknown'))
        for label, bundle, leaf in [('Phone', settings['bundleIdentifier'], scene['filename']),
                                    ('Widget', scene['widgetBundleIdentifier'], scene['filename']),
                                    ('Widget timeline receipt', scene['widgetBundleIdentifier'], 'StudyBuddy.snapshot-receipt.json')]:
            out = Path(work) / 'record'
            out.unlink(missing_ok=True)
            copied = run(['device', 'copy', 'from', '--device', device, '--domain-type', 'appDataContainer',
                          '--domain-identifier', bundle, '--source', 'Library/' + leaf, '--destination', str(out)])
            actual = json.loads(out.read_bytes()) if copied and out.is_file() else {}
            wanted = {'updatedAt': expected['updatedAt']} if label.endswith('receipt') else expected
            matches = actual == wanted
            print(label + ':', 'matches Mac' if matches else 'no matching record yet')
            if not matches:
                return 1
    return 0


if __name__ == '__main__':
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, IndexError):
        sys.exit('The private pairing settings or snapshot could not be read.')
