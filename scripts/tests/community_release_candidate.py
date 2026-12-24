"""Build or seal an unpublished Community DMG on a disposable macOS runner."""

import json
import os
import platform
import sys
import tarfile
import tempfile
from pathlib import Path

from community_dmg_metadata import (
    BASELINE_BUILD,
    BASELINE_SHA256,
    BASELINE_VERSION,
    CANDIDATE_RELEASE_VERSION,
    expected_receipt,
    verify_bundle,
    verify_candidate_bundle,
    verify_receipt,
)
from community_install_smoke import BASELINE_URL, verified_image
from community_update_vm import BUNDLE_ID, ROOT, app_info, mounted, read, run

UPDATE_METADATA = {
    "SELECTIVEREMOTE_COMMUNITY_UPDATE_PUBLIC_KEY": "SelectiveRemoteCommunityUpdatePublicKey",
    "SELECTIVEREMOTE_COMMUNITY_UPDATE_FEED_URL": "SelectiveRemoteCommunityUpdateFeedURL",
    "SELECTIVEREMOTE_COMMUNITY_PRERELEASE_UPDATE_FEED_URL": "SelectiveRemoteCommunityPrereleaseUpdateFeedURL",
    "SELECTIVEREMOTE_COMMUNITY_UPDATE_STORAGE_EPOCH": "SelectiveRemoteCommunityUpdateStorageEpoch",
}
PACKAGE = ROOT / "dist" / f"SelectiveRemote-{CANDIDATE_RELEASE_VERSION}-arm64.dmg"


def update_configuration(app):
    info = app_info(app)
    if info["CFBundleIdentifier"] != BUNDLE_ID:
        raise ValueError("Community app has an unexpected bundle identifier")
    return {key: str(info[name]) for key, name in UPDATE_METADATA.items()}


def build_candidate(work, commit):
    baseline = work / f"community-{BASELINE_BUILD}.dmg"
    run("/usr/bin/curl", "--fail", "--location", "--silent", "--show-error",
        "--output", baseline, BASELINE_URL, timeout=120)
    verified_image(baseline, BASELINE_SHA256)
    with mounted(baseline, work / "baseline") as previous:
        verify_bundle(previous, BASELINE_VERSION, BASELINE_BUILD)
        configuration = update_configuration(previous)
    environment = {
        **os.environ,
        **configuration,
        "SELECTIVEREMOTE_RELEASE_MODE": "community",
        "SELECTIVEREMOTE_RELEASE_VERSION": CANDIDATE_RELEASE_VERSION,
        "SELECTIVEREMOTE_TEST_DMG": "0",
    }
    run("./scripts/build_app.sh", cwd=ROOT, env=environment, timeout=2400)
    receipt = expected_receipt(PACKAGE, commit, release_candidate=True)
    verified_image(PACKAGE, receipt["sha256"])
    with mounted(PACKAGE, work / "candidate") as candidate:
        verify_candidate_bundle(candidate, release_candidate=True)
        if update_configuration(candidate) != configuration:
            raise ValueError("Community candidate changed the public update configuration")
        run("/usr/bin/codesign", "--verify", "--deep", "--strict", candidate)
    PACKAGE.with_suffix(".dmg.json").write_text(json.dumps(receipt, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(receipt), flush=True)


def artifact_recipient(work):
    certificate = work / "recipient.pem"
    certificate.write_text(os.environ["SR_COMMUNITY_ARTIFACT_RECIPIENT"], encoding="utf-8")
    openssl = Path(read("brew", "--prefix", "openssl@3")) / "bin/openssl"
    run(openssl, "x509", "-in", certificate, "-noout", "-checkend", "3600")
    return openssl, certificate


def seal_candidate(work, commit, openssl, certificate):
    verify_receipt(PACKAGE, commit, release_candidate=True)
    archive = work / "candidate.tar"
    with tarfile.open(archive, "w") as transport:
        for path in (PACKAGE, PACKAGE.with_suffix(".dmg.sha256"), PACKAGE.with_suffix(".dmg.json")):
            transport.add(path, arcname=path.name, recursive=False)
    run(openssl, "cms", "-encrypt", "-binary", "-aes-256-gcm",
        "-in", archive, "-outform", "DER", "-out", PACKAGE.parent / "candidate.cms",
        "-recip", certificate, "-keyopt", "rsa_padding_mode:oaep", "-keyopt", "rsa_oaep_md:sha256")


def main():
    if (os.environ.get("GITHUB_ACTIONS"), os.environ.get("RUNNER_ENVIRONMENT")) != (
        "true", "github-hosted"
    ) or sys.platform != "darwin" or platform.machine() != "arm64":
        raise RuntimeError("Candidate packaging requires a disposable GitHub-hosted ARM64 macOS runner")
    commit = read("git", "-C", ROOT, "rev-parse", "HEAD")
    if os.environ["SR_COMMUNITY_RELEASE_SHA"] != commit:
        raise ValueError("Requested Community candidate SHA does not match the checkout")
    (operation,) = sys.argv[1:]
    if operation not in ("build", "seal"):
        raise ValueError("Expected build or seal")
    with tempfile.TemporaryDirectory(prefix="sr-community-candidate-", dir=os.environ["RUNNER_TEMP"]) as folder:
        work = Path(folder)
        openssl, certificate = artifact_recipient(work)
        if operation == "build":
            build_candidate(work, commit)
        else:
            seal_candidate(work, commit, openssl, certificate)


if __name__ == "__main__":
    main()
