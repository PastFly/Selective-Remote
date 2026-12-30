# Community 0.32.20 · desktop integration checkpoint

30 December 2026 · **PARTIAL** · Community 257 failed in CI before packaging. The next source candidate reserves 259. Distribution is on hold. The [published 243](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.19-preview.243) and [Stable 213](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.17) are unchanged.

## 30 December 2026 · Community 259 and Test 260

**FAIL on 257, no package.** [Run 52698882370, job 163093199073](https://github.com/PastFly/Selective-Remote/actions/runs/52698882370/job/163093199073) took [aa977e4](https://github.com/PastFly/Selective-Remote/commit/aa977e4d0f777dd3674c87a9225f9558b2dc9027) on macOS 15 ARM64 on its first attempt. The 1,230-test Swift run reported two issues in one [sheet test](https://github.com/PastFly/Selective-Remote/blob/aa977e4d0f777dd3674c87a9225f9558b2dc9027/Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift#L86). The initial locale matched. The immediate post-switch read still saw the previous locale in each direction. The failure does not establish whether a subsequent display pass on macOS 15 would have updated it. There were no artifacts. The one-time recipient was retired and its absence verified. No capacity retry applies.

| Check | Result | Evidence and limits |
|---|---|---|
| [Pane height](https://github.com/PastFly/Selective-Remote/commit/da894834b0e69393f82ba4b378ebd2a0831b7711) | PASS on fixtures | The first simplified test missed a second collision. With large controls at 690 × 530 points, the switcher ended at y=109 and the pane header started at y=92. The wide layout clipped the header. The new minimum accounts for navigation and status controls. The header starts at y=117 in the compact fixture. The visible list ends at 408 and the queue label starts at 422. The [regression](../Tests/SelectiveRemoteTests/SFTPWorkspaceRegionTests.swift) now checks both headers and the switcher. |
| Rendered panels | PASS on fixtures | 140 captures in RU/EN and light/dark with 0, 1, 3 or 18 transfers. Each sequence used a 690-point workspace at heights 590, 530 and 800, then 1180 × 590 and back to 690 × 590. The views used synthetic entries, no transport and no credentials. In two window-event checks, the file list and queue scrolled independently. The active tab, selection and queue survived resizing and collapse/reopen. |
| [Language and packaging](https://github.com/PastFly/Selective-Remote/commit/ccf079831cd54c47632b5245734e2f4def38d439) | PASS locally | The [test](../Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift) waits up to two seconds for the mounted title in each direction, switches back and verifies the draft. Separate window fixtures exercised Cancel and Escape, reopening in the other language without committing edits. 34 targeted Swift tests passed in a single isolated run on macOS 26.6.2 ARM64, plus five metadata tests. Shell syntax, workflow lint and diff checks passed. |
| Release | NOT RUN on 259 | Require exact-head macOS 15 CI, sealed image verification and live Finder, migration, rollback, SSH/SFTP, Jump, Worksets and UI acceptance. Check idle listing count independently of authentication and channel lifetime. Live Windows input and real Keychain prompts are outside these fixtures. Keep the 243 RDP and first-launch caveats. |

## 30 December 2026 · Community 257 and Test 258

[Source 8018e02](https://github.com/PastFly/Selective-Remote/commit/8018e02b49d08a9d930778fbe31e4994b5dda21e) reserves Community 257 and Test 258. The report-only commit aa977e4 was the checkout used by CI. The workflow is unchanged.

| Check | Result | Evidence and limits |
|---|---|---|
| Local regression | PASS | 34 targeted Swift tests in one isolated run on macOS 26.6.2 ARM64. Five packaging tests, shell syntax, workflow lint and diff checks passed. The rows below overlap that run. |
| [Other Server sheet](../Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift) | PASS on fixtures | The editor inherited the enclosing sheet’s locale in both mismatch directions. The editor now observes the app language. In a separate localized rendering fixture, 12 of 28 frames had the wrong language before the change and none after. All 12 live switches retained the edited address. Includes SFTP, Terminal and tunnel forms, both appearances and reopening SFTP. |
| [Transfer queue](../Tests/SelectiveRemoteTests/SFTPWorkspaceRegionTests.swift) | PASS on fixtures | The pane could exceed the space its geometry reader reported. A three-row fixture at 690 × 500 points had the label at y=260 inside the list ending at y=398. After the change the visible list ends at 378 and the label starts at 392. 35 layouts cover zero, one, three and 18 rows, collapse, three heights, split view and return. Sizes refer to the file and queue area. The [drawer check](../Tests/SelectiveRemoteTests/SFTPWorkspaceSmartLinksTests.swift) follows the adaptive height and the rendered check verifies the 220-point cap. |
| [Idle refresh](../Sources/SelectiveRemote/SFTPWorkspace.swift) | PARTIAL | A separate isolated replay of the panel timer and listing path produced four extra listings in 20.134 s on one control path. This explains how 2 → 6 subsystems could occur on 255. Old aggregate counts cannot attribute each request or prove a new authentication. Verify server timestamps, authentication count, channel close and unrelated session liveness on 257. |
| Package, installation, live QA | NOT RUN on 257 | Require sealed macOS 15 ARM64 CI, Jump, both launch checks, signatures, dependencies and every Mach-O target. Then verify Finder 213 → 257 → 213, saved state, listing-only Jump, transfers, terminal, tunnels, Worksets and both interface fixes in the installed app. |
| RDP and Cloud Keychain | BLOCKED for live confirmation | No Windows password entry or real Keychain access. The earlier graphics error remains unexplained. Normal browser-download launch and RDP from /Applications remain separate release gates. |

## 29 December 2026 · Community 255 and Test 256

**PASS for local packaging checks.** [5cb6bd9](https://github.com/PastFly/Selective-Remote/commit/5cb6bd926f1ea4079c42ecafbe5d6b5dd1fcc0f3) reserves 255 for the sealed Community build and 256 for a separate Test build. The application, tests and workflows are unchanged from 253. Five package identity tests and the Swift release metadata test passed. Shell syntax and workflow lint passed for the packaging paths. The 253 and 255 jobs each have their own test receipt.

**PASS on a synthetic archive.** A fresh recipient process decrypted the fixture and checked its receipt after 247 seconds with no persistent process. It rejected a damaged archive and refused to retire the credential on an invalid receipt. A new process confirmed removal after successful verification. A separate age simulation covered the 24-hour and 48-hour boundaries.

**PASS for the sealed build and local verification.** [Attempt 4](https://github.com/PastFly/Selective-Remote/actions/runs/52488842124/job/162493736969) built [8a44c59](https://github.com/PastFly/Selective-Remote/commit/8a44c590ad0b8c2e2c85ebc93f0779b2ff6504a9), tree `7284210c10b3b62a2f805ca49c6a0e6a412ff67f`, on macOS 15 ARM64 with Xcode 16.2. Attempts 1–3 received no runner. All 1,228 Swift tests, packaged Jump, clean launch and upgrade from 183 passed. A fresh recipient process verified the sealed package and receipt. The recipient was retired and its removal verified. The build used FreeRDP 3.35.1 and SDL3 3.4.22. The DMG SHA-256 is `783c286f515b9ad95e333d94b78337def1d36117b9924444c307a7e6e8e0a28e`. Ad hoc signatures and dependencies checked out. All 54 Mach-O files are ARM64. Nine target macOS 14.0 and 45 target 15.0. The declared minimum is 15.0.

**PASS for a manual Finder upgrade and rollback.** In the isolated macOS 26.6.2 guest, 213 → 255 → 255 restart → 213 preserved the synthetic profile ID, port 3392 and settings. The Worksets order, selected favorite and profile link survived the restart. The first observation was inconclusive because the operator dismissed the release notes during sampling. In a fresh run, both 65-second observations showed a stable window and no authorization prompt. This covered a local profile and a shared image. Browser quarantine, Apple notarization and a saved Cloud session were outside this check.

**PASS for observed shutdown with a single SFTP tab through Jump.** The fixture served only directory listings. There was no terminal or file transfer. On Quit the bridge and both SSH transports closed between 118.103 ms before and 132.661 ms after the observed GUI exit. The first process sample at +10 ms was clear. An independent SSH client still answered at the last check 94.422 seconds later. The 251 observation below ended with the channel still open at 242.981 seconds.

**FAIL for the original constant-subsystem assertion.** Listing and SFTP subsystem counters both rose from two to six. SSH reuse rose from one to five on the same connections without additional authentication. This is consistent with the [five-second refresh](https://github.com/PastFly/Selective-Remote/blob/8a44c590ad0b8c2e2c85ebc93f0779b2ff6504a9/Sources/SelectiveRemote/SFTPWorkspace.swift#L1769-L1775). The counters do not identify the caller of each listing. An independent offline check of the original evidence confirmed shutdown and rejected 74 altered copies.

**PASS for installed session ownership.** The first transfer fixture stopped before connection because it created the destination before checking that it was absent. A separate run corrected the setup order. Two direct tabs shared a master. Closing the first left the second working. Disconnecting the last Jump pane released its connection. Reconnecting created a new master, proxy and SSH child. Both bridges closed, and the independent control answered 20 times. In a separate run a Jump terminal answered twice across a direct SFTP refresh. After terminal exit the same direct SFTP master refreshed again. No owned processes remained before fixture shutdown.

**PASS for downloads in the installed client.** In English, the original survived cancelling a Keep both transfer and a server refusal during Replace. Retry completed the replacement. Copy to an empty folder appeared without a manual refresh. The two resulting files had distinct inodes and identical SHA-256 hashes. In Russian, the operator selected Replace and cancelled 6.441 seconds into a 27-second delay. At 37.787 seconds, after the server had recorded the late reply, the original inode, size, timestamps and hash still matched. A new explicit Copy replaced it with the expected 10,265 bytes.

**FAIL for two compact SFTP UI checks.** On English macOS with Russian selected in the app, the Worksets and conflict controls were in Russian. In the active SFTP pane, “Другой сервер…” opened an English sheet including “Connect SFTP”. The English action was correct when the app was set to English. With three queue rows in the default compact window, the transfer heading overlapped the first remote file row. See the [compact pane minimum](../Sources/SelectiveRemote/SFTPWorkspace.swift#L459-L489) and [transfer summary](../Sources/SelectiveRemote/SFTPWorkspace.swift#L637-L702). The [sheet test](../Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift) checks keys and English resources. It does not render this combination. Recheck both languages and the expanded queue in an installed replacement build before distribution.

## 29 December 2026 · Community 253 and Test 254

**PASS on local fixtures.** The [tested source](https://github.com/PastFly/Selective-Remote/commit/e126c64a1d68c555e74704c270ca791ab10c05dc) passed **104 targeted Swift tests** in a separate test home, including the affected file operations and interface checks. Five package identity tests, helper type checking, shell syntax and lint for Test DMG and Release passed. These counts overlap earlier runs. The unrelated Playwright workflow has an existing ShellCheck SC2034 warning.

- [Session lifetime](https://github.com/PastFly/Selective-Remote/commit/cdb1b2349ba48e9230f619f6a3022519654b81a4) covers the [251 termination hook](https://github.com/PastFly/Selective-Remote/blob/567071436f74dcf3778dc274db4117cbe6fcc2e6/Sources/SelectiveRemote/AppModel.swift#L7262) and [persistent master](https://github.com/PastFly/Selective-Remote/blob/567071436f74dcf3778dc274db4117cbe6fcc2e6/Sources/SelectiveRemote/SFTPService.swift#L1271). The 251 hook left SFTP teardown to other paths. OpenSSH could persist independently for up to 600 idle seconds. That setting does not measure the channel lifetime. The last observation was at 242.981 seconds.
- [Ownership tests](../Tests/SelectiveRemoteTests/SFTPOwnedMasterTests.swift) cover foreground mode, an independent process, shared tabs, a bounded control check, Quit and reopening while a staged write finishes. A cleanup timeout is reported. An old write still invalidates [peer listings](../Tests/SelectiveRemoteTests/SFTPDownloadRefreshTests.swift) without invoking the closed pane. [Deletion tests](../Tests/SelectiveRemoteTests/SFTPRemovalSessionTests.swift) cover a lost reply, cancellation, restricted SFTP, profile retirement and a file replaced by a directory.
- [Connection sheets](https://github.com/PastFly/Selective-Remote/commit/c411ca2b3e5f4d514114b956bac20a219c11d28f) were rendered offscreen with synthetic profiles in Russian and English, light and dark, at 560 points. The 12 renders cover SFTP, terminal and tunnel actions and help. A language check failed before the change and passed afterward.
- FreeRDP was 3.35.0 in 243 and the [249 build job](https://github.com/PastFly/Selective-Remote/actions/runs/52315206168/job/161834400847), and 3.35.1 in 251. No matched live reproduction establishes that an upstream SDL/GDI change resolved the earlier Windows graphics subsystem failure.

**PASS in CI.** [Run 52479345418, attempt 1](https://github.com/PastFly/Selective-Remote/actions/runs/52479345418/job/162362740740) built [b0efd2e](https://github.com/PastFly/Selective-Remote/commit/b0efd2e6b464c80a3c594c1c909914800723e978), tree `fcb290a238431f19cfdea1cad5ff1f7527ac1b9b`. All 1,228 Swift tests, the packaged managed Jump transport, a clean launch and an upgrade from 183 passed on macOS 15 ARM64 with Xcode 16.2. The build used FreeRDP 3.35.1 and SDL3 3.4.22. Its Jump test exercises the terminal transport. Closing SFTP through Jump still requires an installed test.

**BLOCKED for local package acceptance.** The one-time recipient exited before the job ran. Its key existed only in process memory. The exact reason for the exit is unknown. GitHub reported encrypted artifact `18128858137` with ZIP SHA-256 `fedd144a6be8cd0c100e93e82041400eeba38013b5749173b1ed7cb56410f3ca`. The hosted checks reported DMG SHA-256 `a9caf8d56caf78fe472dfefacd577e61c2f6718081dfffe3c9d1ce512a2be07c`. There was no independent local verification of those DMG bytes. Finder, rollback, the full Mach-O inventory and installed QA were **NOT RUN** for 253. Do not distribute this package or reuse 253 or 254.

## 29 December 2026 · Community 251 and Test 252

**FAIL on Community 249.** On 28 December [attempt 2](https://github.com/PastFly/Selective-Remote/actions/runs/52315206168/attempts/2) ran [69a78b3](https://github.com/PastFly/Selective-Remote/commit/69a78b3fce70fe5055c6fee236850fdcadfe7a25) on macOS 15 ARM64 with Xcode 16.2 and Swift 6.0.3. Swift reported two issues across 1,214 tests. The rendered tunnel card geometry passed. Two source checks still expected the previous English string syntax and title scaling. The job stopped before sealing, packaged Jump and launch checks. No artifact was produced.

**PASS on local fixtures.** The [updated checks](https://github.com/PastFly/Selective-Remote/commit/b7afdadf1d04973630f760b172fe048725e25860) exercise the formatter used by all three count labels with `of 3 total` and `из 3 всего`. Connection Center retains its two-line and scaling checks. Forwarding Manager checks vertical expansion and rejects a forced single line on the summary title itself. The existing geometry test is unchanged.

The [tested revision](https://github.com/PastFly/Selective-Remote/commit/94a1b4066864f690921d0fd202fb651db91e9345) passed 10 targeted Swift tests in a separate local test home on macOS 26.6.2 ARM64. The rendered test covered both grid minima in English and Russian, light and dark. Five packaging metadata tests, shell syntax and workflow lint passed. The [new reservations](https://github.com/PastFly/Selective-Remote/commit/52c2ce1ad628b041909c2fa92514fdf8d46b6a54) retire build numbers 249 and 250.

**PASS on the closed package.** [Run 52466278390, attempt 1](https://github.com/PastFly/Selective-Remote/actions/runs/52466278390/job/162306951591) checked out [5670714](https://github.com/PastFly/Selective-Remote/commit/567071436f74dcf3778dc274db4117cbe6fcc2e6), tree `38304eac5bb0bbba227271ef050fcd21d9ac8f9b`. The only change from the locally tested revision was this report. All 1,214 Swift tests passed on macOS 15 ARM64 with Xcode 16.2. That count includes the two updated checks and the rendered geometry test. Packaged Jump, clean launch and an upgrade from 183 with a retained profile also passed. The job used FreeRDP 3.35.1 and SDL3 3.4.22.

- Encrypted artifact `18121713387`, ZIP SHA-256 `e44175d0338f1a31739028a86d956d5b77d2b46f8069410cea4969c9afa144da`.
- Community 0.32.20 (251), DMG SHA-256 `b96d11e6d589022a6e186d6886238db9cc5ce7cca3955c8d9b9825300e9f4865`. The receipt, image integrity, bundle metadata, relative library references and ad hoc signatures passed verification. All 54 Mach-O files were ARM64, including Session, Fn, MonitorInterposer and the updater. Minimum targets were macOS 15.0 for 45 and 14.0 for nine. The declared minimum is 15.0.
- The Finder checks below used a private image on an isolated macOS 26.6.2 ARM64 guest with synthetic data. Gatekeeper stayed enabled. The image did not carry browser quarantine. First launch from a browser download remains unverified. The package is not Apple notarized.

### Installed 251 on the QA Mac

| Scope | Result | Observed behavior |
|---|---|---|
| Finder launch, profile and rollback | PASS | The first run confirmed Finder replacement of 213 and migration to 251. A test reader then expected the wrong synthetic ID, so that run stopped before rollback. A corrected run observed 213 → 251 → 251 restart → restored 213 with four distinct processes and visible windows. In that run the previous app had disappeared from the Finder list before pasting 251, so only the first run confirmed the forward replacement dialog. The profile ID, nondefault port and settings survived. Restoring the older app from the verified archive left the Worksets data intact. |
| Local startup and Worksets | PASS | Two foreground observations of at least 65 seconds on 251 showed no authorization prompt. Both synthetic sets kept their order, favorite, selection and original profile reference. Opening a two-entry SSH/SFTP preview started no connection. These were local profiles without a saved Cloud session. |
| SSH and snippets | PASS | Explicit direct and Jump terminal sessions opened on a loopback fixture. A multiline insert sent no bytes. One click inserted a command for Return. A double click ran it once. A subsequent empty Return did not run it again. |
| SFTP downloads | PASS | Copy and drag both refreshed the local list without manual refresh. The directory, filter and existing selection stayed in place. Two distinct 10,265-byte copies matched the source digest. The original file was unchanged. |
| Quick Connect | PARTIAL | The toolbar and keyboard navigation reached the preview. Explicit Terminal and SFTP choices switched correctly across both profiles. The guest received a letter instead of ⌘K. An English connection sheet still showed a Russian SFTP button. |
| Jump shutdown in the mixed session | FAIL | After the terminal exited, two of two channels were closed. At the first observation after quitting with SFTP open, two of three were closed. No later counters were recorded in that run. This does not establish a leak. |
| Isolated SFTP over Jump on Quit | FAIL | A separate run opened one channel for listing only, with no transfers or terminal session. No close was observed in the 150-second window or at the last check 242.981 seconds after the GUI process disappeared. The test server then stopped and the guest was restored. The connection’s full lifetime is unknown. |

## Code and evidence

| Checkpoint | Result | Scope |
|---|---|---|
| [Main](https://github.com/PastFly/Selective-Remote/commit/05609ae4ede8a6ccfde048dac88bce2220e52ac1) through [247](https://github.com/PastFly/Selective-Remote/commit/70d339a3e2992e28faa10f4b9c933e908a437d65) | PARTIAL | Source ancestry includes Local Network recovery and Cloud startup prompt handling. Builds 247 and 248 remain separate. No package result is transferred to this branch. |
| [Desktop audit](https://github.com/PastFly/Selective-Remote/commit/8fa00e7a200618e1cfdd95a7badce193c61d522e) | PASS on fixtures | 345 targeted Swift tests at that revision. RDP diagnosis distinguishes a graphics failure from a later reconnect. Quick Connect and folder ordering have regression coverage. Cloud session checks share refusal state. The cause of the Windows graphics error remains unresolved. |
| [Queue and retry](https://github.com/PastFly/Selective-Remote/commit/cd7bdae44ceca15db892004d41108ac5734cb773) | PASS on fixtures | Prior coverage includes rejected batch operations, stalled progress checks, cancellations, independent edits and path reservations across tabs. |
| [SFTP editor and folders](https://github.com/PastFly/Selective-Remote/commit/a4ce8166ae72c0368b2694db485df56c7a03c0af) with [249 and 250 metadata](https://github.com/PastFly/Selective-Remote/commit/1572dcd0c2b0d5dbac963aeb6a3ecc420ab69cda) | PASS on fixtures | 70 targeted Swift tests, 5 packaging metadata tests and a shell syntax check. Synthetic SwiftUI editor in English and Russian, light and dark. Local macOS 26.6.2 ARM64, Swift 6.4.2, OpenSSH 10.3p1. |
| [Editor retry](https://github.com/PastFly/Selective-Remote/commit/0e6ca4d67774118da032c2a8278c797f47bf38e9) | PASS on fixtures | One additional test through the editor model and local OpenSSH. A rejected WRITE leaves the draft open. A second save without hard link support replaces the explicitly edited file and preserves mode 0600. Only the test changed. |
| Package and CI | PASS for 255 | All nested binaries, dependencies and signatures checked against the sealed 255 artifact. Older jobs are listed separately. |
| Installed application | PARTIAL for 255 | See the Finder, SSH, SFTP, UI and remaining acceptance findings for 255. Historical checks on 243 and 251 are separate. |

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

The combined [desktop source](https://github.com/PastFly/Selective-Remote/commit/14d1da6fb9814bafa6cec84bc8defc0c746e6202) passed **29 targeted Swift tests** in a separate local test home. **17 Node tests** passed on the same terminal resources. These are fixture results. The installed 251 checks above cover a subset of these paths.

| Change | Result | Evidence |
|---|---|---|
| [SFTP labels](https://github.com/PastFly/Selective-Remote/commit/19ff608ca7dda8cb4a946f19fcd4d6c1fc947c7e) | PASS | [Rendered picker and sizes](../Tests/SelectiveRemoteTests/SFTPTransferLocalizationTests.swift) cover Russian and English, empty files, transfer counts and preserving the conflict choice. |
| [Quick Connect](https://github.com/PastFly/Selective-Remote/commit/ab0c3c809078d021cc1dbd8b5f4a5f5eec0ff812) | PASS | [Tab tests](../Tests/SelectiveRemoteTests/QuickConnectTabTests.swift) cover explicit selection, repeated SFTP requests, reopening, type changes and rejected actions. |
| [Terminal catalog and forwarding cards](https://github.com/PastFly/Selective-Remote/commit/81bcb79518a1217d2f7fda9a688420c54b8a1e6f) | PASS | [SwiftUI tests](../Tests/SelectiveRemoteTests/TerminalCatalogLanguageTests.swift) cover light and dark rendering in both languages. All 320 original commands, categories, descriptions and keywords matched the previous catalog byte for byte after parsing. English display text was added separately. |
| [Inspector actions](https://github.com/PastFly/Selective-Remote/commit/14d1da6fb9814bafa6cec84bc8defc0c746e6202) | PASS | [Window events](../Tests/SelectiveRemoteTests/TerminalInspectorClickTests.swift) reproduced insert → run → insert before the fix. The fixed inspector emits one action and cancels a pending click on a pane change. [Terminal host tests](../Tests/TerminalResourcesTests/terminal-catalog-language.test.js) cover language switching, multiline completion, variable expansion and explicit execution. The handlers used synthetic input without a shell. |

The separate 251 run above exercised both profiles and repeated the double-click and multiline cases. Inspector context menu actions and accessibility still need installed checks.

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

The sealed 255 job passed both launch checks and packaged Jump. The corresponding Test number 256 remains reserved. The hosted upgrade started from 183 and the guest Finder upgrade started from 213.

Verify the source, build, DMG SHA-256 and receipt together. The packaging script derives minimum OS values for both bundles but omits the update helper from that calculation. Inspect every embedded Mach-O independently, including the update helper. Require arm64 support, deployment targets and bundle minima compatible with macOS 15.0, resolved libraries and valid signatures.

## Remaining acceptance

1. Correct the [sheet language and compact queue layout](../Sources/SelectiveRemote/SFTPWorkspace.swift#L372-L413) and test the rendered result. Update the listing-only checker to distinguish repeated directory listings from new transports while preserving the [session ownership](../Sources/SelectiveRemote/SFTPProcessOwner.swift), file access and shutdown checks.
2. **BLOCKED** for live RDP. No authorized password-free entry to the test Windows desktop was available. Check Local Network refusal and recovery, settings focus, desktop, input, reconnect and disconnect on the same profile. Three physical displays, saved Cloud-session Keychain cancellation, denial and explicit retry are **NOT RUN**.
3. Verify shortcut delivery, inspector context menu, focus, accessibility, editor cancellation, external change handling, unsupported server operations and interrupted folder retries on the installed package.
4. Keep Community and Test reservations separate. Any code fix needs a new pair, a new sealed package and repeat acceptance of the affected paths. Review the current base, required checks and open findings before merge. Verify post-merge CI before distribution.

[Русский список изменений](../CHANGELOG.md) · [English changelog](../CHANGELOG_EN.md)
