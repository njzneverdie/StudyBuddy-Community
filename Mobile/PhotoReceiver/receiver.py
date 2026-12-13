#!/usr/bin/python3
"""Archive only the photos an opted-in StudyBuddy iPhone has explicitly queued."""
import contextlib
import fcntl
import hashlib
import json
import os
import re
import shutil
import sqlite3
import stat
import subprocess
import sys
import time
from dataclasses import dataclass
from pathlib import Path


@dataclass(frozen=True)
class Photo:
    id: str
    filename: str
    size: int
    sha256: str


@dataclass(frozen=True)
class Manifest:
    session: str
    items: dict
    valid_until: float

    def active(self, config, now=None):
        now = time.time() if now is None else now
        # A small clock lead only affects the upper bound, never grace after expiry.
        upper = now + config["consentLeaseSeconds"] + config["leaseClockLeadSeconds"]
        return type(self.valid_until) in (int, float) and now < self.valid_until <= upper

    def transfer_timeout(self, maximum, config):
        now = time.time()
        return min(maximum, int(self.valid_until - now)) if self.active(config, now) else 0


def uuid_string(value):
    return isinstance(value, str) and re.fullmatch(
        r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", value) is not None


def safe_filename(name):
    return (isinstance(name, str) and 0 < len(name.encode("utf-8")) <= 255
            and not name.startswith(".") and not any(ord(ch) < 32 or ch in "/\\:\x7f" for ch in name)
            and bool(Path(name).stem) and bool(Path(name).suffix))


def parse_manifest(data, config):
    if not isinstance(data, dict) or type(data.get("version")) is not int or data["version"] != 1:
        return None
    if not uuid_string(data.get("session")) or not isinstance(data.get("items"), list):
        return None
    photos = {}
    manifest = Manifest(data["session"], photos, data.get("validUntil"))
    if not manifest.active(config):
        return None
    for row in data["items"]:
        if not isinstance(row, dict):
            continue
        identifier = row.get("id")
        if not uuid_string(identifier) or not safe_filename(row.get("filename")):
            continue
        if type(row.get("size")) is not int or not 0 < row["size"] < 2**63:
            continue
        digest = row.get("sha256")
        if not isinstance(digest, str) or not re.fullmatch("[0-9a-f]{64}", digest):
            continue
        item = Photo(identifier, row["filename"], row["size"], digest)
        key = identifier.lower()
        if key in photos and photos[key] != item:
            return None
        photos[key] = item
    return manifest


def checked_folder(path, private=True):
    path.mkdir(parents=True, exist_ok=True, mode=0o700)
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.getuid()
            or info.st_mode & (0o077 if private else 0o022)):
        raise PermissionError("Destination must be a user-owned, non-shared-write directory.")


def matches_file(path, photo, chunk_size):
    try:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_size != photo.size:
            return False
        digest = hashlib.sha256()
        with path.open("rb") as stream:
            for chunk in iter(lambda: stream.read(chunk_size), b""):
                digest.update(chunk)
        return digest.hexdigest() == photo.sha256
    except FileNotFoundError:
        return False


class Phone:
    def __init__(self, device, config):
        self.device = device
        self.config = config

    @staticmethod
    def command(arguments, timeout):
        try:
            result = subprocess.run(["/usr/bin/xcrun", "devicectl", *arguments, "--timeout", str(timeout)],
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=timeout + 5)
            return result.returncode == 0
        except (OSError, subprocess.TimeoutExpired):
            return False

    def connected(self, work):
        file = work / "devices.json"
        file.unlink(missing_ok=True)
        if not self.command(["list", "devices", "--search", self.device, "--json-output", str(file)],
                            self.config["commandTimeoutSeconds"]):
            return False
        try:
            for entry in json.loads(file.read_bytes())["result"]["devices"]:
                props = entry.get("properties", {})
                hw = props.get("hardware", entry.get("hardwareProperties", {}))
                conn = props.get("connection", entry.get("connectionProperties", {}))
                if (hw.get("udid", "").lower() == self.device.lower() and hw.get("deviceType") == "iPhone"
                        and conn.get("pairingState") == "paired" and conn.get("transportType") in self.config["transports"]
                        and conn.get("state", conn.get("tunnelState")) == "connected"):
                    return True
        except (ValueError, OSError, KeyError, TypeError, AttributeError):
            pass
        return False

    def copy(self, direction, remote, local, timeout):
        remote = self.config["remoteRoot"] + "/" + remote
        source, destination = (remote, str(local)) if direction == "from" else (str(local), remote)
        return self.command(["device", "copy", direction, "--device", self.device,
                             "--domain-type", "appDataContainer", "--domain-identifier", self.config["bundleIdentifier"],
                             "--source", source, "--destination", destination], timeout)

    def manifest(self, work):
        file = work / "manifest.json"
        file.unlink(missing_ok=True)
        if not self.copy("from", "outbox/manifest.json", file, self.config["commandTimeoutSeconds"]):
            return None
        try:
            info = file.lstat()
            if not stat.S_ISREG(info.st_mode) or info.st_size > self.config["manifestByteLimit"]:
                return None
            parsed = parse_manifest(json.loads(file.read_bytes()), self.config)
            if parsed and len(parsed.items) <= self.config["maximumPendingPhotos"]:
                return parsed
            return None
        except (ValueError, UnicodeError, OSError, RecursionError):
            return None

    def download(self, photo, local, manifest):
        timeout = manifest.transfer_timeout(self.config["photoTimeoutSeconds"], self.config)
        return timeout > 0 and self.copy("from", "outbox/" + photo.id + ".photo", local, timeout)

    def acknowledge(self, manifest, ids, work):
        receipt = work / "receipt.json"
        receipt.unlink(missing_ok=True)
        receipt.write_text(json.dumps({"version": 1, "session": manifest.session, "ids": ids}))
        timeout = manifest.transfer_timeout(self.config["commandTimeoutSeconds"], self.config)
        return timeout > 0 and self.copy("to", "receipt.json", receipt, timeout)


def publish(photo, verified, output, config, manifest):
    original = Path(photo.filename)
    # Unrecognised formats retain their bytes in a non-executable file.
    ext = original.suffix if original.suffix[1:].lower() in config["imageExtensions"] else ".photo"
    stem = original.stem.encode("utf-8")[:160].decode("utf-8", errors="ignore")
    basename = f"{stem}-{photo.id.lower()}"
    serial = 0
    while manifest.active(config):
        suffix = "" if serial == 0 else f"-{serial}"
        target = output / (basename + suffix + ext)
        try:
            # The staged photo is on the same volume. link never replaces an existing pathname.
            os.link(verified, target, follow_symlinks=False)
            directory = os.open(output, os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.fsync(directory)
            finally:
                os.close(directory)
            return target.name
        except FileExistsError:
            if matches_file(target, photo, config["hashChunkBytes"]):
                return target.name if manifest.active(config) else None
            serial += 1
    return None


def stored(db, device, photo):
    row = db.execute("SELECT bytes, sha256 FROM photos WHERE device=? AND id=?",
                     (device.lower(), photo.id.lower())).fetchone()
    if row is None:
        return None
    return row == (photo.size, photo.sha256)


def receive(phone, config, state, output):
    checked_folder(state)
    fd = os.open(state, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    work = None
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return
        checked_folder(state / "transfer")
        work = state / "transfer"
        # A killed transfer may leave an unpublished partial file. Remove only our reserved
        # staging file, even if the phone has since been disconnected or sharing was revoked.
        if (state / "receipts.sqlite3").is_file():
            try:
                folder_info = output.lstat()
                stage = output / ".StudyBuddyTransfer"
                stage_info = stage.lstat()
                if (stat.S_ISDIR(folder_info.st_mode) and folder_info.st_uid == os.getuid()
                        and not folder_info.st_mode & 0o022 and stat.S_ISDIR(stage_info.st_mode)
                        and stage_info.st_uid == os.getuid() and not stage_info.st_mode & 0o077):
                    (stage / "incoming.photo").unlink(missing_ok=True)
            except FileNotFoundError:
                pass
        if not phone.connected(work):
            return
        manifest = phone.manifest(work)
        if not manifest or not manifest.active(config) or not manifest.items:
            return
        session, photos = manifest.session, manifest.items
        checked_folder(output, private=False)
        stage = output / ".StudyBuddyTransfer"
        checked_folder(stage)
        pending = stage / "incoming.photo"
        db = sqlite3.connect(state / "receipts.sqlite3")
        with contextlib.closing(db):
            db.execute("""CREATE TABLE IF NOT EXISTS photos
                (device TEXT, id TEXT, bytes INTEGER NOT NULL, sha256 TEXT NOT NULL, filename TEXT NOT NULL,
                 PRIMARY KEY (device, id))""")
            accepted = 0
            for key, photo in photos.items():
                if manifest.items.get(key) != photo or stored(db, phone.device, photo) is not None:
                    continue
                if accepted >= config["batchSize"]:
                    break
                pending.unlink(missing_ok=True)
                try:
                    if photo.size > min(config["maximumPendingBytes"], shutil.disk_usage(stage).free):
                        continue
                    if not manifest.active(config):
                        return
                    if not phone.download(photo, pending, manifest):
                        continue
                    if not matches_file(pending, photo, config["hashChunkBytes"]):
                        continue
                    # Consent can be revoked or a new sharing session can start during a long transfer.
                    current = phone.manifest(work)
                    if not current or current.session != session or not current.active(config):
                        return
                    manifest = current
                    if current.items.get(key) != photo:
                        continue
                    pending.chmod(0o600)
                    with pending.open("rb") as stream:
                        os.fsync(stream.fileno())
                    name = publish(photo, pending, output, config, current)
                    if name is None:
                        return
                    with db:
                        db.execute("INSERT INTO photos VALUES (?,?,?,?,?)",
                                   (phone.device.lower(), key, photo.size, photo.sha256, name))
                    accepted += 1
                finally:
                    pending.unlink(missing_ok=True)

            current = phone.manifest(work)
            if current and current.session == session and current.active(config):
                ids = [photo.id for photo in current.items.values() if stored(db, phone.device, photo)]
                if ids and current.active(config):
                    phone.acknowledge(current, ids, work)
    finally:
        try:
            if work is not None:
                for name in ("devices.json", "manifest.json", "receipt.json"):
                    (work / name).unlink(missing_ok=True)
        finally:
            os.close(fd)


if __name__ == "__main__":
    if len(sys.argv) != 4:
        sys.exit(os.EX_USAGE)
    os.umask(0o077)
    settings = json.loads(Path(__file__).with_name("config.json").read_bytes())
    try:
        receive(Phone(sys.argv[1], settings), settings, Path(sys.argv[2]), Path(sys.argv[3]))
    except (OSError, ValueError, sqlite3.Error):
        sys.exit(os.EX_IOERR)
