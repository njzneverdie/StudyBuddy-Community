#!/usr/bin/python3
import base64
import hashlib
import json
import os
import stat
import sys
import tempfile
import time
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

sys.dont_write_bytecode = True
SOURCE = Path(__file__).resolve().parents[2] / "Mobile/PhotoReceiver"
sys.path.insert(0, str(SOURCE))
import install
import receiver

PNG = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jJn0AAAAASUVORK5CYII=")


def row(name="IMG_1234.PNG", data=PNG):
    return {"id": str(uuid.uuid4()).upper(), "filename": name, "size": len(data),
            "sha256": hashlib.sha256(data).hexdigest()}


class FakePhone:
    device = "12345678-1234567890ABCDEF"

    def __init__(self, rows):
        self.config = install.build_settings()
        self.valid_until = time.time() + self.config["consentLeaseSeconds"]
        self.enabled = True
        self.online = True
        self.session = str(uuid.uuid4()).upper()
        self.items = list(rows)
        self.files = {x["id"]: PNG for x in rows}
        self.ready = True
        self.during_download = None
        self.sent = []
        self.downloaded = []
        self.manifests = 0

    def connected(self, work):
        return self.online

    def manifest(self, work):
        self.manifests += 1
        if not self.enabled:
            return None
        return receiver.parse_manifest({"version": 1, "session": self.session, "validUntil": self.valid_until,
                                        "items": self.items}, self.config)

    def download(self, item, target, manifest):
        self.downloaded.append(item.id)
        data = self.files.get(item.id)
        if data is None:
            return False
        target.write_bytes(data)
        if self.during_download:
            self.during_download()
        return self.ready

    def acknowledge(self, manifest, ids, work):
        self.sent.append((manifest.session, list(ids)))
        return True


class Checks(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.state = self.root / "history"
        self.output = self.root / "Pictures/StudyBuddy"
        self.config = install.build_settings()
        self.row = row()
        self.phone = FakePhone([self.row])

    def poll(self):
        receiver.receive(self.phone, self.config, self.state, self.output)

    def visible(self):
        return [p for p in self.output.glob("*") if not p.name.startswith(".")]

    def test_no_consent_no_photo_access(self):
        self.phone.enabled = False
        self.poll()
        self.assertEqual(self.phone.downloaded, [])
        self.assertFalse(self.output.exists())
        self.assertFalse((self.state / "receipts.sqlite3").exists())

    def test_disconnected_no_manifest(self):
        self.phone.online = False
        self.poll()
        self.assertEqual(self.phone.manifests, 0)

    def test_restart_discards_interrupted_staging_even_if_phone_unavailable(self):
        self.poll()
        stage = self.output / ".StudyBuddyTransfer"
        (stage / "incoming.photo").write_bytes(b"partial from a terminated process")
        unrelated = stage / "unrelated"
        unrelated.write_bytes(b"keep")
        self.phone.online = False
        self.poll()
        self.assertFalse((stage / "incoming.photo").exists())
        self.assertEqual(unrelated.read_bytes(), b"keep")
        self.assertEqual(self.visible()[0].read_bytes(), PNG)

    def test_rejects_missing_expired_nonfinite_and_far_future_leases(self):
        now = 1_800_000_000
        upper = now + self.config["consentLeaseSeconds"] + self.config["leaseClockLeadSeconds"]
        record = {"version": 1, "session": self.phone.session, "items": [self.row]}
        with patch.object(receiver.time, "time", return_value=now):
            self.assertIsNone(receiver.parse_manifest(record, self.config))
            for invalid in (None, str(upper), True, now - 1, now, upper + 1,
                            float("nan"), float("inf"), -float("inf"), 10**200):
                with self.subTest(invalid=invalid):
                    self.assertIsNone(receiver.parse_manifest({**record, "validUntil": invalid}, self.config))
            self.assertIsNotNone(receiver.parse_manifest({**record, "validUntil": upper}, self.config))
            self.phone.valid_until = now
            self.poll()
            self.assertFalse(self.phone.downloaded)
            self.assertFalse(self.output.exists())

    def test_lease_expires_during_transfer_or_immediately_before_publication(self):
        point = 1_800_000_000
        for race in ("transferring", "publishing"):
            with self.subTest(race=race), patch.object(receiver.time, "time", return_value=point) as clock:
                self.phone = FakePhone([self.row])
                def expire():
                    clock.return_value = self.phone.valid_until
                original = receiver.publish
                def publish(*args):
                    if race == "publishing":
                        expire()
                    return original(*args)
                if race == "transferring":
                    self.phone.during_download = expire
                with patch.object(receiver, "publish", side_effect=publish):
                    self.poll()
                self.assertEqual(self.phone.downloaded, [self.row["id"]])
                self.assertFalse(self.visible())
                self.assertFalse(self.phone.sent)
                self.assertFalse((self.output / ".StudyBuddyTransfer/incoming.photo").exists())

    def test_expired_ack_is_retried_when_an_uppercase_ios_session_renews(self):
        point = 1_800_000_000
        item = {**self.row, "id": "83E71A53-465C-4B17-BA90-A9FADBCB1E25"}
        session = "C8DA3DB9-740F-4834-95D4-8FDCFEBC0288"
        with patch.object(receiver.time, "time", return_value=point) as clock:
            self.phone = FakePhone([item])
            self.phone.session = session
            original = receiver.stored
            def expire_at_receipt(*args):
                result = original(*args)
                if result is True:
                    clock.return_value = self.phone.valid_until
                return result
            with patch.object(receiver, "stored", side_effect=expire_at_receipt):
                self.poll()
            self.assertEqual(len(self.visible()), 1)
            self.assertFalse(self.phone.sent)
            self.phone.valid_until = clock.return_value + self.config["consentLeaseSeconds"]
            self.poll()
            self.assertEqual(self.phone.downloaded, [item["id"]])
            self.assertEqual(self.phone.sent, [(session, [item["id"]])])
            self.assertEqual(self.visible()[0].read_bytes(), PNG)
            # The device adapter also checks expiry after building a receipt, before sending it.
            phone = receiver.Phone(self.phone.device, self.config)
            expired = receiver.Manifest(session, {}, clock.return_value)
            with patch.object(phone, "copy") as copy:
                self.assertFalse(phone.acknowledge(expired, [item["id"]], self.root))
                self.assertFalse(phone.download(receiver.Photo(**item), self.root / "pending", expired))
                copy.assert_not_called()

    def test_same_name_and_idempotent_receipt(self):
        another = row()
        self.phone.items.append(another)
        self.phone.files[another["id"]] = PNG
        self.poll()
        self.assertEqual(len(self.visible()), 2)
        self.assertTrue(all(p.read_bytes() == PNG and p.name.startswith("IMG_1234-") for p in self.visible()))
        self.assertTrue(all(stat.S_IMODE(p.stat().st_mode) == 0o600 for p in self.visible()))
        self.assertEqual(self.phone.sent[-1], (self.phone.session, [self.row["id"], another["id"]]))
        self.phone.sent.clear()
        self.visible()[0].unlink()
        self.poll()
        self.assertEqual(len(self.visible()), 1, "respect a user who deletes or moves an archived photo")
        self.assertEqual(len(self.phone.downloaded), 2)
        self.assertEqual(len(self.phone.sent[-1][1]), 2)

    def test_partial_missing_hash_and_truncated(self):
        for data, ready in [(PNG, False), (PNG[:-1], True), (b"X" * len(PNG), True), (None, True)]:
            with self.subTest(ready=ready, count=len(data or b"")):
                self.phone.ready = ready
                self.phone.files[self.row["id"]] = data
                self.poll()
                self.assertFalse(self.visible())
                self.assertFalse(self.phone.sent)
                self.assertFalse((self.output / ".StudyBuddyTransfer/incoming.photo").exists())
        self.phone.ready = True
        self.phone.files[self.row["id"]] = PNG
        self.poll()
        self.assertEqual(len(self.visible()), 1)

    def test_revoke_or_remove_while_copying(self):
        for operation in ("revoke", "reset", "remove"):
            with self.subTest(operation=operation):
                self.phone = FakePhone([self.row])
                def change():
                    if operation == "revoke":
                        self.phone.enabled = False
                    elif operation == "reset":
                        self.phone.session = str(uuid.uuid4())
                    else:
                        self.phone.items.clear()
                self.phone.during_download = change
                self.poll()
                self.assertFalse(self.visible())
                self.assertFalse(self.phone.sent)

    def test_corrupt_entry_does_not_block_other_photos(self):
        bad = row()
        self.phone.items.insert(0, bad)
        self.phone.files[bad["id"]] = b"bad"
        self.config["batchSize"] = 1
        self.poll()
        self.assertEqual(self.phone.sent[-1][1], [self.row["id"]])

    def test_escape_names_and_duplicate_conflicting_ids(self):
        for key, invalid in [("filename", "../escape.png"), ("filename", "/tmp/escape.png"),
                             ("filename", "abc\\escape.png"), ("filename", ".hidden.png"),
                             ("id", "../escape"), ("size", True), ("sha256", "A" * 64)]:
            with self.subTest(key=key, value=invalid):
                self.phone.items = [{**self.row, key: invalid}]
                self.poll()
                self.assertFalse(self.phone.downloaded)
        self.phone.items = [self.row, {**self.row, "size": 1}]
        self.poll()
        self.assertFalse(self.phone.downloaded)

    def test_collision_does_not_overwrite_existing_paths(self):
        self.output.mkdir(parents=True)
        base = "IMG_1234-" + self.row["id"].lower()
        unrelated = self.root / "unrelated"
        unrelated.write_bytes(PNG)
        (self.output / (base + ".PNG")).symlink_to(unrelated)
        other = self.output / (base + "-1.PNG")
        other.write_bytes(b"user file")
        self.poll()
        self.assertTrue((self.output / (base + ".PNG")).is_symlink())
        self.assertEqual(other.read_bytes(), b"user file")
        self.assertEqual((self.output / (base + "-2.PNG")).read_bytes(), PNG)
        self.assertEqual(unrelated.read_bytes(), PNG)

    def test_crash_after_publish_before_ledger(self):
        original = receiver.publish
        def fail_after_publish(*args):
            original(*args)
            raise OSError("simulated termination before receipt")
        with patch.object(receiver, "publish", side_effect=fail_after_publish):
            with self.assertRaises(OSError):
                self.poll()
        self.assertEqual(len(self.visible()), 1)
        self.assertFalse(self.phone.sent)
        self.poll()
        self.assertEqual(len(self.visible()), 1)
        self.assertEqual(self.phone.sent[-1][1], [self.row["id"]])

    def test_id_reuse_with_different_content_never_acknowledges(self):
        self.poll()
        old = self.visible()[0].read_bytes()
        other = row(data=b"changed")
        self.phone.items = [{**other, "id": self.row["id"]}]
        self.phone.files[self.row["id"]] = b"changed"
        self.phone.sent.clear()
        self.poll()
        self.assertFalse(self.phone.sent)
        self.assertEqual(self.visible()[0].read_bytes(), old)

    def test_concurrent_poll_and_failed_receipt(self):
        self.phone.during_download = self.poll
        with patch.object(self.phone, "acknowledge", return_value=False):
            self.poll()
        self.phone.during_download = None
        self.poll()
        self.assertEqual(len(self.visible()), 1)
        self.assertEqual(len(self.phone.downloaded), 1)
        self.assertEqual(self.phone.sent[-1][1], [self.row["id"]])

    def test_actual_command_arguments_and_structured_results(self):
        config = self.config
        phone = receiver.Phone(self.phone.device, config)
        def inventory(transport="wired", paired="paired", selected=phone.device, legacy=False):
            connection = {"transportType": transport, "pairingState": paired,
                          "tunnelState" if legacy else "state": "connected"}
            hardware = {"udid": selected, "deviceType": "iPhone"}
            device = ({"hardwareProperties": hardware, "connectionProperties": connection} if legacy
                      else {"properties": {"hardware": hardware, "connection": connection}})
            return {"result": {"devices": [device]}}
        sample = inventory()
        calls = []
        write = []
        def command(args, timeout):
            calls.append(args)
            if args[0] == "list":
                self.assertEqual(args[:4], ["list", "devices", "--search", phone.device])
                Path(args[args.index("--json-output") + 1]).write_text(json.dumps(sample))
                return True
            self.assertEqual(args[3:9], ["--device", phone.device, "--domain-type", "appDataContainer",
                                         "--domain-identifier", config["bundleIdentifier"]])
            source = args[args.index("--source") + 1]
            dest = args[args.index("--destination") + 1]
            if args[2] == "from" and source == config["remoteRoot"] + "/outbox/manifest.json":
                Path(dest).write_text(json.dumps({"version": 1, "session": self.phone.session,
                                                  "validUntil": self.phone.valid_until, "items": [self.row]}))
            elif args[2] == "from" and source == config["remoteRoot"] + "/outbox/" + self.row["id"] + ".photo":
                Path(dest).write_bytes(PNG)
            elif args[2] == "to" and dest == config["remoteRoot"] + "/receipt.json":
                write.append(json.loads(Path(source).read_bytes()))
            else:
                self.fail(f"Unexpected device access: {args}")
            return True
        with patch.object(phone, "command", side_effect=command):
            for sample, expected in [(inventory(), True), (inventory(legacy=True), True), (inventory("localNetwork"), True),
                                     (inventory(selected="other"), False), (inventory("remote"), False),
                                     (inventory(paired="unpaired"), False)]:
                self.assertEqual(phone.connected(self.root), expected)
            sample = inventory()
            receiver.receive(phone, config, self.state, self.output)
        self.assertEqual(write, [{"version": 1, "session": self.phone.session, "ids": [self.row["id"]]}])
        self.assertEqual(list((self.state / "transfer").iterdir()), [])

    def test_changes_to_a_filename_are_never_interpreted_as_code(self):
        self.phone.items = [{**self.row, "filename": "bad.command"}]
        self.poll()
        self.assertEqual(self.visible()[0].suffix, ".photo")
        self.assertEqual(self.visible()[0].read_bytes(), PNG)


if __name__ == "__main__":
    os.umask(0o077)
    unittest.main()
