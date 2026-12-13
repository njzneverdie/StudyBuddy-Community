#!/usr/bin/python3
"""Install or remove the current user's StudyBuddy USB receiver."""
import argparse
import contextlib
import fcntl
import hashlib
import json
import os
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

LABEL = "org.studybuddycommunity.StudyBuddy.USBReceiver"
DOMAIN = f"gui/{os.getuid()}"
SOURCE = Path(__file__).resolve().parent
RUNTIME = Path.home() / "Library/Application Support/StudyBuddy/USBReceiver"
PLIST = Path.home() / "Library/LaunchAgents" / f"{LABEL}.plist"
BINARY = RUNTIME / "USBReceiver"
CONFIG = RUNTIME / "config.json"
RECEIPT = RUNTIME / "installed.json"
MANIFEST = SOURCE / "relay-manifest.json"


def swift_sources():
    engine = SOURCE.parents[1] / "StudyBuddy/Engine"
    return [SOURCE / "USBReceiver.swift", engine / "PhoneReaction.swift", engine / "CompanionSnapshot.swift"]


def revision():
    digest = hashlib.sha256()
    for path in [*swift_sources(), SOURCE / "config.json", SOURCE.parent / "Shared/config.json", Path(__file__).resolve()]:
        digest.update(path.name.encode() + bytes(1) + hashlib.sha256(path.read_bytes()).digest())
    return digest.hexdigest()


def binary_sha(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


@contextlib.contextmanager
def runtime_lock():
    fd = os.open(RUNTIME, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def package(contents, release, architectures):
    resources, helpers = contents / "Resources/USBRelay", contents / "Helpers"
    resources.mkdir(parents=True, exist_ok=True)
    helpers.mkdir(parents=True, exist_ok=True)
    architectures = list(dict.fromkeys(architectures.split()))
    if not architectures or any(arch not in ("arm64", "x86_64") for arch in architectures):
        raise ValueError("Unsupported build architecture")
    output = helpers / "StudyBuddyUSBReceiver"
    sdk = subprocess.check_output(["/usr/bin/xcrun", "--sdk", "macosx", "--show-sdk-path"], text=True).strip()
    with tempfile.TemporaryDirectory(dir=os.environ.get("TARGET_TEMP_DIR")) as temp:
        slices = []
        for arch in architectures:
            part = Path(temp) / arch
            subprocess.run(["/usr/bin/xcrun", "--sdk", "macosx", "swiftc", "-O", "-sdk", sdk,
                            "-target", arch + "-apple-macos" + os.environ.get("MACOSX_DEPLOYMENT_TARGET", "14.0"),
                            "-module-cache-path", str(Path(temp) / "module-cache"), *map(str, swift_sources()), "-o", str(part)],check=True)
            slices.append(str(part))
        if len(slices) == 1:
            shutil.copyfile(slices[0], output)
        else:
            subprocess.run(["/usr/bin/lipo", "-create", *slices, "-output", str(output)],check=True)
    output.chmod(0o755)
    identity = os.environ.get("EXPANDED_CODE_SIGN_IDENTITY") or "-"
    subprocess.run(["/usr/bin/codesign", "--force", "--sign", identity, "--identifier", LABEL, str(output)],check=True)
    for source, name in ((Path(__file__).resolve(), "install.py"), (SOURCE / "config.json", "config.json"),
                         (SOURCE.parent / "Shared/config.json", "phone-config.json")):
        shutil.copyfile(source, resources / name)
    manifest = dict(release=release, revision=revision(), binarySHA256=binary_sha(output))
    (resources / "relay-manifest.json").write_text(json.dumps(manifest))


def bundled():
    manifest = json.loads(MANIFEST.read_bytes())
    binary = SOURCE.parent.parent / "Helpers/StudyBuddyUSBReceiver"
    if binary_sha(binary) != manifest["binarySHA256"]:
        raise ValueError("The bundled USB receiver does not match its build manifest.")
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(binary)],check=True,capture_output=True)
    return binary, manifest


def existing_pair():
    props = plistlib.loads(PLIST.read_bytes())
    args = props.get("ProgramArguments")
    if (props.get("Label") != LABEL or not isinstance(args,list) or len(args) != 4
            or args[0] != str(BINARY) or args[3] != str(CONFIG)):
        raise ValueError("Existing pairing definition is incompatible; no change was made.")
    return args[1], args[2]


def revoke_previous_nearby_pair(device, destination):
    # A live desktop process may still hold the previous device ID. Remove its on-disk
    # Bluetooth consent before detaching this receiver so its next tick stops advertising.
    if not PLIST.is_file():
        return
    old_device, old_target = existing_pair()
    if (old_device, old_target) == (device, destination):
        return
    folder = Path(old_target).parent
    if folder.is_symlink() or not folder.is_dir() or folder.stat().st_uid != os.getuid() or stat.S_IMODE(folder.stat().st_mode) != 0o700:
        return
    pair = folder / "StudyBuddy.nearby-pair.json"
    try:
        st = pair.lstat()
    except FileNotFoundError:
        return
    if stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and stat.S_IMODE(st.st_mode) == 0o600:
        config = json.loads(pair.read_bytes())
        if config.get("device") == old_device:
            pair.unlink()


def upgrade():
    if not PLIST.is_file() or not RUNTIME.is_dir() or not loaded():
        print("No active USB pairing to upgrade.")
        return
    with runtime_lock():
        device, destination = existing_pair()
        install(device, destination)


def status():
    if not RECEIPT.is_file():
        print("Legacy or missing USB receiver. Upgrade the existing pairing.")
        return
    saved = json.loads(RECEIPT.read_bytes())
    intact = BINARY.is_file() and binary_sha(BINARY) == saved["binarySHA256"]
    expected = json.loads(MANIFEST.read_bytes())["revision"] if MANIFEST.is_file() else revision()
    print("USB receiver", saved["release"], "revision", saved["revision"][:12],
          "matches package" if intact and expected == saved["revision"] else "update required")



def loaded():
    return subprocess.run(["/bin/launchctl", "print", f"{DOMAIN}/{LABEL}"],
                          stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0


def bootout():
    if loaded():
        subprocess.run(["/bin/launchctl", "bootout", f"{DOMAIN}/{LABEL}"], check=True)


def atomic_write(path, contents):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as f:
        temporary = Path(f.name)
        try:
            f.write(contents)
            f.flush()
            os.fsync(f.fileno())
            os.replace(temporary, path)
        finally:
            temporary.unlink(missing_ok=True)


def install(device, destination):
    if not re.fullmatch(r"[a-fA-F0-9]{8}-[a-fA-F0-9]{16}|[a-fA-F0-9]{40}", device):
        raise ValueError("Expected an iPhone hardware UDID from devicectl.")
    config = json.loads((SOURCE / "config.json").read_bytes())
    phone_path = SOURCE / "phone-config.json" if MANIFEST.is_file() else SOURCE.parent / "Shared/config.json"
    phone = json.loads(phone_path.read_bytes())
    subfolder = phone["usbExportDirectory"]
    if not subfolder or Path(subfolder).name != subfolder or subfolder in (".", ".."):
        raise ValueError("Invalid phone export directory.")
    config["scene"]["filename"] = phone["snapshotFilename"]
    config["scene"]["maximumBytes"] = phone["maximumSnapshotBytes"]
    config["remoteDirectory"] = "Library/Application Support/" + subfolder
    config["reactionFilename"] = phone["reactionFilename"]
    target = Path(destination).expanduser()
    if not target.is_absolute() or target.name != config["reactionFilename"]:
        raise ValueError(f'Use an absolute destination ending in {config["reactionFilename"]}.')
    folder = target.parent
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    if folder.is_symlink() or folder.stat().st_uid != os.getuid() or stat.S_IMODE(folder.stat().st_mode) != 0o700:
        raise ValueError("Choose a dedicated output directory owned by you with mode 0700.")
    if target.is_symlink() or (target.exists() and (not target.is_file() or target.stat().st_uid != os.getuid()
                                                   or stat.S_IMODE(target.stat().st_mode) != 0o600)):
        raise ValueError("Existing output must be a private regular file owned by you.")

    RUNTIME.mkdir(mode=0o700, parents=True, exist_ok=True)
    PLIST.parent.mkdir(parents=True, exist_ok=True)
    packaged, expected = bundled() if MANIFEST.is_file() else (None, dict(release="source", revision=revision()))
    previous = json.loads(RECEIPT.read_bytes()) if RECEIPT.is_file() else {}
    up_to_date = (BINARY.is_file() and previous.get("revision") == expected["revision"]
                  and previous.get("binarySHA256") == binary_sha(BINARY)
                  and (not packaged or expected["binarySHA256"] == previous["binarySHA256"]))
    if not up_to_date:
        with tempfile.TemporaryDirectory(dir=RUNTIME) as work:
            executable = Path(work) / BINARY.name
            if packaged:
                shutil.copyfile(packaged, executable)
            else:
                subprocess.run(["/usr/bin/xcrun", "swiftc", "-O", *map(str, swift_sources()), "-o", str(executable)], check=True)
            executable.chmod(0o700)
            os.replace(executable, BINARY)
    generated = json.dumps(config).encode()
    if not CONFIG.is_file() or CONFIG.read_bytes() != generated:
        atomic_write(CONFIG, generated)
    definition = plistlib.dumps({
        "Label": LABEL, "ProgramArguments": [str(BINARY), device, str(target), str(CONFIG)],
        "StartInterval": config["pollSeconds"], "RunAtLoad": True, "ProcessType": "Background",
        "WatchPaths": [str(folder / config["scene"][key]) for key in ("filename", "consentFilename")]
                      + [str(folder / "StudyBuddy.nearby-pair.json")],
        "ThrottleInterval": config["watchThrottleSeconds"],
    })
    before = PLIST.read_bytes() if PLIST.exists() else None
    if before is not None:
        revoke_previous_nearby_pair(device, str(target))
    if before != definition or not loaded():
        bootout()
        atomic_write(PLIST, definition)
        try:
            subprocess.run(["/bin/launchctl", "bootstrap", DOMAIN, str(PLIST)], check=True)
        except subprocess.CalledProcessError:
            if before is None:
                PLIST.unlink(missing_ok=True)
            else:
                atomic_write(PLIST, before)
                subprocess.run(["/bin/launchctl", "bootstrap", DOMAIN, str(PLIST)], check=False)
            raise
    expected["binarySHA256"] = binary_sha(BINARY)
    if previous != expected:
        atomic_write(RECEIPT, json.dumps(expected).encode())
    print("Paired USB receiver ready:", expected["release"], "revision", expected["revision"][:12])


def uninstall():
    revoke_previous_nearby_pair(None, None)
    bootout()
    for path in (PLIST, CONFIG, BINARY, RECEIPT):
        path.unlink(missing_ok=True)
    if RUNTIME.is_dir() and not any(RUNTIME.iterdir()):
        RUNTIME.rmdir()
    print("Removed the USB receiver. The last received reaction is retained.")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    setup = actions.add_parser("install")
    setup.add_argument("--device", required=True)
    setup.add_argument("--destination", required=True)
    actions.add_parser("uninstall")
    actions.add_parser("upgrade")
    actions.add_parser("status")
    build = actions.add_parser("package")
    build.add_argument("--contents", type=Path, required=True)
    build.add_argument("--release", required=True)
    build.add_argument("--architectures", required=True)
    args = parser.parse_args()
    try:
        if args.action == "install":
            RUNTIME.mkdir(mode=0o700, parents=True, exist_ok=True)
            with runtime_lock():
                install(args.device, args.destination)
        elif args.action == "package":
            os.umask(0o022)
            package(args.contents, args.release, args.architectures)
        elif args.action == "upgrade":
            upgrade()
        elif args.action == "status":
            status()
        else:
            uninstall()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
