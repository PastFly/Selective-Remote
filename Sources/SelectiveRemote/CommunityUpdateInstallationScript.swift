import Foundation

enum CommunityUpdateInstallationScript {
    static func make() -> String {
        #"""
#!/bin/sh
set -eu
old_pid="$1"
working="$2"
destination="$3"
candidate_requirement="$4"
nonce="$5"
download="$6"
remove_download="$7"
expected_hash="$8"
previous_requirement="$9"
candidate="$working/candidate.app"
backup="$working/previous.app"
launched_app="$destination/Contents/MacOS/SelectiveRemote"
swapped=0
launcher=

read_pid() {
    pid=$(/bin/cat "$working/$1" 2>/dev/null) || return 1
    case "$pid" in ''|*[!0-9]*) return 1 ;; esac
    [ "$pid" -gt 1 ] || return 1
    printf '%s' "$pid"
}

is_new_process() {
    executable=$(/bin/ps -p "$1" -o comm= 2>/dev/null) || return 1
    [ "$executable" = "$launched_app" ] || [ "$executable" = "/System/Volumes/Data$launched_app" ]
}

restart_previous() {
    # The restored app must be able to acquire its normal storage lease.
    /bin/rm -f "$working/ticket.json" || return 1
    /usr/bin/open -n "$destination" --args --selective-remote-community-update-restored >/dev/null 2>&1 || true
}

rollback() {
    : > "$working/abort" || return 1
    if [ -n "$launcher" ] && /bin/kill -0 "$launcher" 2>/dev/null; then
        /bin/kill -TERM "$launcher" 2>/dev/null || true
    fi
    if process=$(read_pid started) && is_new_process "$process"; then
        /bin/kill -TERM "$process" 2>/dev/null || true
        waited=0
        while is_new_process "$process"; do
            [ "$waited" -lt 30 ] || return 1
            /bin/sleep 0.2
            waited=$((waited + 1))
        done
    fi
    /usr/bin/codesign --verify --deep --strict -R "$candidate_requirement" "$destination" || return 1
    /bin/mv "$destination" "$working/failed.app" || return 1
    /bin/mv "$backup" "$destination" || return 1
    swapped=0
    restart_previous
}

cleanup() {
    status=$?
    trap - EXIT HUP INT TERM
    if [ "$swapped" = 1 ] && [ ! -f "$working/finalized" ] && [ -e "$backup" ]; then
        rollback || true
    fi
    # Never delete the only known-good bundle after an interrupted rollback.
    if [ ! -e "$backup" ]; then /bin/rm -rf "$working"; fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

waited=0
while /bin/kill -0 "$old_pid" 2>/dev/null; do
    [ "$waited" -lt 100 ] || exit 1
    /bin/sleep 0.2
    waited=$((waited + 1))
done

if ! /usr/bin/codesign --verify --deep --strict -R "$previous_requirement" "$destination" ||
   ! /usr/bin/codesign --verify --deep --strict -R "$candidate_requirement" "$candidate" ||
   ! /bin/mv "$destination" "$backup"; then
    restart_previous
    exit 1
fi
swapped=1
if ! /bin/mv "$candidate" "$destination"; then
    /bin/mv "$backup" "$destination"
    restart_previous
    exit 1
fi

# Launch through normal macOS policy. Preserve the downloaded quarantine
# information on the replacement and wait for its own window/lease receipt.
/usr/bin/open -n -W "$destination" --args --selective-remote-community-update-trial "$working" >/dev/null 2>&1 &
launcher=$!
waited=0
while [ "$waited" -lt 175 ] && /bin/kill -0 "$launcher" 2>/dev/null; do
    if started=$(read_pid started) && ready=$(read_pid ready) &&
       [ "$ready" = "$started" ] && is_new_process "$ready"; then
        /bin/sleep 1
        if ! is_new_process "$ready"; then break; fi
        printf '%s' "$nonce" > "$working/prepare.pending"
        /bin/mv "$working/prepare.pending" "$working/prepare"
        confirmation=0
        while [ "$confirmation" -lt 40 ] && is_new_process "$ready"; do
            if accepted=$(read_pid accepted) && [ "$accepted" = "$ready" ]; then
                printf '%s' "$nonce" > "$working/finalized.pending"
                /bin/mv "$working/finalized.pending" "$working/finalized"
                # The new process can now write. Never roll back after this point.
                confirmation=0
                while [ "$confirmation" -lt 40 ] && is_new_process "$ready"; do
                    if settled=$(read_pid settled) && [ "$settled" = "$ready" ]; then
                        /bin/rm -rf "$backup"
                        if [ "$remove_download" = 1 ] && [ -f "$download" ]; then
                            actual=$(/usr/bin/shasum -a 256 "$download" 2>/dev/null | /usr/bin/awk '{print $1}')
                            if [ "$actual" = "$expected_hash" ]; then /bin/rm -f "$download"; fi
                        fi
                        exit 0
                    fi
                    /bin/sleep 0.2
                    confirmation=$((confirmation + 1))
                done
                exit 1
            fi
            /bin/sleep 0.2
            confirmation=$((confirmation + 1))
        done
        break
    fi
    /bin/sleep 0.2
    waited=$((waited + 1))
done

exit 1
"""#
    }
}
