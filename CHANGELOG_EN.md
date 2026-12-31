## 0.32.20

Changes since Community 0.32.19 (243).

- Closing the last SFTP tab releases its connection once an upload finishes or is cancelled. Quitting closes the app’s own SFTP connections, including those through a jump host. Separate SSH sessions stay independent.
- If the server refuses to create a folder, the error stays visible through background refreshes. After an interrupted upload, check which files reached the server. Retrying does not replace an existing folder.
- If the server does not confirm a deletion, the client no longer repeats it over a different transport. Refresh the file list before trying again.
- In compact SFTP windows, the expanded transfer queue stays below the file list. Long queues scroll independently.
- The SFTP, terminal and tunnel connection forms follow the app language even when macOS uses another language. Switching languages keeps your edits.
- The terminal inspector now lists and finds snippets under No Group even if the library has no other groups.
- Double-clicking a command in the terminal inspector runs it once without leaving another copy at the prompt. Switching panes, profiles or languages or moving focus to another window cancels a pending click.
- A single click inserts a one-line command. Pasting several lines into a terminal could run some commands immediately. For a multiline snippet, use Copy or explicitly choose Run Here.
- Quick Connect opens the requested Terminal or SFTP tab when switching profiles and remembers the previous profile’s tab.
- The tunnel count, status label and SOCKS destination description follow the app language. The count uses the correct singular and plural forms in English and Russian.
- Built-in command hints, SFTP conflict choices and file sizes follow the app language. Tunnel headings have more room in narrow windows.
- The SFTP editor uploads a temporary copy and checks the original text, permissions, owner and group before replacing the file. If the file changed or the server declined the save, the draft stays open. Copy it before reopening the file.
- The SFTP editor, queue and connection window hide recognized command echoes and internal temporary file paths in error messages.
- SFTP reports rejected file operations. When you replace a local file, the previous copy stays in place until the download completes. Retry starts over and never appends to another copy.
- The client limits how long it waits for a background folder size check. Without a reliable result, the size remains unknown and appears as a dash. A confirmed size of zero still appears as zero. The command on the server may continue running after the client times out.
- SFTP checks the server listing again before renaming. If the new name is taken or the listing shows that the original item changed, refresh and select the item again. If another folder replaces a queued upload’s source, select the folder again.
- Creating a new remote file without overwriting an existing one requires server support for hard links. New folders are populated one file at a time. After an interruption, check the folder before retrying. Existing folders cannot be replaced.
- Quick Connect sorts only matching profiles. Nested folders keep their order when you combine manual and automatic sorting.
- When Windows reports an RDP graphics subsystem failure, the app distinguishes the original error from the outcome of a reconnect.
- Once the session recovers, an earlier timeout no longer triggers another retry on cancellation or hides a new connection loss. If the client receives graphics error 0x112F after a Windows sign-out message, the app reports it. The cause of the graphics failure remains unknown.
- If the address, port, user, gateway or certificate policy changes while RDP is waiting to reconnect, the client cancels the retry. Review the profile and reconnect manually.
- If RDP returns ERRCONNECT_CONNECT_FAILED before the desktop opens and no more specific cause is available, the alert now offers a System Settings… button. Clicking it dismisses the alert, then opens System Settings.
- Check the address and port in your profile first. For a server on your local network, go to Privacy & Security → Local Network. If access is off for Selective Remote, you can allow it and click Connect again. The app never changes permissions on your behalf.
- The button applies only to the initial connection error. It stays out of alerts about an interrupted desktop session or an invalid password.
- If Cloud is not set up, the status indicator and invitation checks skip Keychain access at startup. If you deny access, these background checks stop asking for the same session. Open Cloud management to try again.
- Personal and Team background session checks respect a Keychain denial even when the first check succeeded. Restoring an account during a Team check no longer stops subsequent polls.

## 0.32.19

Changes since Community 0.32.18-beta.1 (228).

- Group RDP, SSH and SFTP profiles into a workset for a task. Rename, duplicate, star or remove it without deleting profiles. Find a workset with ⌘K, preview its contents and choose each connection yourself.
- Renaming a profile updates every workset that uses it. A deleted profile appears as unavailable. Choose its replacement in the editor. A new host with the same name never takes its place automatically.
- Quick Connect keeps an explicit SSH destination such as user@host:2222 visible even when it matches a workset name. Use the arrow keys and Return to preview a workset. Use the separate Connect button to start SSH.
- SFTP opens the intended pane in a narrow window. Connection Center shows which RDP sessions are active.
- Copy or drag a file from the server to your Mac over SFTP. When the download finishes, the destination folder refreshes automatically. Your selection, sort order and filter stay in place. If you have switched folders, the new folder stays open.
- With Keep both or Skip, SFTP checks queued transfers in other tabs and files hidden by a filter. When tabs use the same profile, each tab reserves the name of a completed upload until its folder listing refreshes. Paths such as `/docs` and `/docs/` in the same profile count as one folder, even if two tabs opened it differently. On your Mac, it respects the volume’s case sensitivity. If another transfer has reused a path, the app blocks the retry and asks you to choose a new name.
- If you cancel an SFTP transfer and immediately retry it, the cancelled attempt can no longer change the status of the retry.
- While the RDP desktop is starting, the active session count and the profile’s last successful connection time stay unchanged.
- If an RDP connection fails with ERRCONNECT_CONNECT_FAILED before the desktop opens, the message keeps the original error code after you click Cancel.
- RDP connection errors now point to the port in your profile and explain where to check local network access in macOS. If macOS asks for Local Network access on your first connection, you may need to click Connect again after granting it. In testing after an app replacement, some connections failed even with access enabled.
- Encrypted backups include local worksets, their order and the current selection. Offline restore validates the format and identifiers. Older backups without worksets leave existing sets intact. In-app restore remains unavailable until writes can be safely paused.
- Personal Vault preserves custom RDP ports. Independent edits to a name and port can be combined. If two clients change the same field, keep a copy of your edits, compare the record on Mac and the web, then retry sync.
- Community requires macOS 15 or later on Apple silicon. The package is signed ad hoc without Apple notarization. macOS may block launch. Cloud web changes ship separately.

## 0.32.18

- Once the Windows desktop is open, disconnecting from RDP or signing out of Windows no longer triggers a false connection error.
- Fixed RDP display selection for two identical monitors stacked vertically. The upper and lower displays now follow the same order as the display picker.
- Click anywhere on the Cloud icon to open its menu. After a sync error, the indicator stays red until a new check confirms recovery.
- All four notification filters fit on two rows in narrow windows.
- Report a bug or suggest an idea from Settings → Help. Switching languages keeps the selected FreeRDP code in an open report.
- Each team host now shows its Vault name, and search results also show its folder. Press Return to open the selected entry in Hosts. In the search field, Return opens the only match.
- For signed updates that support in-app installation, the Install button now appears at the top of Settings → Updates.
- If an update takes time to open or fails to launch, the helper shows its startup status. You can locate the verified copy in Applications and restore the previous version when it is safe to do so.
- This Community build is not notarized by Apple. macOS may block launch. The 0.32.17 helper handles the first update from that version. The new recovery actions apply to subsequent updates from 0.32.18.

## 0.32.17

- Team Management opens in a separate, resizable window. Its Hosts tab shows folders and connections for the selected team. Search for a host and open it in the main window.
- The main window toolbar offers Quick Connect and access to active sessions. Sync status, Sync Center, and Cloud management are available from the icon next to Settings.
- Cloud connection errors are explained in English and Russian. The address stays in the form after a failure so you can retry.
- Use Help to prepare a bug report or an idea, copy the details, and open the GitHub form. An idea draft stays in memory until you quit the app or choose Clear Draft.

## 0.32.16

- Reduced Keychain prompts on subsequent Community updates.
- The first update from 0.32.15 can show two macOS Keychain prompts. Choosing Always Allow for both items lets the same build reuse those permissions after restart.

## 0.32.15

- From Community 0.32.13 and 0.32.14, install the verified DMG in Finder. Starting with this version, select **Install Update** in Community after the app verifies the downloaded image.
- Download progress appears in the sidebar. If the new version cannot start, the app restores the previous build and shows which version was restored.
- Notification Center groups repeated device approval requests. Sync status stays visible while a notification is dismissed.
- Removed a redundant Keychain read when checking for a saved Cloud session.

## 0.32.14

- RDP display measurement runs in hidden windows. This prevents apps that quit other apps on window close from ending the connection during startup.
- Manual RDP layouts place the third display without overlapping its neighbours.
- The RDP pointer keeps its position on the correct display when crossing between displays.

## 0.32.13

- Community verifies the Ed25519 signature of update manifests on Stable and Pre-release. It checks the disk image size and SHA-256 during download and verifies the image again before opening it.
- To install the update, select **Open DMG** and finish installation in Finder.

## 0.32.12

- Choose Stable or Pre-release in Update Settings. Community can automatically download the DMG from the chosen channel and verify its checksum. Open the downloaded DMG to install the update.
- Personal Vault sync detects host configuration changes. Last connection times and display order no longer trigger false conflict warnings.

## 0.32.11

- Cloud Settings and Sync Center now explain when the server has not confirmed support for protected Personal Vault writes. The message tells you that changes from this Mac are still waiting to be sent.

## 0.32.10

- In Cloud Settings, choose the Mac or Cloud version of each conflicting Personal Vault record. The comparison shows differences in addresses and SSH key references.
- The app saves both originals in an encrypted copy on the Mac. It clears the conflict after synchronization is confirmed.

## 0.32.9

- On macOS, Sync Center reports Personal Vault differences when the saved key is available and the import needs review.
- After an app restart, the existing session automatically checks for differences. Cloud Settings shows the details, and both copies are preserved while the differences need review.

## 0.32.8

- On macOS, Cloud Settings shows account sign-in and Personal Vault connection separately. Sync Center clears an outdated setup prompt after checking the Vault state.
- Cloud Settings picks up the session after sign-in through the connection window. The first Personal Vault check runs automatically after enrollment.
- Fixed a Sync Center freeze when a background Vault check ran with the Retry button focused. Cloud Settings opens after Sync Center closes.

## 0.32.7

- Improved two-way Personal Vault sync between macOS and the browser. Initial setup resumes automatically when writes are allowed, and Sync Center explains temporary write pauses.
- Fixed a sync crash with an empty host list. Improved conflict details and recovery of Personal Vault views.
- Browser sign-in uses the configured Cloud endpoint. The updater shows download progress and retains the official feed result when GitHub is unavailable.

## 0.32.6

- When you sign back in to Cloud, an already connected Personal Vault keeps its last applied revision and resumes syncing from it.

## 0.32.5

- Community automatically downloads the published DMG, checks its SHA-256 digest, and opens the downloaded image from the update panel.

## 0.32.4

- Set up Personal Vault auto-sync in the current Cloud session. When Keychain already has the key, no password is required.
- Sync Center shows when Personal Vault needs setup or is awaiting its first check.
- Removed redundant Keychain requests when saving data and restoring the Cloud session.

## 0.32.3

- Fixed a UI freeze during Cloud sign-in and saved-session restoration.
- The legacy-profile warning opens its details on click and can be dismissed from the sidebar.

## 0.32.2

- Selective Remote checks GitHub for stable releases at launch and every five hours and shows available updates in the app.
- Updates from the publisher-verified channel can be installed in the app. Community builds link to the GitHub release for manual installation.

## 0.32.1

- Collapse Cloud Services and Workspace independently. The sidebar remembers both settings.
- Connections Only shows a flat, searchable list of Personal or Team hosts.
- Double-click a host to connect. Temporary connection fields for the selected Team Host are preserved until the session starts.

## 0.32.0

- **Selective Remote Cloud** — 0.32 candidate: work with connections on Mac and in the browser; local use without an account remains available.
- **Personal Vault** — Hosts, Credentials, and Snippets are encrypted on the device and synced across trusted devices.
- **Team Vaults** — share Hosts, Credentials, and Snippets with roles, invitations, and device admission.
- **Find Hosts faster** — use the persistent Host Shelf, nested folders, search, sorting, and scope aware Host moves.
- **Daily work** — Sync Center and notifications, improved SSH password entry, Jump Host, Snippets, and layouts; Keychain preservation and archive restore remain under verification.

0.32 is not released. V2 remains test-only; real-workflow and official-DMG acceptance are pending. v0.31.0 is available now.

## 0.31.0

- Added full encrypted Selective Remote backups in the `.srbackup` format, including connections, groups, Snippets, settings, and local workspace data.
- Passwords and other macOS Keychain records, along with private SSH and CA keys, can be included only after explicit confirmation and macOS system authentication.
- Session Logs and connection activity are included in a full backup by default; every sensitive category can be disabled before export.
- Archives use AES-256-GCM with a key derived through PBKDF2-HMAC-SHA256 at 600,000 iterations, plus independent integrity authentication for the manifest and every file.
- Restore validates the complete archive first, is blocked while terminal sessions are active, and runs transactionally with rollback of local data and Keychain records on failure.
- Keychain now uses an adaptive layout in narrow windows without clipping its list, actions, or inspector.
- Fixed transparent Help and What's New windows so their content is again shown on an opaque frame regardless of the transparency preference.
- The About Selective Remote window now includes the version, build, app purpose, supported protocols, and project links.
- Completed English localization across SFTP, profile tabs, dates, Devices, Display, Keychain, Connection Center, Forwarding, and dynamic labels, with regression coverage for Russian text leaks in the English UI.
- The Russian and English README files now document full encrypted backup, its security model, and account-free local operation.
- Added regression and security coverage for backup, restore, authentication, rollback, adaptive layout, and localization.

## 0.30.0

- Saved RDP, RD Gateway, SSH, and proxy passwords can now be temporarily revealed directly in profile settings.
- Revealing a saved secret always requires macOS system authentication through Touch ID or the current user's password.
- Revealed passwords are concealed after 30 seconds, profile changes, screen dismissal, or app deactivation; a copied password is conditionally cleared from the clipboard after the same interval.
- Connection Center and the SSH tunnel manager now use adaptive navigation: narrow windows no longer force the list and full detail view to compete for height, and details open as a dedicated screen with a back action.
- SFTP Workspace automatically changes its two file panes from horizontal to vertical when width is constrained and restores the classic side-by-side layout on wide windows.
- RDP and SSH connection editors use compact, horizontally scrollable section navigation instead of a fixed side rail on narrow windows.
- A shared adaptive breakpoint policy uses the actual workspace width and is covered for compact, regular, wide, and 8K sizes.
- Root Snippets groups correctly sort by the latest modification of the group or any child snippet; legacy records without `updatedAt` migrate without data loss.
- Added regression coverage for protected secret disclosure, clipboard clearing, adaptive layouts, 8K width, group sorting, and backward-compatible decoding.

## 0.29.0

- Added local Session Logs for SSH and Local Terminal with search, filters, retention settings, safe redaction of known secrets, and readable wrapped output.
- SSH profiles can explicitly use Mosh for interactive Terminal sessions while keeping OpenSSH for SFTP, tunnels, and diagnostics.
- Mosh reuses the profile authentication method, keys, host-key policy, Jump Host, and proxy during SSH bootstrap; automatic or fixed UDP ports and a custom `mosh-server` path are supported.
- The Mosh client is discovered in standard Homebrew and MacPorts locations and in `PATH`; when missing, the app shows installation guidance without modifying the system.
- Existing profiles continue to use SSH, while Smart Reconnect does not duplicate Mosh's built-in recovery after network changes.
- SSH Workspace can now create SSH, Mosh, Telnet, and Serial tabs with shared themes, History, Snippets, split/grid layouts, and Session Logs.
- Telnet and Serial connections are regular saved profiles under Connections; the sidebar item remains named SSH, and the affected screens include complete English localization.
- Telnet uses a bundled minimal protocol helper with IAC negotiation and an explicit warning that its traffic is not encrypted.
- Serial automatically discovers `/dev/cu.*` devices and supports baud rate, data bits, parity, stop bits, and hardware or software flow control.
- The Terminal Transport Helper is bundled in the DMG, validated as a portable binary, and signed with the app; existing saved workspaces remain backward compatible.
- Automatic History command capture is disabled for Telnet and Serial so interactive authentication input cannot be mistaken for commands; Session Logs still capture transport output only.

## 0.28.0

- Snippets now use typed Targets with Local Terminal support while preserving backward compatibility with existing SSH snippets.
- Fixed snippet creation in the currently open group; the library root correctly creates an ungrouped snippet, and the group remains manually editable.
- Added name/modified-date sorting with ascending and descending direction at the Snippets root and inside groups.
- Unified the Snippets icon as `{}` across the sidebar, SSH, and Local Terminal.
- Aligned the Local Terminal toolbar with SSH in size and composition, adding focus mode and an additional-actions menu; global appearance now lives under `…`.
- Expanded Terminal Color Schemes with eight complete light and dark palettes including full ANSI colors.
- Manual update downloads now use a native DMG save-location picker, and user-selected files are retained after installation.
- Update settings now include a persistent automatic DMG download folder with an option to return to the app-managed internal folder.
- Settings stays open during update checks, downloads, SHA-256 verification, and installer preparation while showing operation stages and progress.
- Added regression coverage for target migration, current-group creation, sorting, toolbars, themes, and the update workflow.

## 0.27.0

- SSH profiles and groups now support ordered Startup Snippets: add up to eight Snippets, reorder them, and run the sequence after the shell prompt appears.
- A single Startup Snippet remains backward compatible; sequences reuse the existing SSH runtime instead of introducing a second execution engine.
- Improved checkbox contrast in the light theme, including connection settings and SFTP POSIX permissions.
- History/Snippets now use one full-size Inspector in SSH single/split/grid, the SSH profile terminal under Connections, and the local Terminal.
- Added regression coverage for Startup Sequence, Inspector UX, and checkbox contrast.

## 0.26.0

> **Important after updating — Merge Passwords.** If you already have saved SSH/RDP passwords, open **Keychain** and click **Merge Passwords**. Selective Remote performs a one-time migration from the old per-profile macOS Keychain items into one protected unified Vault. macOS may still request access to some legacy items during the first migration because the app must read each old secret once. After migration, future builds use a single Vault item, preventing update-time storms of Keychain prompts across large profile collections. The decoded Vault is cached only in process memory and disappears when the app quits.

- Fixed Group inheritance editing: shared SSH group values are now always editable, while inheritance switches only control whether the current profile applies each group value.
- Fixed Merge Passwords migration: removed Keychain `-50` by using a valid two-stage legacy lookup, and inaccessible legacy items no longer abort migration of the remaining credentials.
- Added Edit to the host context menu; it jumps directly to Connections → General for the selected profile from any workspace.
- Startup Snippets, Terminal Variables, and Group inheritance now have a dedicated visible Automation tab in SSH profile settings; profiles without a group get an explicit setup hint.
- Added a unified Keychain Vault for RDP/SSH/Proxy/Forwarding passwords: after the first authorization, secrets are read from one Keychain record and cached only in memory until the app exits, preventing a storm of per-profile prompts after ad-hoc updates.
- The Keychain screen now includes a one-time Merge Passwords action that batch-migrates existing per-profile records into the unified Vault.
- Added Host Insights on top of Server Context: hostname, uptime, load average, RAM, root disk, available updates, listening ports, and logged-in users, using live data from the remote Linux host with quick diagnostic commands.
- Terminal autocomplete is now context-aware: it understands the current command argument and `sudo`, and combines history, favorites, Snippets, Server Commands, systemd services, and Docker/Podman containers from the active host.
- SSH profiles now support Startup Snippets with Disabled, Ask, and Automatic modes plus a separate option for running after Smart Reconnect.
- Added safe Terminal Variables: built-ins `${HOST}`, `${USER}`, `${PORT}`, `${PROFILE}`, `${GROUP}`, `${OS}`, `${OS_ID}` plus user variables; names resembling PASSWORD/TOKEN/SECRET/API_KEY are intentionally rejected so secrets stay in Keychain.
- SSH groups can now inherit selected settings independently: username, port, Jump Host, keepalive, Startup Snippet, and variables, while each profile can override individual fields.
- Added Named Workspaces for SSH and Local Terminal, preserving tabs, order, split/grid layout, connections or working directories, and the complete individual appearance of every pane.
- Named Workspace loading is deliberately safe: it is available only when terminal sessions are stopped, restores a disconnected structure, and never starts SSH connections automatically.
- Added regression coverage for Host Insights, context-aware autocomplete, Startup Snippets, variables, group inheritance, persistence, and safe Named Workspace restoration.

## 0.25.0

- The Snippets panel in local and SSH terminals no longer closes after running or inserting a snippet; it stays open until the user explicitly closes it.
- Manual update checks now stay entirely inside Settings: the window no longer loses focus to a main-window alert, and progress/result are rendered inline.
- Local Terminal right-side controls now match the SSH toolbar's visual scale.
- Every local and SSH tab now has complete individual terminal appearance settings: the full theme catalog with the same preview, font, size, line height, cursor, syntax highlighting, padding, and custom palette.
- Individual appearance is persisted by the tab's stable UUID, restored with the Terminal Workspace, and can copy the current global terminal appearance in one click.
- Added regression coverage for Snippets persistence, update-window locking, local toolbar sizing, and per-pane themes.
- Fixed single-monitor fullscreen RDP on macOS: native menu/title-bar controls are reachable again at the top edge, while the hidden SDL probe separately subtracts only the top safe-area/menu-bar inset from the negotiated remote desktop height so the Windows taskbar stays visible.

## 0.24.0

- Added custom connection tags: a profile can have multiple tags with creation, assignment, global rename, deletion, search, and compound filtering.
- The connection catalog can now switch between list and compact grid views; the resizable sidebar fits more profile cards per row.
- Added Touch ID App Lock on launch, wake, minimize, inactivity, or manually with `⌘⇧L`.
- Fixed a Swift 6 LocalAuthentication crash after successful Touch ID by moving authentication to safe `async/await` handling that resumes on MainActor.
- Closed App Lock bypasses through the separate Settings window, Session menu, menu-bar extra, and `⌘T`; disabling protection while locked now requires system authentication.
- Added a local RDP and SSH connection activity log with filters, search, and clearing; it stores no passwords, keys, commands, or terminal contents and redacts potential secrets from errors.
- Kept the existing Support Project destinations in the Help menu without subscriptions or paid plans.
- Added a dedicated CI workflow for safe ARM64 test DMG builds without creating a tag or production release.

## 0.23.0

- The Snippets library now has a group root, back navigation, persisted folder selection, and list/grid presentation modes.
- Fixed the library collapsing after an empty-area click by removing its dependency on unstable `List(selection:)` behavior and forced first-item selection.
- Snippet-to-group relationships now use a stable `groupID`; existing commands and targets migrate automatically without data loss.
- The in-terminal Snippets panel adds Run Here, Insert Without Running, and Copy Command while keeping execution on assigned targets.
- The existing global remote Terminal is now named SSH, while a new Terminal section launches the current user's local login shell.
- Local Terminal supports up to eight tabs, a per-tab working directory, history, themes, Snippets, and the native `⌘T` shortcut.
- The PTY runtime now supports a working directory without changing the application process directory.
- Added a native Settings window with Appearance and Updates sections, installed/available version status, release history, manual checks, and automatic check/download controls.
- Theme, text size, and density now apply to Help, Settings, and What's New; transparency affects the backdrop without dimming controls and text.
- Added migration, persistence, PTY, SwiftUI, and browser regression coverage for the new model.

## 0.22.6

- Added a global Snippets library shared by all Terminal workspaces and SSH profiles.
- A snippet can target up to eight saved SSH hosts; existing templates migrate without data loss.
- Snippet execution reuses an active SSH session or connects the required target and sends the command once the shell is ready.
- Added groups, search, create, edit, duplicate, move, and reliable snippet deletion.
- Added double-click, Enter, and context-menu execution plus inline creation inside empty groups.
- The global library now reports per-target delivery state and can manually disconnect the related SSH sessions with confirmation.
- The in-terminal Snippets editor now supports assigning multiple targets.
- Added migration, persistence, bridge, and browser regression coverage for global Snippets.

## 0.22.5

- Fixed application crashes during Server → Server and Server → Mac drag-and-drop in release builds.
- Internal SFTP drag-and-drop no longer reads string payloads through the problematic NSItemProvider data callback.
- String drag payloads are now loaded through an NSString/object representation compatible with the Xcode 16.2 production build.
- The fix was validated using a DMG built by GitHub Actions with the same toolchain used for production releases.

## 0.22.4

- Fixed an application crash when dragging files between two SFTP servers.
- Moved NSItemProvider callbacks completely out of MainActor-isolated SwiftUI views into a dedicated non-actor bridge.
- Drag-and-drop handling now hops back to MainActor only after Foundation has delivered a Sendable value.
- The fix also covers Mac ↔ Server and Server → Mac file transfer paths.
- Added runtime regression tests for asynchronous NSItemProvider delivery and actor isolation.

## 0.22.3

- Fixed an application crash when dragging files between two SFTP servers.
- Fixed NSItemProvider callback actor isolation so drag-and-drop safely switches to MainActor before accessing the SFTP Workspace.
- Added a regression test protecting Server → Server drag-and-drop from this crash.

## 0.22.2

- Stabilized the SFTP Workspace lifecycle and transfer cancellation when panes are disconnected or closed.
- Fixed shared OpenSSH ControlMaster lifecycle management across multiple SFTP panes.
- Deleting an SSH profile now also removes its stored proxy credentials.
- Connection Center now operates on real SFTP Workspace panes and supports opening, disconnecting, and reconnecting individual panes.
- Fixed Mac ↔ Server and Server ↔ Server drag and drop.
- Stabilized SFTP layout after Transfer Queue updates and constrained expanded transfer history to a scrollable area.
- Removed the legacy single-session SFTP runtime, legacy observers, and obsolete SFTPBrowserView; AppModel.sftpWorkspace is now the single SFTP runtime source of truth.
- Removed the stale default tag from the Release workflow; the release version must now be supplied explicitly.
- RDP monitor topology and hot-plug behavior were intentionally left unchanged.

## 0.22.1

- Fixed fullscreen multi-monitor RDP recovery when physical displays are connected or disconnected: Selective Remote now performs a controlled reconnect with the currently available selected monitors instead of leaving stale, stuck, or jumping windows.
- Preserved the primary display and virtual monitor order across hot-plug changes: a `Mac – HP1 – HP2` layout now remains `Mac – HP2` after the middle monitor is disconnected even when macOS reassigns local display coordinates.
- Added a temporary application-scoped CoreGraphics alignment for conflicting local display layouts; the user's persistent macOS Displays configuration is not changed.
- Fixed the MacBook clamshell scenario so RDP rebuilds on the remaining external displays without the previous `SDL:Invalid display` failure.
- Reduced the delay before RDP recovery after an external monitor is disconnected, and restored the full saved monitor layout automatically when a selected display returns.
- Fixed Dynamic Window mode: SDL monitor probes no longer cancel startup and dynamic resolution follows window resizing.
- Improved handling of expected RDP termination during monitor reconfiguration and connection error reporting; a user-requested disconnect does not trigger Smart Reconnect.
- Added regression coverage for monitor hot-plug, clamshell, monitor ordering, Dynamic Window, and Smart Reconnect.

## 0.22.0

- Added a new global SFTP Workspace with two independent panes; each pane can show this Mac or a separate SSH/SFTP server.
- SFTP inside an SSH profile now uses the same multi-server Workspace: the current host opens automatically and the opposite pane can switch from the Mac to any saved or temporary SFTP server.
- Added independent SFTP tabs and quick server switching per pane.
- Added Server → Server copies through a safe temporary staging copy on the Mac without passing credentials directly between servers.
- Restored selection and multi-select, context actions, navigation, sorting, filtering, properties, and permissions inside SFTP Workspace.
- Added drag and drop between server panes and between local and remote panes.
- Transfer Queue now shows real transfer stages, bytes, percentage, speed, and ETA, with pause, resume, cancel, and retry controls.
- Server → Server transfers show two-stage A → Mac → B progress.
- Added Terminal Smart Links and SSH Agent Forwarding support; Agent Forwarding is disabled by default.

## 0.21.16

- Added a live Terminal theme preview: hovering a theme updates only the enlarged preview, while the real terminal theme is applied only on click.
- Command suggestions are now fully keyboard accessible: Arrow keys select a suggestion, Enter applies the selected item, and Tab accepts the selected or first suggestion.
- Improved suggestion recovery after shell Tab completion, Backspace/Delete, and readline redraws so fixing a typo no longer requires retyping the whole command.
- Added configurable shell syntax highlighting for commands, options, strings, paths, variables, numbers, operators, and comments.
- Syntax highlighting can target only the current command or all shell command lines in the visible terminal viewport; previous commands can be dimmed and command names can be bold.
- Syntax colors follow the active terminal theme by default, with an optional persistent custom syntax palette.
- Full-viewport highlighting scans only visible xterm rows and does not modify PTY/SSH input, remote output, or server-provided ANSI colors.
- RDP, SFTP, Forwarding, privacy preflight, and other network runtime behavior were not changed in this release.

## 0.21.15

- Expanded Terminal appearance to 26 themes with compact SwiftUI previews, search, All / Dark / Light / Favorites filters, and persistent favorites.
- Custom terminal colors are now stored separately and survive switching to built-in themes while all existing theme identifiers and saved settings remain compatible.
- Added Known Host → SSH Profile creation for concrete known_hosts entries, including multi-address selection, port extraction, authentication selection, and duplicate detection. Hashed, marker, and wildcard entries are intentionally not converted, and ~/.ssh/known_hosts is never modified by profile creation.
- Fixed an application crash after granting camera or microphone permission in local diagnostics by safely bridging TCC callbacks back to MainActor before updating UI state.
- RDP fullscreen/Retina/multi-monitor/topology, native privacy preflight, SFTP runtime, and Forwarding runtime were not changed in this release.

## 0.21.14

- Minor improvements to the built-in help and the application's system menu.
- RDP, SSH, Terminal, SFTP, and Forwarding runtime behavior was not changed in this release.

## 0.21.13

- Completely refreshed the SSH profile editor in Connections with a modern header, vertical navigation, quick facts, and a responsive Mac → Jump Host → SSH server route summary.
- Split SSH settings into General, Authentication, Route, and Security while keeping Terminal, SFTP, and Tunnels as full-size workspaces without a cramped side inspector.
- Terminal Focus mode now exposes a permanently visible Restore Interface button instead of hiding the action in the ellipsis menu.
- Terminal Grid can now be selected and persisted with no open terminals; an empty grid immediately presents four SSH cells with a clear add-pane action.
- Fixed the top of the sidebar when an update and active sessions or tunnels are shown together: the Selective Remote title and update notice no longer collapse into narrow vertical columns.
- Added regression coverage for the modern SSH UI, independent workspaces, empty Grid, Focus mode, and stable update-notice layout.
- RDP fullscreen/Retina/multi-monitor/topology, system SSH/PTY, SFTP service, and Forwarding launch logic were not changed in this release.

## 0.21.12

- Performed a safe repository cleanup without changing user-facing application behavior.
- Removed the unused legacy Independent SSH tunnel view; the global Forwarding section continues to use the current Forwarding Manager.
- Redirected tunnel regression tests to the active Forwarding Manager while preserving Profile/Independent and double-click start coverage.
- Removed obsolete temporary materials: the emergency Retina patcher, its README, and two unused legacy screenshot versions.
- RDP fullscreen/Retina/multi-monitor/topology, SFTP runtime, and the active Forwarding runtime were not changed in this release.

## 0.21.11

- Completely refreshed the RDP profile editor in Connections with a modern profile header, vertical section navigation, quick facts, and a responsive connection summary.
- Existing working RDP settings continue to use the established logic: displays, RD Gateway, devices, folders, security, and the bottom connection bar were not rewritten.
- Added a persistent Description field to RDP profiles for purpose or connection notes.
- Preserved backward compatibility: existing profiles without Description decode with an empty value and require no migration.
- Selective Remote profile export and import preserve the new Description field.
- SSH profiles continue to use the existing interface.
- Added regression tests for legacy-profile compatibility and Codable/export-import round trips of Description.
- RDP fullscreen/Retina/multi-monitor/topology runtime, SFTP, and Forwarding were not changed in this release.

## 0.21.10

- Fixed Camera and Microphone permission diagnostics: System Check now distinguishes the main-app state from the last known privacy markers produced by real RDP Session runs, without reading TCC.db or triggering hidden permission prompts.
- System Check gained a Selective Remote readiness summary, SSH / RDP / Camera / Microphone / Updates health states, a Problems Only filter, and safe actions without automatic remediation.
- A one-time quiet post-upgrade check now verifies critical packaged components and the update feed after a real upgrade; it does not start SSH/RDP, Touch ID, or Camera/Microphone permission requests and only alerts for meaningful problems.
- The Diagnostics version card now opens the built-in release history, and What's New also shows the installed internal build number.
- Connection Center gained a single Reset action for search, filters, sorting, and column customization.
- Removed the deprecated NSRunningApplication activation option used on macOS 14.
- Fixed Swift 6 compatibility for the new Diagnostics System Check in GitHub Actions.
- README.md and README_EN.md now use current Connection Center and Forwarding Manager screenshots.
- RDP fullscreen/Retina/topology, SFTP runtime, and Forwarding runtime were not changed in this release.

## 0.21.9

- Added a permanent `Help → What's New…` command: release history can now be opened at any time, and a newly installed version is shown once automatically after an upgrade.
- Update Experience 2.0 now presents clearer update stages, the last successful check time, and bundled release history so installed notes remain available without GitHub access.
- Connection Center gained clickable summary cards, a separate state filter, persisted filters and sorting, configurable column visibility, and additional context actions.
- Terminal Workspace gained output search with `⌘F`, match navigation, keyboard tab switching, and double-click tab renaming.
- Keychain gained search and sorting across SSH IDs, saved SSH passwords, Known Hosts, and SSH CAs without changing the existing Inspector.
- Diagnostics Center gained a System Check section with safe preflight checks for the app, SSH, Keychain, Touch ID, macOS permissions, FreeRDP helpers, and the update feed without starting real RDP/SSH sessions or reading secrets.
- Preserved macOS 14.0 compatibility for configurable Connection Center columns and fixed Keychain search/sort compatibility with the Swift compiler used by GitHub Actions.
- Added regression tests for Update Experience, Connection Center, Terminal, Keychain, and Diagnostics; the 0.21.9 functional build passed the full CI workflow.

## 0.21.8

- The What's New button now opens a native Selective Remote window instead of sending the user to GitHub.
- Release history shows every skipped version between the installed and available versions, ordered from newest to oldest.
- Added loading, retry, and error states; the window remains readable when several releases were skipped.
- Added a separate `CHANGELOG_EN.md`; the application selects RU/EN release-note sources from the interface language and falls back to the other language when the preferred source is temporarily unavailable.
- The update manifest now includes separate RU/EN release-history URLs while preserving `releaseNotesURL` for compatibility with older application versions.
- Added regression tests for skipped-version filtering, release ordering, and localized history-URL decoding.

## 0.21.7

- Finished the application text-size work: Small / Normal / Large / Very Large now use four clearly distinct native point sizes without scaling the whole window or interfering with Retina/DPI.
- Improved Keychain: selected rows use system contrast for icons, and SSH IDs, certificates, passwords, and Known Hosts use more consistent Russian localization.
- Refined Diagnostics Center: user-facing labels and states were localized, content width is bounded on wide windows, while the technical Raw Report remains a separate diagnostic format.
- README.md and README_EN.md were synchronized and rewritten as current product documentation instead of a stack of historical release notes; RDP, Terminal Workspace, SFTP, Forwarding, Connection Center, Diagnostics, and Keychain are described in one structure.
- Added regression tests for text sizing, persistence, selected-state contrast, Diagnostics Center, and the current English documentation structure.

## 0.21.6

- Fixed fullscreen RDP on Retina and multi-monitor macOS configurations: the remote desktop no longer occupies only part of the screen, the correct 1× SDL framebuffer is preserved, and true fullscreen is restored.
- Fixed built-in MacBook display geometry: the Windows taskbar stays fully visible and the native macOS menu bar can again appear at the top edge.
- Fixed manual RDP monitor layouts: displays snap exactly to neighboring edges and saved micro-gaps are normalized before FreeRDP starts.
- Text-size settings now visibly affect the macOS interface; selected-item contrast in Keychain was improved.
- Diagnostics Center received improved Russian localization, adaptive layout, and better runtime-state presentation on wide windows.
- README was simplified: detailed history for older 0.21.x releases was moved from the top of the document to CHANGELOG.

## 0.21.5

- Updated the update mechanism: checks at launch and roughly every five hours, a new-version indicator, unobtrusive system notifications, and optional automatic download.
- Added user-confirmed DMG installation with progress, SHA-256/codesign/bundle-id validation, safe rollback, and restart without sudo; when the application directory is not writable, a manual Finder flow is used.
- Audited RU/EN localization for key user-facing areas and dynamic states.
- Added native appearance settings: System/Light/Dark, text size, and interface density; terminal themes are preserved and organized.
- Diagnostics Center was upgraded to a structured interface with search, sections, and Raw Report while keeping Copy/Export diagnostics safe.
- Forwarding route diagrams became adaptive: narrow inspectors switch to a vertical layout without mandatory horizontal scrolling.
- Added regression tests for update-notification policy.

## 0.21.4

- Improved Forwarding route diagrams: route nodes are wider and text can scale so IPv4/IPv6 endpoints and ports are not clipped.
- Local tunnel Destination can become confirmed green from real OpenSSH events after traffic reaches the local port and no later `connect failed` appears.
- Destination shows an error for `open failed: connect failed`; before the first real request the destination remains unknown.
- SSH tunnel logging now uses `LogLevel=DEBUG1` to expose listener creation, real forwarding attempts, and channel-open failures.
- Added a safe runtime summary at the beginning of the tunnel log: mode, ownership, bind, destination, SSH endpoint, auth type, Jump Host/Proxy, KeepAlive, and the last error — without password/passphrase data.
- Forwarding diagnostics now include local-listener confirmation and Destination state derived from the OpenSSH log.
- Added regression tests for Local forwarding runtime evidence and detailed DEBUG1 logging.

## 0.21.3

- Fixed unstable selection in Forwarding Manager: a single click reliably selects Profile and Independent tunnels while double-click still starts a stopped tunnel.
- Fixed an endless focus loop in the Command History & Suggestions panel when switching active Terminal panes in split/grid layouts.
- Programmatically hiding history from the previous Terminal pane no longer steals focus back; manually closing history still returns focus to the current terminal.
- Preserved Forwarding context actions and Terminal Grid fixes from 0.21.2.
- Added regression tests for tunnel selection and Terminal pane switching with history open.

## 0.21.2

- Connection Center gained column sorting and context actions for runtime connections.
- Forwarding Manager restored double-click start for stopped tunnels and added context menus for Profile and Independent tunnels.
- Manual Terminal disconnect is no longer reported as `Exit code 255`; Disconnect remains a normal state and does not trigger Smart Reconnect.
- Fixed a race in the Command History & Suggestions panel when moving between active split/grid terminal panes.
- Fixed clipped summary-card labels in Connection Center and Forwarding Manager.
- Reconnect in an existing Terminal pane now reconnects to the same server; choosing another server remains a separate action.
- Empty Terminal Grid cells now have a `+` button for quickly creating a new SSH pane.
- Server Commands 2.0 gained All / Active / Inactive filtering, active-service sorting, and an aligned search field.
- Added regression tests for the new Terminal/Grid, Connection Center, Forwarding, and Server Commands scenarios.

## 0.21.1

- Added Connection Center — a unified view of real runtime RDP, Terminal, SFTP, Profile Forwarding, and Independent Forwarding connections with state, uptime, inspector, and actions.
- Reworked Forwarding into Forwarding Manager 2.0 with separate Profile/Independent ownership, inspector, logs, and Local / Remote / Dynamic route diagrams that show Jump Host and proxy only when actually used.
- Terminal Workspace 2.0 received clearer active tab/pane state, runtime states and uptime, quick reconnect, duplicate-with-connect, and stronger Broadcast Input indication.
- Added Smart Reconnect with bounded attempts and backoff for temporary network failures; manual disconnect does not auto-reconnect and Touch ID is not repeatedly requested.
- Server Commands 2.0 now builds commands from real remote discovery for systemd, logs, networking, disks, Docker/Podman, and other available tools using the existing Terminal/SSH session.
- Quick Connect 2.0 understands `user@host`, `user@host:port`, and ssh commands, and supports recent targets, auth mode, SSH ID, Touch ID Key, ssh-agent, Jump Host, and Save as Profile.
- Added Diagnostics Center 2.0 with safe Copy Diagnostic and Export Diagnostic for application runtime state; passwords, passphrases, Keychain secrets, and proxy secrets are excluded.
- Updated README.md and README_EN.md and added anonymized Connection Center and Forwarding Manager 2.0 previews.
- Expanded regression tests for runtime scenarios, reconnect, Server Commands, Quick Connect, and safe diagnostics.

## 0.20.18

- Fixed starting SSH tunnels by double-click in Forwarding.
- Fixed double-click for both independent tunnels and tunnels attached to a saved SSH profile.
- A single click still only selects a tunnel.
- Double-click starts a stopped tunnel without breaking selection state.

## 0.20.17

- Fixed repeated Touch ID requests after connecting SSH in Terminal Workspace.
- Background Server Commands discovery no longer asks for approval again after the active SSH session is already authorized.
- Server context survives navigation between application sections and is reused when returning to Terminal.
- A real reconnect asks for Touch ID once again, without an extra request for server context.
- Authorization remains isolated between different Terminal tabs and SSH connections.
- Command History & Suggestions was moved to a dedicated Terminal toolbar button.

## 0.20.16

- Fixed server-context retrieval for the active tab and Terminal Workspace pane.
