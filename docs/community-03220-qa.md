# Community 0.32.20 · desktop integration checkpoint

29 December 2026 · **PARTIAL** · Working branch only. No DMG has been qualified from this integration. The intended target is Apple silicon on macOS 15 or newer. The [published 243](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.19-preview.243) and [Stable 213](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.17) are unchanged.

## 29 December 2026 · Community 251 and Test 252

**FAIL on Community 249.** On 28 December [attempt 2](https://github.com/PastFly/Selective-Remote/actions/runs/52315206168/attempts/2) ran [69a78b3](https://github.com/PastFly/Selective-Remote/commit/69a78b3fce70fe5055c6fee236850fdcadfe7a25) on macOS 15 ARM64 with Xcode 16.2 and Swift 6.0.3. Swift reported two issues across 1,214 tests. The rendered tunnel card geometry passed. Two source checks still expected the previous English string syntax and title scaling. The job stopped before sealing, packaged Jump and launch checks. No artifact was produced.

**PASS on local fixtures.** The [updated checks](https://github.com/PastFly/Selective-Remote/commit/b7afdadf1d04973630f760b172fe048725e25860) exercise the formatter used by all three count labels with `of 3 total` and `из 3 всего`. Connection Center retains its two-line and scaling checks. Forwarding Manager checks vertical expansion and rejects a forced single line on the summary title itself. The existing geometry test is unchanged.

The [tested revision](https://github.com/PastFly/Selective-Remote/commit/94a1b4066864f690921d0fd202fb651db91e9345) passed 10 targeted Swift tests in a separate local test home on macOS 26.6.2 ARM64. The rendered test covered both grid minima in English and Russian, light and dark. Five packaging metadata tests, shell syntax and workflow lint passed. The [new reservations](https://github.com/PastFly/Selective-Remote/commit/52c2ce1ad628b041909c2fa92514fdf8d46b6a54) retire build numbers 249 and 250.

**NOT RUN on an installed 251.** Keep the full hosted run, sealed package verification and Finder acceptance separate from these local results. The earlier installed-app evidence below belongs to 243.

## Code and evidence

| Checkpoint | Result | Scope |
|---|---|---|
| [Main](https://github.com/PastFly/Selective-Remote/commit/05609ae4ede8a6ccfde048dac88bce2220e52ac1) through [247](https://github.com/PastFly/Selective-Remote/commit/70d339a3e2992e28faa10f4b9c933e908a437d65) | PARTIAL | Source ancestry includes Local Network recovery and Cloud startup prompt handling. Builds 247 and 248 remain separate. No package result is transferred to this branch. |
| [Desktop audit](https://github.com/PastFly/Selective-Remote/commit/8fa00e7a200618e1cfdd95a7badce193c61d522e) | PASS on fixtures | 345 targeted Swift tests at that revision. RDP diagnosis distinguishes a graphics failure from a later reconnect. Quick Connect and folder ordering have regression coverage. Cloud session checks share refusal state. The cause of the Windows graphics error remains unresolved. |
| [Queue and retry](https://github.com/PastFly/Selective-Remote/commit/cd7bdae44ceca15db892004d41108ac5734cb773) | PASS on fixtures | Prior coverage includes rejected batch operations, stalled progress checks, cancellations, independent edits and path reservations across tabs. |
| [SFTP editor and folders](https://github.com/PastFly/Selective-Remote/commit/a4ce8166ae72c0368b2694db485df56c7a03c0af) with [249 and 250 metadata](https://github.com/PastFly/Selective-Remote/commit/1572dcd0c2b0d5dbac963aeb6a3ecc420ab69cda) | PASS on fixtures | 70 targeted Swift tests, 5 packaging metadata tests and a shell syntax check. Synthetic SwiftUI editor in English and Russian, light and dark. Local macOS 26.6.2 ARM64, Swift 6.4.2, OpenSSH 10.3p1. |
| [Editor retry](https://github.com/PastFly/Selective-Remote/commit/0e6ca4d67774118da032c2a8278c797f47bf38e9) | PASS on fixtures | One additional test through the editor model and local OpenSSH. A rejected WRITE leaves the draft open. A second save without hard link support replaces the explicitly edited file and preserves mode 0600. Only the test changed. |
| Package and CI | PARTIAL | Community 249 stopped in Swift tests. Community 251 and Test 252 are the current build settings. |
| Installed application | NOT RUN | No installed-app result for this revision. Previous package tests cannot establish acceptance of these bytes. |

The broader and narrower test sets overlap. Counts are tied to each checkpoint and must not be added together. This branch has no Cloud service rollout.

## Reproducing the SFTP checks

Use a disposable test profile. The SFTP fixtures connect the system client and server through local pipes with `-D`. They use temporary data and require no server account. The SwiftUI check renders offscreen. The following targeted commands do not package an app.

```sh
swift test --no-parallel --disable-automatic-resolution --filter 'sftpEditor|sftpDirectorySafe|sftpIntegrity|sftpProgressProbe|releaseMetadataStaysSynchronized'
python3 -B -m unittest discover -s scripts/tests -p 'test_community_dmg_metadata.py'
bash -n scripts/build_app.sh
```

- [Editor saves](../Sources/SelectiveRemote/SFTPEditorSave.swift) recheck remote content, POSIX mode, owner and group before publishing a staged edit. Review [editor tests](../Tests/SelectiveRemoteTests/SFTPEditorSaveTests.swift) and [UI tests](../Tests/SelectiveRemoteTests/SFTPEditorRenderedTests.swift). Save through the editor again after an error. A stale queue entry cannot replay the old text.
- [File transfers](../Sources/SelectiveRemote/SFTPTransferDestination.swift) need server support for hard links to create files without overwriting existing names. Explicit replacement requires rename support. Unsupported operations fail without a direct write to the destination. [File tests](../Tests/SelectiveRemoteTests/SFTPTransferDestinationTests.swift) cover server refusal and interrupted transfers.
- [Folder tests](../Tests/SelectiveRemoteTests/SFTPDirectoryPublicationTests.swift) cover conflicts, symlinks, modes and interruption. New directories are populated one file at a time. Existing directory trees are never replaced. An interruption can leave a partial tree or temporary files. Inspect the destination before retrying.
- A separate writer can still change a path after the last check. Ordinary Replace compares the visible listing. The text editor also compares the original bytes. SFTP does not provide a conditional rename tied to that comparison. Replacing a file changes its inode. Extended ACLs, metadata outside the verified POSIX fields and other hard links are outside the preservation guarantee.

## Follow-up on the installed Community 243

We used the [published source](https://github.com/PastFly/Selective-Remote/commit/deafb0cbf618d6db81f6aa0db1271fd3e1230dba) and verified the 0.32.19 (243) image against SHA-256 `f6f564a659282e8aec122027290c2fe54713b2e930a2b8e6533b6e678281f3a5`. Both runs used Finder in the same macOS 26.6.2 ARM64 guest with synthetic profiles, pinned SSH host keys and an isolated loopback fixture. The original guest application, preferences and storage were restored after each run. Gatekeeper stayed enabled. The input image had no quarantine attribute, so these runs do not establish browser first-launch behavior.

| Installed workflow | Result | Observation |
|---|---|---|
| Local SSH forwarding | PASS | The listener was absent before Start, returned the expected test payload through SSH and disappeared after Stop. |
| Jump host and tabs | PASS | A second SSH handshake and terminal response succeeded over a forwarded channel. After switching tabs and returning, the selected remote session answered again. Explicit exit closed the channels. Both logical endpoints ran on the fixture. |
| Worksets | PASS | Created, renamed, edited membership, starred, duplicated, sorted and deleted a copy. Preview did not connect. After quitting and reopening in Finder, both sets, the selected duplicate and name ordering matched the saved state. |
| Quick Connect | PARTIAL | Toolbar search, arrow keys and Return opened a workset preview. The guest did not confirm the keyboard shortcut. When switching hosts, Terminal and SFTP sometimes needed a second selection because the first opened the remembered tab. |
| Inspector snippets | FAIL | One click inserted a controlled command and Return ran it. Double-click ran it and left a second copy in the input line. The next Return submitted it again. A separate context-menu invocation was inconclusive. |
| Profile export | PASS | The password-free, key-free export contained two expected profiles and no populated credential fields or private-key marker. The file still includes readable connection metadata. This check does not cover a full backup. |
| Full backup and restore | NOT RUN | The full archive includes key material. Live restore remains disabled in this build. Neither action was performed. |

## Source fixes after 243

The combined [desktop source](https://github.com/PastFly/Selective-Remote/commit/14d1da6fb9814bafa6cec84bc8defc0c746e6202) passed **29 targeted Swift tests** in a separate local test home. **17 Node tests** passed on the same terminal resources. These are fixture results. No installed build contains these changes yet.

| Change | Result | Evidence |
|---|---|---|
| [SFTP labels](https://github.com/PastFly/Selective-Remote/commit/19ff608ca7dda8cb4a946f19fcd4d6c1fc947c7e) | PASS | [Rendered picker and sizes](../Tests/SelectiveRemoteTests/SFTPTransferLocalizationTests.swift) cover Russian and English, empty files, transfer counts and preserving the conflict choice. |
| [Quick Connect](https://github.com/PastFly/Selective-Remote/commit/ab0c3c809078d021cc1dbd8b5f4a5f5eec0ff812) | PASS | [Tab tests](../Tests/SelectiveRemoteTests/QuickConnectTabTests.swift) cover explicit selection, repeated SFTP requests, reopening, type changes and rejected actions. |
| [Terminal catalog and forwarding cards](https://github.com/PastFly/Selective-Remote/commit/81bcb79518a1217d2f7fda9a688420c54b8a1e6f) | PASS | [SwiftUI tests](../Tests/SelectiveRemoteTests/TerminalCatalogLanguageTests.swift) cover light and dark rendering in both languages. All 320 original commands, categories, descriptions and keywords matched the previous catalog byte for byte after parsing. English display text was added separately. |
| [Inspector actions](https://github.com/PastFly/Selective-Remote/commit/14d1da6fb9814bafa6cec84bc8defc0c746e6202) | PASS | [Window events](../Tests/SelectiveRemoteTests/TerminalInspectorClickTests.swift) reproduced insert → run → insert before the fix. The fixed inspector emits one action and cancels a pending click on a pane change. [Terminal host tests](../Tests/TerminalResourcesTests/terminal-catalog-language.test.js) cover language switching, multiline completion, variable expansion and explicit execution. The handlers used synthetic input without a shell. |

On the next installed package, repeat the two-host Terminal and SFTP switch in each direction, including a second SFTP tab. Check the keyboard shortcut, context menu, focus and accessibility. Verify that double-click leaves no pending command and that multiline insertion sends no bytes. Run only an explicitly selected harmless test command.

## Final source review for Community 249 and Test 250

The [reviewed revision](https://github.com/PastFly/Selective-Remote/commit/89d5af293fa3298c24db0ada8512f2cbbfacd874) has tree `024ccab7e50bbe93427fffa550f8e2bc281acd0a`. The [diff from main](https://github.com/PastFly/Selective-Remote/compare/05609ae4ede8a6ccfde048dac88bce2220e52ac1...89d5af293fa3298c24db0ada8512f2cbbfacd874) covers 36 commits and 54 files. The only change under `cloud/` is a source contract test. The release workflows and Cloud service are unchanged. This checkpoint adds only documentation to the reviewed tree.

**PASS on isolated fixtures.** On macOS 26.6.2 ARM64 with Swift 6.4.2, 61 targeted Swift tests passed together. Node 26.14.0 passed the 33 macOS Cloud source checks. These results overlap earlier checks. No full-suite or installed-app result is implied.

| Area | What the check established |
|---|---|
| [RDP](../Tests/SelectiveRemoteTests/RDPReconnectTargetTests.swift) | A reused profile ID previously allowed a different destination. Retry now matches the launched route through backoff, wake and manual reconnect. Renaming a profile or changing its display selection alone still permits a retry. Tests used synthetic profiles and diagnostic traces. |
| [Cloud](../Tests/SelectiveRemoteTests/CloudSessionAvailabilityTests.swift) | Simulated cancellation or denial on the second Team session read prevents further automatic reads. A pending Personal poll respects a refusal. An explicit retry can succeed. Detaching an old session cancels that check while the Team worker continues. No system prompt or Cloud service was exercised. |
| [Terminal](../Tests/SelectiveRemoteTests/TerminalInspectorClickTests.swift) | Synthetic window events reproduced a pending click surviving a profile, language or window activity change. Each now cancels it. Single click, double click, pane switching, disconnect and multiline controls passed. No command was sent to a shell. |
| [Rename](../Tests/SelectiveRemoteTests/SFTPManualRenameTests.swift) | Local OpenSSH reproduced a stale destination overwrite. Rename now reserves both names across tabs and checks the current directory listing. Concurrent changes visible in the listing, ambiguous link names, cancellation and unreadable results blocked the operation. An unchanged nested rename succeeded. |
| [Queued folders](../Tests/SelectiveRemoteTests/SFTPQueuedFolderTests.swift) | A replacement directory at the same path previously supplied different data. The queue now rejects a changed root before sending commands. This does not snapshot every descendant or prevent an outside writer from racing the final server operation. |
| [Worksets](../Tests/SelectiveRemoteTests/WorksetSearchTests.swift) and [Quick Connect](../Tests/SelectiveRemoteTests/QuickConnectTabTests.swift) | An explicit SSH address retains the connection choice even when a set has the same name. Plain titles open a preview. Stale tab selections are rejected on protocol changes. |
| SSH and keyboard | PARTIAL. [Argument checks](../Tests/SelectiveRemoteTests/SSHServiceTests.swift) covered reverse and dynamic loopback forwarding. Live reverse forwarding requires a server accepting remote listeners. The existing fixture supports direct channels only. Live SOCKS, shortcut delivery and inspector context menu actions remain unverified. |

To reproduce the final subset, use a disposable test home and build directory, no SSH agent, no saved accounts and no running app.

```sh
swift test --no-parallel --disable-automatic-resolution --jobs 4 --filter 'RDPReconnectTargetTests|smartReconnectUsesBoundedBackoff|smartReconnectClassifiesRDPTransportFailures|smartReconnectIntegrationContract|RDPGraphicsFailureTests|CloudSessionAvailabilityTests|inboundCheckRemembersLateRefusal|inboundCheckPropagatesKeychainRefusal|terminalInspectorClickActions|sftpManualRename|sftpQueuedFolderIdentity|sftpDirectorySafe|sftpIntegrityDirectoryRetry|sftpIntegrityInterruptedTree|sftpRemoteDirectoryAliases|sftpRemoteDirectoryRetry|sftpRemoteDirectoryBoundaries|buildsReverseForwarding|buildsDynamicForwarding|parsesSFTPListing|parsesDebianSFTPListingWithPromptAndUnknownLinkCount|WorksetSearchTests|quickConnectStaleProfileTab|quickConnectExplicitTabSurvivesSelection|releaseMetadataStaysSynchronized'
node --test cloud/tests/macos-cloud-source.test.mjs
bash -n scripts/build_app.sh
actionlint .github/workflows/test-dmg.yml .github/workflows/release.yml
```

**Packaging requirements.** The [Test DMG workflow](../.github/workflows/test-dmg.yml) selects macOS 15 and Xcode 16.2. Homebrew resolves FreeRDP and SDL3 at build time. Record the actual versions. The build script accepts FreeRDP 3.x starting at 3.34.2. The two workflow files passed actionlint and the packaging script passed shell syntax validation.

Use the exact approved SHA and a fresh public recipient certificate for a sealed Community **251** build. A regular PR build produces Test **252**. Do not reuse builds 247 through 250. Require a successful workflow through the packaged Jump test and both launch checks, since the encrypted archive is uploaded earlier. The CI upgrade baseline is 183. The standard 213 upgrade is a separate Finder check.

Verify the source, build, DMG SHA-256 and receipt together. The packaging script derives minimum OS values for both bundles but omits the update helper from that calculation. Inspect every embedded Mach-O independently, including the update helper. Require arm64 support, deployment targets and bundle minima compatible with macOS 15.0, resolved libraries and valid signatures.

## Remaining acceptance

1. Recheck branch and build reservations. Use a separate authorized build on macOS 15 ARM64 with the exact candidate SHA. Verify the image digest, both bundles, signatures, dependencies, architectures and minimum OS for every Mach-O.
2. On the exact package, exercise Finder install, manual upgrade, profile retention and rollback. Verify Local Network denial and recovery, settings focus, RDP desktop, input, reconnect and disconnect. Test Keychain cancel and deny separately.
3. Verify SSH, SFTP Copy, drag and drop, editor cancellation, conflict resolution, unsupported server operations, Worksets and list refresh in the installed interface. Verify hashes on both ends. Check interrupted folders before retrying.
4. Review the current base, required CI and any release blockers before merge. Verify post-merge CI before considering distribution. Community signing and normal macOS first-launch restrictions still apply.

[Русский список изменений](../CHANGELOG.md) · [English changelog](../CHANGELOG_EN.md)
