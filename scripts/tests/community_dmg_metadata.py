"""Shared build identity and artifact checks for the Community Test DMG."""

import hashlib
import json
from pathlib import Path
import plistlib
import sys


BASELINE_VERSION = "0.32.16"
BASELINE_BUILD = 183
BASELINE_SHA256 = "5aef69f06169c772ee48d2f384fe1b62450d6a590accc74b732891191ca381ec"
PREVIOUS_TEST_BUILD = 202
TEST_VERSION = "0.32.17"
TEST_BUILD = 203


def require_new_build(build):
    minimum = max(BASELINE_BUILD, PREVIOUS_TEST_BUILD)
    if type(build) is not int or build <= minimum:
        raise ValueError(f"Test DMG build must be an integer greater than {minimum}")


def verify_bundle(app, version, build):
    with (app / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    for key, expected in (("CFBundleShortVersionString", version), ("CFBundleVersion", str(build))):
        if info.get(key) != expected:
            raise ValueError(f"{app.name} {key} does not match expected {expected}")
    if info.get("SelectiveRemoteReleaseVersion", version) != version:
        raise ValueError(f"{app.name} release version does not match expected {version}")


def verify_candidate_bundle(app):
    require_new_build(TEST_BUILD)
    verify_bundle(app, TEST_VERSION, TEST_BUILD)
    verify_bundle(app / "Contents/Helpers/Selective Remote Session.app", TEST_VERSION, TEST_BUILD)


def expected_receipt(package, commit):
    require_new_build(TEST_BUILD)
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    checksum = package.with_suffix(".dmg.sha256").read_text(encoding="utf-8").splitlines()
    if checksum != [f"{digest}  {package.name}"]:
        raise ValueError("Checksum does not match the Test DMG bytes and filename")
    return {
        "version": TEST_VERSION,
        "build": TEST_BUILD,
        "commit": commit,
        "file": package.name,
        "sha256": digest,
    }


def verify_receipt(package, commit):
    expected = expected_receipt(package, commit)
    receipt = json.loads(package.with_suffix(".dmg.json").read_text(encoding="utf-8"))
    if receipt != expected or type(receipt["build"]) is not int:
        raise ValueError("Test DMG receipt does not match the expected version, build, source, or image")
    return expected["sha256"]


def main(args):
    if args == ["settings"]:
        require_new_build(TEST_BUILD)
        print(TEST_VERSION, TEST_BUILD)
    elif len(args) == 2 and args[0] == "verify-bundle":
        verify_candidate_bundle(Path(args[1]))
    elif len(args) == 3 and args[0] == "write-receipt":
        package = Path(args[1])
        receipt = expected_receipt(package, args[2])
        package.with_suffix(".dmg.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    else:
        raise ValueError("Expected settings, verify-bundle APP, or write-receipt DMG COMMIT")


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (ValueError, OSError) as error:
        sys.exit(str(error))
