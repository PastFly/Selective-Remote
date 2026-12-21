"""Gate release-candidate acceptance using a trusted Community Update VM JSONL receipt.

Pass independently verified artifact identities. Run this separately from the hosted
handoff smoke test. A PASS is scoped to the exact channel, builds and DMGs supplied.
"""

import argparse
import json
import re
from pathlib import Path


def require_fields(record, **expected):
    for field, value in expected.items():
        observed = record.get(field)
        if type(observed) is not type(value) or observed != value:
            raise ValueError(f"{record['event']}: missing or mismatched {field}")


def verify_report(path, *, channel, source_sha, previous_build, baseline_sha256,
                  replacement_build, version, dmg_sha256):
    if (not re.fullmatch(r"[0-9a-f]{40}", source_sha)
            or any(not re.fullmatch(r"[0-9a-f]{64}", digest) for digest in (baseline_sha256, dmg_sha256))
            or previous_build < 1 or replacement_build <= previous_build or baseline_sha256 == dmg_sha256):
        raise ValueError("expected a source commit and two distinct DMGs with increasing builds")

    with path.open(encoding="utf-8") as report:
        events = [json.loads(line) for line in report]
    if not events or any(not isinstance(event, dict) for event in events):
        raise ValueError("missing or malformed JSONL evidence")
    if any(event.get("channel", channel) != channel for event in events):
        raise ValueError("report mixes channels or reports another channel")
    if any(event.get("event") == "community_install" and event.get("outcome") == "verified_safe_pending_handoff"
           for event in events):
        raise ValueError("verified_safe_pending_handoff does not establish an automatic launch")
    if any(event.get("outcome") == "blocked" or event.get("event") in (
        "install_incomplete", "fixture_cleanup_blocked", "pending_install_cleanup_deferred_to_runner_teardown"
    ) for event in events):
        raise ValueError("report records an incomplete install, blocked run or deferred cleanup")

    required = ("runner_started", "fixture_tls_verified", "channel_download", "community_install", "runner_completed")
    receipts = [event for event in events if event.get("event") in required]
    if ([receipt["event"] for receipt in receipts] != list(required)
            or events[0] != receipts[0] or events[-1] != receipts[-1]):
        raise ValueError("need one complete, ordered run with TLS, download and install receipts")
    runner, _, download, install, complete = receipts
    require_fields(runner, channel=channel, source_sha=source_sha, mode="hosted_ci",
                   architecture="arm64", stock_gatekeeper="assessments enabled", tracked_worktree_changes=False)
    require_fields(complete, channel=channel)
    signed_feeds = ["/stable.json"] if channel == "stable" else ["/prerelease.json", "/stable.json"]
    require_fields(download, channel=channel, signed_feeds=signed_feeds, build=replacement_build, version=version,
                   dmg_sha256=dmg_sha256, verified_dmg_retained=True, quarantine_preserved=True)
    require_fields(
        install, channel=channel, outcome="verified_replacement_relaunched", automatic_launch=True,
        operator_reported_macos_confirmation=False, launch_location="installed", previous_pid_exited=True,
        previous_build=previous_build, baseline_dmg_sha256=baseline_sha256, replacement_build=replacement_build,
        version=version, dmg_sha256=dmg_sha256, window_ready=True, quarantine_preserved=True,
        profiles_preserved=True, settings_preserved=True, replacement_authenticated_read=True,
        replacement_vault_revision=3, vault_r3_published_after_replacement=True,
        backup_observed_at_startup=True, previous_backup_retired=True, recovery_shortcut_retired=True,
    )
    previous_pid, replacement_pid = install.get("previous_pid"), install.get("replacement_pid")
    cdhash = install.get("replacement_cdhash")
    if (any(type(pid) is not int or pid < 1 for pid in (previous_pid, replacement_pid))
            or previous_pid == replacement_pid
            or not isinstance(cdhash, str) or not re.fullmatch(r"[0-9a-f]{40}", cdhash)):
        raise ValueError("need distinct process IDs and the verified replacement code identity")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", type=Path)
    parser.add_argument("--channel", required=True, choices=("stable", "prerelease"))
    parser.add_argument("--source-sha", required=True)
    parser.add_argument("--previous-build", required=True, type=int)
    parser.add_argument("--baseline-sha256", required=True)
    parser.add_argument("--replacement-build", required=True, type=int)
    parser.add_argument("--version", required=True)
    parser.add_argument("--dmg-sha256", required=True)
    args = vars(parser.parse_args())
    path = args.pop("report")
    try:
        verify_report(path, **args)
    except (OSError, ValueError) as error:
        # Avoid echoing file paths or any report-provided value.
        reason = "cannot read the acceptance report" if isinstance(error, OSError) else str(error)
        print(f"BLOCKED: {reason}")
        return 1
    print("PASS: automatic Community update verified for the specified candidate")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
