import hashlib
import json
import plistlib
import tempfile
import unittest
from pathlib import Path

from community_dmg_metadata import (
    BASELINE_BUILD,
    COMMUNITY_BUILD,
    PREVIOUS_TEST_BUILD,
    TEST_BUILD,
    TEST_VERSION,
    expected_receipt,
    packaging_identity,
    require_new_build,
    verify_candidate_bundle,
    verify_receipt,
)


class CommunityDMGMetadataTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.app = self.root / "Selective Remote.app"
        self.session = self.app / "Contents/Helpers/Selective Remote Session.app"

    def write_plist(self, app, **fields):
        path = app / "Contents/Info.plist"
        path.parent.mkdir(parents=True, exist_ok=True)
        info = {"CFBundleShortVersionString": TEST_VERSION, "CFBundleVersion": str(TEST_BUILD)}
        with path.open("wb") as target:
            plistlib.dump({**info, **fields}, target)

    def test_candidate_must_advance_the_public_and_previous_qa_builds(self):
        require_new_build(TEST_BUILD)
        for build in (BASELINE_BUILD - 1, BASELINE_BUILD, PREVIOUS_TEST_BUILD - 1,
                      PREVIOUS_TEST_BUILD, COMMUNITY_BUILD, str(TEST_BUILD)):
            with self.subTest(build=build), self.assertRaisesRegex(ValueError, "greater than"):
                require_new_build(build)

    def test_community_identity_rejects_invalid_version_or_conflicting_build(self):
        self.assertEqual(
            packaging_identity(f'VERSION="{TEST_VERSION}"\nBUILD_NUMBER="{COMMUNITY_BUILD}"\n'),
            (TEST_VERSION, COMMUNITY_BUILD),
        )
        for version in ("0.32", "0.032.17", f"{TEST_VERSION}-beta.1", "0.32.9223372036854775808"):
            with self.subTest(version=version), self.assertRaisesRegex(ValueError, "VERSION"):
                packaging_identity(f'VERSION="{version}"\nBUILD_NUMBER="{COMMUNITY_BUILD}"\n')
        for build in (PREVIOUS_TEST_BUILD, TEST_BUILD, TEST_BUILD + 1):
            with self.subTest(build=build), self.assertRaisesRegex(ValueError, "precede the Test DMG"):
                packaging_identity(f'VERSION="{TEST_VERSION}"\nBUILD_NUMBER="{build}"\n')

    def test_both_bundles_must_match_packaging_settings(self):
        self.write_plist(self.app)
        self.write_plist(self.session)
        verify_candidate_bundle(self.app)
        for app in (self.app, self.session):
            for field, value in (
                ("CFBundleShortVersionString", "0.32.16"),
                ("CFBundleVersion", str(PREVIOUS_TEST_BUILD)),
                ("SelectiveRemoteReleaseVersion", TEST_VERSION + "-beta.1"),
            ):
                with self.subTest(app=app.name, field=field):
                    self.write_plist(app, **{field: value})
                    with self.assertRaisesRegex(ValueError, "does not match"):
                        verify_candidate_bundle(self.app)
                    self.write_plist(app)

    def test_receipt_must_bind_the_expected_metadata_and_actual_image(self):
        package = self.root / f"SelectiveRemote-{TEST_VERSION}-{TEST_BUILD}-test-arm64.dmg"
        data = b"synthetic disk image"
        package.write_bytes(data)
        digest = hashlib.sha256(data).hexdigest()
        package.with_suffix(".dmg.sha256").write_text(f"{digest}  {package.name}\n", encoding="utf-8")
        commit = "a" * 40
        expected = expected_receipt(package, commit)
        receipt = package.with_suffix(".dmg.json")
        receipt.write_text(json.dumps(expected), encoding="utf-8")
        self.assertEqual(verify_receipt(package, commit), digest)

        for field, value in (("version", "0.32.16"), ("build", PREVIOUS_TEST_BUILD),
                             ("build", float(TEST_BUILD)), ("commit", "b" * 40),
                             ("file", "other.dmg"), ("sha256", "0" * 64)):
            with self.subTest(field=field, value=value), self.assertRaisesRegex(ValueError, "receipt"):
                receipt.write_text(json.dumps({**expected, field: value}), encoding="utf-8")
                verify_receipt(package, commit)

        receipt.write_text(json.dumps(expected), encoding="utf-8")
        package.write_bytes(data + b" tampered")
        with self.assertRaisesRegex(ValueError, "Checksum"):
            verify_receipt(package, commit)

    def test_community_release_candidate_keeps_its_own_identity(self):
        release = f"{TEST_VERSION}-beta.1"
        package = self.root / f"SelectiveRemote-{release}-arm64.dmg"
        data = b"synthetic Community release candidate"
        package.write_bytes(data)
        digest = hashlib.sha256(data).hexdigest()
        package.with_suffix(".dmg.sha256").write_text(f"{digest}  {package.name}\n", encoding="utf-8")
        commit = "a" * 40
        receipt = expected_receipt(package, commit, release_candidate=True)
        self.assertEqual(receipt["build"], COMMUNITY_BUILD)
        self.assertEqual(receipt["version"], TEST_VERSION)
        self.assertEqual(receipt["releaseVersion"], release)
        package.with_suffix(".dmg.json").write_text(json.dumps(receipt), encoding="utf-8")
        self.assertEqual(verify_receipt(package, commit, release_candidate=True), digest)
        with self.assertRaisesRegex(ValueError, "filename"):
            verify_receipt(package, commit)
        for label in (None, TEST_VERSION, f"{TEST_VERSION}-beta.2"):
            changed = dict(receipt)
            if label is None:
                del changed["releaseVersion"]
            else:
                changed["releaseVersion"] = label
            package.with_suffix(".dmg.json").write_text(json.dumps(changed), encoding="utf-8")
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, "receipt"):
                verify_receipt(package, commit, release_candidate=True)
        for label in (TEST_VERSION, f"{TEST_VERSION}-beta.2"):
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, "filename"):
                expected_receipt(self.root / f"SelectiveRemote-{label}-arm64.dmg", commit, release_candidate=True)

    def test_preview_requires_exact_main_app_label_and_numeric_session(self):
        release = f"{TEST_VERSION}-beta.1"
        build = str(COMMUNITY_BUILD)
        self.write_plist(self.session, CFBundleVersion=build)
        for label in (None, TEST_VERSION, f"{TEST_VERSION}-beta.2", "0.32.17-beta.1"):
            fields = {} if label is None else {"SelectiveRemoteReleaseVersion": label}
            self.write_plist(self.app, CFBundleVersion=build, **fields)
            with self.subTest(label=label), self.assertRaisesRegex(ValueError, "release version"):
                verify_candidate_bundle(self.app, release_candidate=True)
        self.write_plist(self.app, CFBundleVersion=build, SelectiveRemoteReleaseVersion=release)
        verify_candidate_bundle(self.app, release_candidate=True)
        self.write_plist(self.session, CFBundleVersion=build, SelectiveRemoteReleaseVersion=release)
        with self.assertRaisesRegex(ValueError, "release version"):
            verify_candidate_bundle(self.app, release_candidate=True)
        self.write_plist(self.session)
        with self.assertRaisesRegex(ValueError, "CFBundleVersion"):
            verify_candidate_bundle(self.app, release_candidate=True)


if __name__ == "__main__":
    unittest.main()
