#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
if [[ $# != 6 ]]; then
    echo "Usage: run.sh build-for-testing|test /absolute/App.app /absolute/candidate.dmg build candidate_version language" >&2
    exit 64
fi
action=$1
case "$action" in build-for-testing|test) ;; *) exit 64 ;; esac
if [[ "$action" == test && "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    echo "The GUI test requires a disposable hosted VM" >&2
    exit 66
fi
python3 - "$2" "$3" "$4" "$5" "$6" <<'PY'
import json
import re
import sys
from pathlib import Path
app, dmg, build, version, language = sys.argv[1:]
if not (Path(app).is_absolute() and app.endswith(".app")
        and Path(dmg).is_absolute() and dmg.endswith(".dmg")
        and re.fullmatch(r"[0-9]+", build)
        and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-beta\.[1-9][0-9]*)?", version)
        and language in {"russian", "english"}
        and all(value.isprintable() for value in (app, dmg))):
    raise SystemExit("invalid fixture inputs")
lines = [
    "let testedAppPath = " + json.dumps(app, ensure_ascii=False),
    "let expectedDMGPath = " + json.dumps(dmg, ensure_ascii=False),
    "let expectedBuild = " + json.dumps(build, ensure_ascii=False),
    "let candidateVersion = " + json.dumps(version, ensure_ascii=False),
    "let expectedOpenDMGLabel = " + json.dumps("Открыть DMG" if language == "russian" else "Open DMG", ensure_ascii=False),
]
Path("Inputs.swift").write_text("\n".join(lines) + "\n")
PY
if [[ "$action" == test && ( ! -d "$2" || ! -f "$3" ) ]]; then
    echo "disposable fixture unavailable" >&2
    exit 66
fi
arch=$(/usr/bin/uname -m)
if DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
    xcodebuild -project GUI.xcodeproj -scheme SmokeUITests -destination "platform=macOS,arch=$arch" \
      -derivedDataPath ./Build -resultBundlePath ./LocalResult-"${action}"-$$.xcresult \
      -parallel-testing-enabled NO "$action" >"Private-${action}.log" 2>&1; then
    if [[ "$action" == test ]]; then
        if /usr/bin/grep -Fq 'OPEN_DMG_UI_OK same_process=true verified_download_mounted=true' "Private-${action}.log"; then
            echo "OPEN_DMG_UI_OK same_process=true verified_download_mounted=true"
        else
            echo "XCUITest completed without an acceptance receipt" >&2
            exit 65
        fi
    else
        echo "XCUITEST_BUILD_OK"
    fi
else
    if /usr/bin/grep -Eiq 'failed to (initialize|enable) accessibility|accessibility.*(not permitted|not authorized)' "Private-${action}.log"; then
        exit 67
    fi
    if /usr/bin/grep -Eq 'Open DMG control was not on the active update surface|Open DMG was not interactable' "Private-${action}.log"; then
        exit 68
    fi
    if /usr/bin/grep -Eq 'XCTest did not attach to the existing fixture|activation changed the fixture process' "Private-${action}.log"; then
        exit 69
    fi
    if /usr/bin/grep -Eq 'verified candidate disk image did not mount|Open DMG changed the fixture process' "Private-${action}.log"; then
        exit 70
    fi
    if /usr/bin/grep -Fq 'Community offered in-app installation' "Private-${action}.log"; then
        exit 72
    fi
    if /usr/bin/grep -Eq '\*\* (TEST |)BUILD FAILED \*\*' "Private-${action}.log"; then
        exit 71
    fi
    echo "XCUITest $action failed (private logs retained beside helper)" >&2
    exit 1
fi
