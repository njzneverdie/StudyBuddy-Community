#!/usr/bin/env python3
"""Inspect signed packages and their configured wired iPhone, without installing or opening them."""

import argparse
from datetime import datetime, timezone
from fnmatch import fnmatchcase
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def command(*arguments):
    return subprocess.check_output(arguments, stderr=subprocess.PIPE, timeout=30)


def wired_phone():
    agent = Path.home() / "Library/LaunchAgents/org.studybuddycommunity.StudyBuddy.USBReceiver.plist"
    args = plistlib.loads(agent.read_bytes())["ProgramArguments"]
    bound = args[1]
    config = json.loads(Path(args[3]).read_bytes())
    consent = json.loads((Path(args[2]).parent / config["scene"]["consentFilename"]).read_bytes())
    require(consent.get("enabled") is True and consent.get("device", "").casefold() == bound.casefold(),
            "The configured receiver has no active scene permission for this iPhone.")
    info = json.loads(command("xcrun", "devicectl", "device", "info", "details", "--device", bound,
                              "--timeout", "10", "--quiet", "--json-output", "-"))["result"]
    connection = info["connectionProperties"]
    require(info["hardwareProperties"]["udid"].casefold() == bound.casefold()
            and connection["pairingState"] == "paired" and connection["transportType"] == "wired"
            and info["deviceProperties"]["developerModeStatus"] == "enabled",
            "The configured developer iPhone is not connected through its paired USB cable.")
    return bound


def info(bundle):
    if (bundle / "Contents").is_dir():
        bundle = bundle / "Contents"
    return plistlib.loads((bundle / "Info.plist").read_bytes())


def entitlements(bundle):
    command("codesign", "--verify", "--deep", "--strict", str(bundle))
    raw = command("codesign", "-d", "--entitlements", "-", "--xml", str(bundle))
    return plistlib.loads(raw) if raw else {}


def mobile_signature(bundle, bound):
    signed = entitlements(bundle)
    profile = plistlib.loads(command("security", "cms", "-D", "-i", str(bundle / "embedded.mobileprovision")))
    with tempfile.TemporaryDirectory() as folder:
        prefix = Path(folder) / "cert-"
        command("codesign", "-d", "--extract-certificates=" + str(prefix), str(bundle))
        require((Path(folder) / "cert-0").read_bytes() in profile["DeveloperCertificates"],
                "The signing certificate does not belong to this provisioning profile.")
    allowed = profile["Entitlements"]
    require(info(bundle).get("DTPlatformName") == "iphoneos", "The signed bundle is not a device build.")
    require(profile.get("LocalProvision") and bound.casefold() in
            {value.casefold() for value in profile.get("ProvisionedDevices", [])},
            "The Personal Team profile does not provision the configured iPhone.")
    require(profile["ExpirationDate"].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc),
            "The provisioning profile has expired.")
    team = signed["com.apple.developer.team-identifier"]
    require(team in profile["TeamIdentifier"] and signed["application-identifier"]
            == team + "." + info(bundle)["CFBundleIdentifier"]
            and fnmatchcase(signed["application-identifier"], allowed["application-identifier"]),
            "The signed bundle and its provisioning identifier differ.")
    groups = set(signed["keychain-access-groups"])
    require(all(any(fnmatchcase(group, pattern) for pattern in allowed["keychain-access-groups"])
                for group in groups), "A signed keychain group is not provisioned.")
    intended = info(bundle)["StudyBuddyKeychainGroup"]
    require(intended.startswith(team + ".") and intended in groups, "The shared scene store is not signed.")
    return intended


def inspect(mac, phone):
    mac_info = info(mac)
    mac_signed = entitlements(mac)
    require(bool(mac_info.get("NSBluetoothAlwaysUsageDescription", "").strip()),
            "The Mac release is missing its Bluetooth permission message.")
    require(not mac_signed.get("com.apple.security.app-sandbox") or
            mac_signed.get("com.apple.security.device.bluetooth"),
            "The sandboxed Mac build is missing its Bluetooth entitlement.")
    host = info(phone)
    require(host["CFBundleIdentifier"] == "org.studybuddycommunity.StudyBuddy.pocket", "Unexpected iPhone bundle.")
    require(bool(host.get("NSBluetoothAlwaysUsageDescription", "").strip())
            and "bluetooth-central" in host.get("UIBackgroundModes", []),
            "The iPhone release is missing its Bluetooth permission or background mode.")
    widgets = [item for item in (phone / "PlugIns").glob("*.appex")
               if info(item).get("NSExtension", {}).get("NSExtensionPointIdentifier") == "com.apple.widgetkit-extension"]
    require(len(widgets) == 1, "Expected one embedded WidgetKit extension.")
    widget = info(widgets[0])
    require(widget["CFBundleIdentifier"] == host["CFBundleIdentifier"] + ".widget"
            and widget["CFBundleVersion"] == host["CFBundleVersion"], "Unexpected widget identifier or version.")
    bound = wired_phone()
    require(mobile_signature(phone, bound) == mobile_signature(widgets[0], bound),
            "The phone and widget have different signed scene stores.")
    print(f"PASS signed Mac {mac_info['CFBundleVersion']}, iPhone and Widget {host['CFBundleVersion']}, "
          "background declarations, shared keychain, and paired USB developer iPhone")


def read_receipt(bundle, source):
    with tempfile.TemporaryDirectory() as folder:
        receipt = Path(folder) / "delivery.json"
        command("xcrun", "devicectl", "device", "copy", "from", "--timeout", "10", "--device", wired_phone(),
                "--domain-type", "appDataContainer", "--domain-identifier", bundle,
                "--source", source, "--destination", str(receipt))
        return json.loads(receipt.read_bytes())


def verify_background_receipt(expected_file, check_timeline):
    expected = json.loads(expected_file.read_bytes())
    actual = read_receipt("org.studybuddycommunity.StudyBuddy.pocket", "Library/StudyBuddy.nearby-receipt.json")
    require(actual["updatedAt"] == expected["updatedAt"] and actual["applicationState"] == "background",
            "No matching authenticated Bluetooth receipt from the backgrounded phone.")
    received = actual["receivedAt"]
    require(received <= actual["reloadRequestedAt"], "Missing matching WidgetKit reload request.")
    frame = next((item for item in expected["values"]["scene"]["frames"]
                  if item["startsAt"] <= received < item["endsAt"]), None)
    require(frame is not None and actual.get("action") == frame["action"]
            and actual.get("hobby") == frame.get("hobby"), "The phone receipt does not match this activity.")
    print("PASS paired iPhone received this activity over Bluetooth in background and requested WidgetKit reload")
    if check_timeline:
        timeline = read_receipt("org.studybuddycommunity.StudyBuddy.pocket.widget", "Library/Caches/StudyBuddy.timeline-receipt.json")
        require(timeline["updatedAt"] == expected["updatedAt"] and timeline["replay"] is False
                and frame["startsAt"] <= timeline["generatedAt"] < frame["endsAt"]
                and timeline["action"] == frame["action"] and timeline.get("hobby") == frame.get("hobby")
                and timeline.get("lastInteraction", 0) < frame["startsAt"],
                "No matching live timeline without widget interaction during the activity.")
        print("PASS WidgetKit generated the live activity timeline without a recorded button press; verify the Home Screen visually")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mac", type=Path, help="Signed Mac .app")
    parser.add_argument("phone", type=Path, help="Personal Team signed iPhone .app containing its widget")
    parser.add_argument("--background-receipt", type=Path, metavar="MAC_SNAPSHOT_JSON",
                        help="Also verify a matching real background Bluetooth delivery, read-only via USB")
    parser.add_argument("--timeline", action="store_true",
                        help="Also check that the widget generated a live timeline for that same delivery")
    args = parser.parse_args()
    if args.timeline and not args.background_receipt:
        parser.error("--timeline requires --background-receipt")
    try:
        inspect(args.mac, args.phone)
        if args.background_receipt:
            verify_background_receipt(args.background_receipt, args.timeline)
    except subprocess.SubprocessError as error:
        sys.exit(f"FAIL {error.cmd[0]} could not complete the read-only check")
    except (KeyError, OSError, ValueError) as error:
        sys.exit(f"FAIL {error}")
