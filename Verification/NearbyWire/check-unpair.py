#!/usr/bin/env python3
"""A replaced or removed USB pairing must also invalidate its previous Bluetooth key."""
import importlib.util
import json
import os
from pathlib import Path
import plistlib
import tempfile

source = Path(__file__).resolve().parents[2] / "Mobile/USB/install.py"
spec = importlib.util.spec_from_file_location("nearby_fixture_installer", source)
installer = importlib.util.module_from_spec(spec)
spec.loader.exec_module(installer)

os.umask(0o077)
with tempfile.TemporaryDirectory() as path:
    folder = Path(path)
    installer.PLIST = folder / "receiver.plist"
    installer.BINARY = folder / "receiver"
    installer.CONFIG = folder / "config"
    target = folder / "StudyBuddy.mood.json"
    installer.PLIST.write_bytes(plistlib.dumps(dict(Label=installer.LABEL, ProgramArguments=[
        str(installer.BINARY), "fixture", str(target), str(installer.CONFIG)])))
    pair = folder / "StudyBuddy.nearby-pair.json"
    pair.write_text(json.dumps(dict(device="fixture", key="fixture")))
    installer.revoke_previous_nearby_pair("fixture", str(target))
    assert pair.exists()
    installer.revoke_previous_nearby_pair("replacement", str(target))
    assert not pair.exists()
    pair.write_text(json.dumps(dict(device="fixture", key="fixture")))
    installer.revoke_previous_nearby_pair(None, None)
    assert not pair.exists()
    pair.write_text(json.dumps(dict(device="other", key="fixture")))
    installer.revoke_previous_nearby_pair(None, None)
    assert pair.exists()
print("Nearby receiver replacement and uninstall: 4 checks passed.")
