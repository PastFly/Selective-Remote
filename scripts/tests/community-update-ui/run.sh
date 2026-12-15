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
    "let expectedInstallLabel = " + json.dumps("Установить" if language == "russian" else "Install", ensure_ascii=False),
    "let expectedLaunchBlockNotice = " + json.dumps(
        "macOS заблокировала запуск обновления" if language == "russian"
        else "macOS blocked the update from opening", ensure_ascii=False),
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
        if /usr/bin/grep -Fq 'INSTALL_UI_OK replacement_relaunched=true signed_download_retained=true' "Private-${action}.log"; then
            echo "INSTALL_UI_OK replacement_relaunched=true signed_download_retained=true"
        elif /usr/bin/grep -Fq 'INSTALL_UI_LAUNCH_BLOCKED installed_app_preserved=true signed_download_retained=true' "Private-${action}.log"; then
            echo "INSTALL_UI_LAUNCH_BLOCKED installed_app_preserved=true signed_download_retained=true"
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
    if /usr/bin/grep -Eq 'Install control was not on the sidebar update surface|Install control was not interactable|Sidebar update indicator was not' "Private-${action}.log"; then
        exit 68
    fi
    if /usr/bin/grep -Eq 'XCTest did not attach to the existing fixture|activation changed the fixture process' "Private-${action}.log"; then
        exit 69
    fi
    if /usr/bin/grep -Eq 'The verified replacement did not relaunch under stock macOS policy' "Private-${action}.log"; then
        exit 70
    fi
    if /usr/bin/grep -Fq 'The old modal update window interrupts the fixture' "Private-${action}.log"; then
        exit 72
    fi
    if /usr/bin/grep -Eq '\*\* (TEST |)BUILD FAILED \*\*' "Private-${action}.log"; then
        exit 71
    fi
    echo "XCUITest $action failed (private logs retained beside helper)" >&2
    exit 1
fi
