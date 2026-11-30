#!/bin/bash
set -euo pipefail

if [[ $# -lt 3 || $# -gt 4 || ( $# -eq 4 && $4 != --signed ) ]]; then
    echo "Usage: $0 ARCHIVE VERSION BUILD_NUMBER [--signed]" >&2
    exit 2
fi

python3 - "$@" <<'PY'
import plistlib
import subprocess
import sys
from pathlib import Path

archive = Path(sys.argv[1])
version, build = sys.argv[2:4]
check_signature = len(sys.argv) == 5
app = archive / "Products/Applications/MusicBar.app"
contents = app / "Contents"
resources = contents / "Resources"
executable = contents / "MacOS/MusicBar"


def require(condition, message):
    if not condition:
        sys.exit(f"App Store archive validation failed: {message}")


def plist(path):
    require(path.is_file(), f"missing {path.relative_to(archive)}")
    return plistlib.loads(path.read_bytes())


info = plist(contents / "Info.plist")
for key, expected in {
    "CFBundleDisplayName": "Tiny Music Bar",
    "CFBundleIdentifier": "com.ponytojas.musicbar",
    "CFBundleExecutable": "MusicBar",
    "CFBundleIconName": "AppIcon",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": version,
    "CFBundleVersion": build,
    "LSMinimumSystemVersion": "14.2",
    "LSUIElement": True,
}.items():
    require(info.get(key) == expected, f"unexpected {key}: {info.get(key)!r}")

archive_properties = plist(archive / "Info.plist").get("ApplicationProperties", {})
require(archive_properties.get("ApplicationPath") == "Applications/MusicBar.app", "archive is missing its application product")
for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
    require(archive_properties.get(key) == info[key], f"archive metadata does not match the application for {key}")

for key in ("NSAppleEventsUsageDescription", "NSAudioCaptureUsageDescription"):
    require(info.get(key), f"missing {key}")

for path in (
    executable,
    resources / "AppIcon.icns",
    resources / "Assets.car",
    resources / "en.lproj/InfoPlist.strings",
    resources / "en.lproj/Localizable.strings",
    resources / "es.lproj/InfoPlist.strings",
    resources / "es.lproj/Localizable.strings",
):
    require(path.is_file() and path.stat().st_size > 0, f"missing or empty {path.relative_to(archive)}")

manifest = plist(resources / "PrivacyInfo.xcprivacy")
require(manifest.get("NSPrivacyTracking") is False, "missing privacy tracking declaration")

architectures = set(subprocess.check_output(["lipo", "-archs", executable], text=True).split())
require(architectures == {"arm64", "x86_64"}, f"expected a universal executable, got {sorted(architectures)}")

dsym = archive / "dSYMs/MusicBar.app.dSYM/Contents/Resources/DWARF/MusicBar"
require(dsym.is_file(), "missing MusicBar dSYM")


def uuids(path):
    output = subprocess.check_output(["xcrun", "dwarfdump", "--uuid", path], text=True)
    return {line.split()[1] for line in output.splitlines() if line.startswith("UUID: ")}


app_uuids = uuids(executable)
require(len(app_uuids) == len(architectures) and app_uuids == uuids(dsym), "app and dSYM UUIDs do not match")
require(b"api.github.com/repos/ponytojas/musicbar/releases/latest" not in executable.read_bytes(), "GitHub updater is present in the store executable")

if check_signature:
    signature = subprocess.run(["codesign", "--verify", "--strict", app])
    require(signature.returncode == 0, "invalid app signature")
    details = subprocess.run(["codesign", "--display", "--verbose=4", app], check=True, capture_output=True, text=True).stderr
    require(any(line.startswith("Runtime Version=") for line in details.splitlines()), "Hardened Runtime is disabled")
    require("TeamIdentifier=not set" not in details, "expected an Apple signing team")
    require((contents / "embedded.provisionprofile").is_file(), "missing embedded provisioning profile")
    signed_entitlements = plistlib.loads(subprocess.check_output(["codesign", "--display", "--entitlements", "-", "--xml", app], stderr=subprocess.DEVNULL))
    for key in ("com.apple.security.app-sandbox", "com.apple.security.network.client", "com.apple.security.automation.apple-events"):
        require(signed_entitlements.get(key) is True, f"missing signed entitlement {key}")
    groups = signed_entitlements.get("com.apple.security.scripting-targets", {})
    expected_groups = {
        "com.apple.Music": {"com.apple.Music.playback", "com.apple.Music.library.read", "com.apple.Music.library.read-write", "com.apple.Music.user-interface"},
        "com.spotify.client": {"com.spotify.playback", "com.spotify.library"},
    }
    require({target: set(access) for target, access in groups.items()} == expected_groups, "unexpected signed scripting targets")
    unexpected_entitlements = set(signed_entitlements) - {
        "com.apple.security.app-sandbox",
        "com.apple.security.network.client",
        "com.apple.security.automation.apple-events",
        "com.apple.security.scripting-targets",
        "com.apple.application-identifier",
        "com.apple.developer.team-identifier",
        "keychain-access-groups",
        "com.apple.security.get-task-allow",
    }
    require(not unexpected_entitlements, f"unexpected signed entitlements: {sorted(unexpected_entitlements)}")
    require(not signed_entitlements.get("com.apple.security.get-task-allow"), "debugging is enabled in the signed build")

print(f"Verified MusicBar {version} ({build}) archive ({', '.join(sorted(architectures))}).")
PY
