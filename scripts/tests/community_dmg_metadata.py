"""Shared build identity and artifact checks for the Community Test DMG."""

import hashlib
import json
import plistlib
import re
import sys
from pathlib import Path

BASELINE_VERSION = "0.32.16"
BASELINE_BUILD = 183
BASELINE_SHA256 = "5aef69f06169c772ee48d2f384fe1b62450d6a590accc74b732891191ca381ec"
PREVIOUS_TEST_BUILD = 227
TEST_BUILD = 230
# Only the sealed Community candidate carries this label. Build, seal and
# install smoke run in separate processes and must agree on its identity.
CANDIDATE_RELEASE_VERSION = "0.32.18-beta.1"


def packaging_identity(script):
    values = re.findall(r'^(VERSION|BUILD_NUMBER)="([^"\n]+)"$', script, re.MULTILINE)
    settings = dict(values)
    if len(values) != 2 or len(settings) != 2:
        raise ValueError("build_app.sh must declare VERSION and BUILD_NUMBER exactly once")

    version = settings["VERSION"]
    component = r"(0|[1-9][0-9]{0,18})"
    maximum = (1 << 63) - 1
    if (not re.fullmatch(rf"{component}\.{component}\.{component}", version)
            or any(int(part) > maximum for part in version.split("."))):
        raise ValueError("build_app.sh VERSION must contain three canonical numeric components")

    build = settings["BUILD_NUMBER"]
    if not re.fullmatch(r"[1-9][0-9]{0,18}", build) or int(build) > maximum:
        raise ValueError("build_app.sh BUILD_NUMBER must be a canonical positive integer")
    build = int(build)
    if not max(BASELINE_BUILD, PREVIOUS_TEST_BUILD) < build < TEST_BUILD:
        raise ValueError("Community build must exceed previous builds and precede the Test DMG build")
    return version, build


TEST_VERSION, COMMUNITY_BUILD = packaging_identity(
    (Path(__file__).resolve().parents[1] / "build_app.sh").read_text(encoding="utf-8")
)


def require_new_build(build):
    minimum = COMMUNITY_BUILD
    if type(build) is not int or build <= minimum:
        raise ValueError(f"Test DMG build must be an integer greater than {minimum}")


def verify_bundle(app, version, build, *, release_version=None):
    with (app / "Contents/Info.plist").open("rb") as source:
        info = plistlib.load(source)
    for key, expected in (("CFBundleShortVersionString", version), ("CFBundleVersion", str(build))):
        if info.get(key) != expected:
            raise ValueError(f"{app.name} {key} does not match expected {expected}")
    expected_label = version if release_version is None else release_version
    if info.get("SelectiveRemoteReleaseVersion", version) != expected_label:
        raise ValueError(f"{app.name} release version does not match expected {expected_label}")


def candidate_build(release_candidate):
    if release_candidate:
        return COMMUNITY_BUILD
    require_new_build(TEST_BUILD)
    return TEST_BUILD


def verify_candidate_bundle(app, *, release_candidate=False):
    build = candidate_build(release_candidate)
    verify_bundle(app, TEST_VERSION, build,
                  release_version=CANDIDATE_RELEASE_VERSION if release_candidate else None)
    verify_bundle(app / "Contents/Helpers/Selective Remote Session.app", TEST_VERSION, build)


def expected_receipt(package, commit, *, release_candidate=False):
    build = candidate_build(release_candidate)
    label = CANDIDATE_RELEASE_VERSION if release_candidate else f"{TEST_VERSION}-{build}-test"
    if package.name != f"SelectiveRemote-{label}-arm64.dmg":
        raise ValueError("DMG filename does not match the expected packaging mode")
    digest = hashlib.sha256(package.read_bytes()).hexdigest()
    checksum = package.with_suffix(".dmg.sha256").read_text(encoding="utf-8").splitlines()
    if checksum != [f"{digest}  {package.name}"]:
        raise ValueError("Checksum does not match the Test DMG bytes and filename")
    receipt = {
        "version": TEST_VERSION,
        "build": build,
        "commit": commit,
        "file": package.name,
        "sha256": digest,
    }
    if release_candidate:
        receipt["releaseVersion"] = CANDIDATE_RELEASE_VERSION
    return receipt


def verify_receipt(package, commit, *, release_candidate=False):
    expected = expected_receipt(package, commit, release_candidate=release_candidate)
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
