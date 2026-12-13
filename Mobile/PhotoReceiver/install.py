#!/usr/bin/python3
"""Install or remove the current user's StudyBuddy photo receiver."""
import argparse
import json
import os
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

sys.dont_write_bytecode = True
import receiver

LABEL = "org.studybuddycommunity.StudyBuddy.PhotoReceiver"
DOMAIN = f"gui/{os.getuid()}"
SOURCE = Path(__file__).resolve().parent
RUNTIME = Path.home() / "Library/Application Support/StudyBuddy/PhotoReceiver"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
OUTPUT = Path.home() / "Pictures/StudyBuddy"


def loaded():
    return subprocess.run(["/bin/launchctl", "print", f"{DOMAIN}/{LABEL}"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def bootout():
    if loaded():
        subprocess.run(["/bin/launchctl", "bootout", f"{DOMAIN}/{LABEL}"], check=True)


def atomic_write(path, data):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as file:
        temp = Path(file.name)
        try:
            file.write(data)
            file.flush()
            os.fsync(file.fileno())
            os.replace(temp, path)
        finally:
            temp.unlink(missing_ok=True)


def build_settings():
    config = json.loads((SOURCE / "config.json").read_bytes())
    rules = json.loads((SOURCE.parent / "Shared/config.json").read_bytes())["photoTransfer"]
    name = rules["directory"]
    if not name or Path(name).name != name or name in (".", ".."):
        raise ValueError("Invalid StudyBuddy photo outbox directory.")
    config.update(remoteRoot="Library/Application Support/" + name,
                  maximumPendingPhotos=rules["maximumPendingPhotos"],
                  maximumPendingBytes=rules["maximumPendingBytes"],
                  consentLeaseSeconds=rules["consentLeaseSeconds"])
    return config


def install(device):
    if not re.fullmatch(r"[a-fA-F0-9]{8}-[a-fA-F0-9]{16}|[a-fA-F0-9]{40}", device):
        raise ValueError("Use the physical iPhone hardware UDID shown by devicectl.")
    config = build_settings()
    receiver.checked_folder(RUNTIME)
    receiver.checked_folder(OUTPUT, private=False)
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    atomic_write(RUNTIME / "receiver.py", (SOURCE / "receiver.py").read_bytes())
    atomic_write(RUNTIME / "config.json", json.dumps(config).encode())
    definition = plistlib.dumps({
        "Label": LABEL, "ProgramArguments": ["/usr/bin/python3", "-B", str(RUNTIME / "receiver.py"),
                                             device, str(RUNTIME / "history"), str(OUTPUT)],
        "StartInterval": config["pollSeconds"], "RunAtLoad": True, "ProcessType": "Background",
    })
    previous = PLIST.read_bytes() if PLIST.exists() else None
    if previous != definition or not loaded():
        bootout()
        atomic_write(PLIST, definition)
        try:
            subprocess.run(["/bin/launchctl", "bootstrap", DOMAIN, str(PLIST)], check=True)
        except subprocess.CalledProcessError:
            if previous is None:
                PLIST.unlink(missing_ok=True)
            else:
                atomic_write(PLIST, previous)
                subprocess.run(["/bin/launchctl", "bootstrap", DOMAIN, str(PLIST)], check=False)
            raise
    print(f"Installed {LABEL}. Photos are saved to {OUTPUT}.")


def uninstall():
    bootout()
    for file in (PLIST, RUNTIME / "receiver.py", RUNTIME / "config.json"):
        file.unlink(missing_ok=True)
    print("Photo receiver removed. Your photos and local receipt history are retained.")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="action", required=True)
    sub.add_parser("install").add_argument("--device", required=True)
    sub.add_parser("uninstall")
    args = parser.parse_args()
    try:
        if args.action == "install":
            install(args.device)
        else:
            uninstall()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
