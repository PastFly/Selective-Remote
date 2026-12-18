#!/bin/bash
set -euo pipefail
umask 077
cd "$(dirname "$0")"
if [[ $# != 7 ]]; then
    echo "Usage: run.sh build-for-testing|observe-download|test /absolute/App.app /absolute/candidate.dmg build candidate_build candidate_version language" >&2
    exit 64
fi
action=$1
case "$action" in
    build-for-testing) xcode_arguments=(build-for-testing) ;;
    observe-download) xcode_arguments=(-only-testing:SmokeUITests/CommunityInstallSmoke/testSidebarShowsDownloadWithoutModal test-without-building) ;;
    test)
        xcode_arguments=(
            -only-testing:SmokeUITests/CommunityInstallSmoke/testReplacementLocationMatchesInstalledOrTranslocatedCopy
            -only-testing:SmokeUITests/CommunityInstallSmoke/testInstallVerifiedUpdateRestartsApp
            test-without-building
        )
        ;;
    *) exit 64 ;;
esac
if [[ "$action" != build-for-testing && "${RUNNER_ENVIRONMENT:-}" != github-hosted ]]; then
    echo "The GUI test requires a disposable hosted VM" >&2
    exit 66
fi
python3 - "$2" "$3" "$4" "$5" "$6" "$7" <<'PY'
import json
import re
import sys
from pathlib import Path
app, dmg, build, candidate_build, version, language = sys.argv[1:]
if not (Path(app).is_absolute() and app.endswith(".app")
        and Path(dmg).is_absolute() and dmg.endswith(".dmg")
        and re.fullmatch(r"[0-9]+", build)
        and re.fullmatch(r"[0-9]+", candidate_build) and int(candidate_build) > int(build)
        and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+(?:-beta\.[1-9][0-9]*)?", version)
        and language in {"russian", "english"}
        and all(value.isprintable() for value in (app, dmg))):
    raise SystemExit("invalid fixture inputs")
lines = [
    "let testedAppPath = " + json.dumps(app, ensure_ascii=False),
    "let expectedBuild = " + json.dumps(build, ensure_ascii=False),
    "let candidateBuild = " + json.dumps(candidate_build, ensure_ascii=False),
    "let candidateVersion = " + json.dumps(version, ensure_ascii=False),
    "let fixtureLanguage = " + json.dumps(language, ensure_ascii=False),
]
Path("Inputs.swift").write_text("\n".join(lines) + "\n")
PY
if [[ "$action" != build-for-testing && ( ! -d "$2" || ! -f "$3" ) ]]; then
    echo "disposable fixture unavailable" >&2
    exit 66
fi
arch=$(/usr/bin/uname -m)
if DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}" \
    xcodebuild -project GUI.xcodeproj -scheme SmokeUITests -destination "platform=macOS,arch=$arch" \
      -derivedDataPath ./Build -resultBundlePath ./LocalResult-"${action}"-$$.xcresult \
      -parallel-testing-enabled NO "${xcode_arguments[@]}" >"Private-${action}.log" 2>&1; then
    if [[ "$action" == observe-download ]]; then
        if ! /usr/bin/grep -Fq 'SIDEBAR_DOWNLOAD_WITHOUT_MODAL' "Private-${action}.log"; then
            echo "XCUITest completed without a download UI receipt" >&2
            exit 65
        fi
        echo "SIDEBAR_DOWNLOAD_WITHOUT_MODAL"
    elif [[ "$action" == test ]]; then
        ready_pattern='INSTALL_UI_CANDIDATE_WINDOW_READY pid=[1-9][0-9]*'
        pending_receipt='INSTALL_UI_CANDIDATE_NOT_READY'
        log="Private-${action}.log"
        if ready=$(/usr/bin/grep -Eo "$ready_pattern" "$log" | /usr/bin/sort -u) &&
           [[ "$ready" =~ ^$ready_pattern$ ]] && ! /usr/bin/grep -Fq "$pending_receipt" "$log"; then
            printf '%s\n' "$ready"
        elif /usr/bin/grep -Fq "$pending_receipt" "$log" && ! /usr/bin/grep -Eq "$ready_pattern" "$log"; then
            echo "$pending_receipt"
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
    if /usr/bin/grep -Eq 'The verified replacement was not installed after the previous process exited' "Private-${action}.log"; then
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
