import json
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

import verify_community_update_report as gate


class CommunityUpdateReportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.path = Path(directory.name) / "synthetic.jsonl"
        self.expected = {"channel": "stable", "source_sha": "a" * 40, "previous_build": 300,
                             "baseline_sha256": "b" * 64, "replacement_build": 301, "version": "1.0.0",
                             "dmg_sha256": "c" * 64}
        self.runner = {"event": "runner_started", "channel": "stable", "source_sha": "a" * 40, "mode": "hosted_ci",
                           "stock_gatekeeper": "assessments enabled", "architecture": "arm64", "tracked_worktree_changes": False}
        self.download = {"event": "channel_download", "channel": "stable", "signed_feeds": ["/stable.json"],
                             "build": 301, "version": "1.0.0", "dmg_sha256": "c" * 64, "verified_dmg_retained": True,
                             "quarantine_preserved": True}
        self.install = {
            "event": "community_install", "channel": "stable", "outcome": "verified_replacement_relaunched",
            "automatic_launch": True, "operator_reported_macos_confirmation": False,
            "launch_location": "installed", "previous_pid_exited": True, "previous_pid": 901, "replacement_pid": 902,
            "previous_build": 300, "baseline_dmg_sha256": "b" * 64, "replacement_build": 301,
            "version": "1.0.0", "dmg_sha256": "c" * 64, "replacement_cdhash": "d" * 40,
            "window_ready": True, "quarantine_preserved": True, "profiles_preserved": True, "settings_preserved": True,
            "replacement_authenticated_read": True, "replacement_vault_revision": 3, "vault_r3_published_after_replacement": True,
            "backup_observed_at_startup": True, "previous_backup_retired": True, "recovery_shortcut_retired": True,
        }
        self.events = [self.runner, {"event": "fixture_tls_verified"}, self.download, self.install,
                       {"event": "runner_completed", "channel": "stable"}]

    def verify(self, events):
        self.path.write_text("".join(json.dumps(event) + "\n" for event in events), encoding="utf-8")
        gate.verify_report(self.path, **self.expected)

    def test_synthetic_complete_automatic_run_passes(self):
        self.verify(self.events)
        for event in self.events:
            if "channel" in event:
                event["channel"] = "prerelease"
        self.expected["channel"] = "prerelease"
        self.download["signed_feeds"] = ["/prerelease.json", "/stable.json"]
        self.verify(self.events)

    def test_partial_manual_or_mismatched_install_is_blocked(self):
        cases = [
            ("outcome", "verified_safe_pending_handoff"),
            ("automatic_launch", 1),
            ("operator_reported_macos_confirmation", True),
            ("launch_location", "app_translocation"),
            ("previous_pid_exited", False),
            ("replacement_pid", 901),
            ("replacement_cdhash", ""),
            ("baseline_dmg_sha256", "e" * 64),
            ("replacement_build", 302),
            ("dmg_sha256", "e" * 64),
            ("window_ready", False),
            ("profiles_preserved", False),
            ("settings_preserved", False),
            ("replacement_authenticated_read", False),
            ("replacement_vault_revision", 2),
            ("vault_r3_published_after_replacement", False),
            ("backup_observed_at_startup", False),
            ("previous_backup_retired", False),
            ("recovery_shortcut_retired", False),
        ]
        for key, value in cases:
            with self.subTest(field=key), self.assertRaises(ValueError):
                self.verify([*self.events[:3], {**self.install, key: value}, self.events[-1]])

    def test_requires_one_complete_ordered_report(self):
        for events in ([], self.events[:-1], [*self.events[:3], self.install, self.install, self.events[-1]],
                       [*self.events, {"outcome": "blocked"}], [self.runner, *self.events[2:]]):
            with self.subTest(events=len(events)), self.assertRaises(ValueError):
                self.verify(events)

    def test_checks_source_and_download_identity_independently(self):
        for record, key, wrong in ((self.runner, "source_sha", "e" * 40),
                                   (self.runner, "tracked_worktree_changes", True),
                                   (self.runner, "mode", "operator_guest"),
                                   (self.download, "channel", "prerelease"),
                                   (self.download, "dmg_sha256", "e" * 64)):
            with self.subTest(field=key):
                original = record[key]
                record[key] = wrong
                with self.assertRaises(ValueError):
                    self.verify(self.events)
                record[key] = original

    def test_cli_returns_blocked_for_missing_or_invalid_file(self):
        command = [sys.executable, gate.__file__, str(self.path)]
        for key, value in self.expected.items():
            command.extend(("--" + key.replace("_", "-"), str(value)))
        for contents in (None, "{"):
            if contents is not None:
                self.path.write_text(contents, encoding="utf-8")
            with self.subTest(contents=contents):
                result = subprocess.run(command, capture_output=True, text=True, check=False)
                self.assertEqual(result.returncode, 1)
                self.assertTrue(result.stdout.startswith("BLOCKED:"))


if __name__ == "__main__":
    unittest.main()
