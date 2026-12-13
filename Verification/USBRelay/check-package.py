#!/usr/bin/env python3
"""Verify a signed Release app's paired-device helper without accessing an iPhone."""
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile
from unittest.mock import patch


def load(script):
    spec = importlib.util.spec_from_file_location("relay_verifier", script)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


app = Path(sys.argv[1]).resolve()
resources = app / "Contents/Resources/USBRelay"
manifest = json.loads((resources / "relay-manifest.json").read_text())
info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
assert manifest["release"] == f'{info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]})'
subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "--deep", str(app)],check=True)
helper = load(resources / "install.py")
real_run = subprocess.run
with tempfile.TemporaryDirectory() as temp:
    test = Path(temp)
    relay = test / 'receiver'
    relay.mkdir(mode=0o700)
    fixture = test / 'output'
    fixture.mkdir(mode=0o700)
    target = fixture / "StudyBuddy.mood.json"
    consent = fixture / "StudyBuddy.scene-consent.json"
    consent.write_text('{"fixture":true}')
    changes = dict(RUNTIME=relay, PLIST=test / 'job.plist', BINARY=relay / 'USBReceiver',
                   CONFIG=relay / 'config.json', RECEIPT=relay / 'installed.json',
                   loaded=lambda: True, bootout=lambda:None)
    for name, value in changes.items():
        setattr(helper, name, value)
    helper.upgrade()
    assert not helper.BINARY.exists()
    helper.PLIST.write_bytes(plistlib.dumps({"Label": helper.LABEL, "ProgramArguments":
        [str(helper.BINARY), '12345678-1234567812345678', str(target), str(helper.CONFIG)]}))
    calls = []
    def command(args, **kwargs):
        if args[0] == '/bin/launchctl':
            calls.append(args[1]); return subprocess.CompletedProcess(args, 0)
        return real_run(args, **kwargs)
    with patch.object(helper.subprocess, "run", side_effect=command):
        helper.upgrade()
        once = helper.BINARY.stat()
        definition = helper.PLIST.read_bytes()
        helper.upgrade()
        twice = helper.BINARY.stat()
    assert calls == ['bootstrap']
    assert once.st_ino == twice.st_ino and once.st_mtime_ns == twice.st_mtime_ns
    assert helper.PLIST.read_bytes() == definition and consent.read_text() == '{"fixture":true}'
    assert hashlib.sha256(helper.BINARY.read_bytes()).hexdigest() == manifest['binarySHA256']
    assert json.loads(helper.RECEIPT.read_bytes()) == manifest
print("Verified release signature, helper identity, retained single pairing and repeatable upgrade.")
