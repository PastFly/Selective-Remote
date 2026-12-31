# Community 0.32.20 · desktop integration checkpoint

## 31 December 2026 · Community 267 acceptance

[Exact source](https://github.com/PastFly/Selective-Remote/commit/7e19c5c3f38b4f47f1f60267d824a8cffeb0ed58) `7e19c5c3f38b4f47f1f60267d824a8cffeb0ed58`, tree `c1ab0bc2abf674351d50760c3bb08dc203cdd174`. Community 0.32.20 (267) for Apple silicon. Test 268 is a separate build.

| Check | Evidence |
| --- | --- |
| PASS · [Closed CI](https://github.com/PastFly/Selective-Remote/actions/runs/52933814516/job/163882879073) | Attempt 1, macOS 15 ARM64, Xcode 16.2. All 1,248 Swift tests passed, including the new session log regressions. Packaged Jump, clean launch and replacement of 183 passed. |
| PASS · Package | Artifact 18317517452. The decrypted image matched its receipt and both bundled changelogs. All 54 Mach-O files support ARM64. 45 target macOS 15.0 and 9 target 14.0. The app declares macOS 15.0. Strict ad hoc signatures and dependencies verified. Both FreeRDP libraries match the 3.35.1 files from 265. |
| PASS · Finder | macOS 26.6.2, directly transferred DMG. Launched 213 in Applications, replaced it with 267, reopened 267 and restored 213 from backup. The same profile ID, explicit port 3392 and settings survived. Two synthetic Worksets kept their order, selected entry and profile reference. |
| PASS · Local startup | In the Windows test run, two 65-second observations of 267 with an isolated local profile yielded 498 and 517 samples. No authentication window or loss of focus was observed. This does not exercise a saved Cloud session. |
| PASS · Local Network off | During Windows QA, the migrated profile reached no desktop, with no new connection to the test server. Cancelling the failed attempt produced exit 141. The error offered System Settings, which came to the front. The operator selected Privacy & Security, then Local Network. |
| PASS · Local Network on | Same client process in Applications and same test profile. The bundled session helper displayed the Windows desktop. Typed into Notepad, chose Disconnect (11), then reconnected with a new helper. The unsaved text was still there. Typed a second line and chose Sign out (2). Both normal endings returned to the client without a failure alert. |
| PASS · Recovery | Restored both guest network toggles to off and rolled back to 213 in Finder. Profile, port, settings, recent connection and Worksets survived. Restored the original guest app and isolated data. Both VMs stopped. |
| BLOCKED · Browser first launch | Safari in the isolated macOS 26.6.2 guest downloaded the same image from a local loopback server. The digest matched. The download and the app copied by Finder to Applications retained quarantine. Gatekeeper refused the ordinary Finder launch. No application window appeared. This test did not use the public GitHub URL. |
| FAIL · No process at refusal | A process at the installed app path was visible while the system warning was on screen. No translocated client or session helper was observed. The PID alone provides no evidence of a successful launch. |
| PASS · Browser test cleanup | The final process check was clear. The guest app, profile, settings, Keychain selection and six parked copies were restored. Security settings stayed in effect. |
| NOT RUN · Physical displays | One virtual display. No two- or three-display layout, seams or physical monitor changes were exercised. |
| NOT RUN · Other services | No production service, Cloud session, automatic update or live SSH/SFTP transfer was used in the Windows test. The earlier 265 tests below apply to that package. |

The 267 changes affect error reporting and reconnect decisions. The synthetic traces separate old timeouts from later cancellations and surface a later graphics failure after a sign-out message. The historical Windows graphics failure 0x112F was not reproduced. The older 243 incident with Local Network enabled remains a separate observation.

- Sealed ZIP SHA-256 `a82256994eec98a6b855a386e072f6f4ba8b4ff06e5a5ae91ea17934501888df`
- DMG SHA-256 `f4693192ac25b3b4378914b53b856f41bc1e136d074290c03185028bfaa506b0` (40,350,296 bytes)
- Local evidence manifest SHA-256 `96e8e96ac00c2bd3c9265938c39356f7f7a81b80507a0782f8602d53fa939ea6`
- Browser evidence manifest SHA-256 `d4a65aab5ade49a2771f57d1d343349c91f6f02560f306144f4d20793e22aa1b`

**Distribution.** The reviewed path is a manual Community download. The 267 public verification key validated the unchanged signed Stable metadata for 0.32.17 (213). Some clients may offer a manual download when GitHub Latest changes. Keep an application backup and preserve recent edits before rolling back. No Developer ID or Apple notarization.

## 31 December 2026 · Historical snapshot after publishing Preview 265

**PASS · Limited manual pre-release.** [Preview 265](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.20-preview.265) went public at 04:51 UTC. Its tag points to `86339866e9ab3cc7e850e5cf042eeb8cfc708509`. A signed-out download matched the qualified DMG byte for byte, SHA-256 `8066a7063557770ab1926770fc169896906e5bbb80d6f7afd758893fe6fda21f`. The checksum file matched too. [PR #319](https://github.com/PastFly/Selective-Remote/pull/319#issuecomment-8239496700) merged at `047138b9` with all nine checks green. The image retains the earlier RU/EN changelog. [PR #320](https://github.com/PastFly/Selective-Remote/pull/320#issuecomment-8245582837) updated both Preview cards at `2b243cf1`. Both post-merge runs passed. Latest and the signed Community Stable channel still pointed to 213 at this checkpoint.

**PARTIAL · New RDP code.** Two synthetic traces exposed four failed assertions on the published application code. An old timeout could trigger another connection after cancellation or mask a later transport error. A class-qualified graphics error following a Windows sign-out message could be counted as normal termination. [The fix](https://github.com/PastFly/Selective-Remote/commit/01cc9c1f335c14222c25d375bf15fcea1e5611a9) limits retryable transport evidence to the latest attempt, retains authentication and TLS checks, and accounts for both FreeRDP error setters. It does not change graphics negotiation or establish the cause of the older 0x112F incidents on 183 and 213.

**PASS · Local source checks.** On `2050c6a65085f59c0293836d01cd58a22644ab49`, 25 targeted Swift tests passed in an isolated home, including the two reproductions and a third test for authentication and TLS. Five packaging metadata tests passed. Community 267 and Test 268 have separate build numbers. The release-notes tests passed on the updated RU/EN text.

**Gates at that checkpoint.** The 265 results below are historical. A naturally quarantined Safari copy of 265 was refused by Gatekeeper. The ad hoc Community build has no Apple notarization. At that point live RDP still required guest sign-in approval. The subsequent checks of 267 are recorded above. Check both site languages and README links against the intended tag before and after any change. Keep signed feeds and production Cloud unchanged.

## 30 December 2026 · Historical review snapshot for 265

At this point Community 265 was private and ready for code review. The hosted build and the functional checks on the private image passed. Gatekeeper blocked the Safari copy of 265. A live Windows desktop was unverified. [Public 243](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.19-preview.243) and [Stable 213](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.17) were unchanged.

## Review scope for Community 0.32.20

[Compare main with the source of 265](https://github.com/PastFly/Selective-Remote/compare/05609ae4ede8a6ccfde048dac88bce2220e52ac1...86339866e9ab3cc7e850e5cf042eeb8cfc708509). The [first QA report](https://github.com/PastFly/Selective-Remote/commit/43903b734163ab137bae31f14da360910cda4355) and the following wording corrections are separate from the tested image.

- **SFTP and Jump.** Stage file replacements, recheck editor and rename targets, restart retries and keep partial folders visible. Safe creation of new remote files requires hard-link support. Close owned connections without disrupting independent SSH sessions. Keep the compact queue clear of the file list and suppress invalid speed and ETA values.
- **Folder sizes.** The two-second timeout applies to the local wait after the helper starts. A missing, incomplete or failed result leaves the size unknown. A valid zero remains zero. The check can take time and the remote command may continue. See the separate local and server timings below.
- **Terminal and hosts.** Separate snippet insertion from execution, cancel pending clicks when the destination changes and show ungrouped snippets. Preserve the selected tab in Quick Connect, sort matching profiles and keep nested folders together. Localize connection forms, file operations and tunnel status in both languages.
- **RDP and Cloud client.** Keep the initial graphics error distinct from reconnect results, cancel retries after a target change and dismiss the initial connection alert before opening System Settings. Scope background Keychain refusals to the Cloud session and leave an explicit retry. No Cloud server, browser client or workflow changes.
- **Packaging and documentation.** Reserve Community 265 and Test 266, update regression tests and point the Russian README to the Russian guides. The [packaging script](https://github.com/PastFly/Selective-Remote/blob/86339866e9ab3cc7e850e5cf042eeb8cfc708509/scripts/build_app.sh#L790-L791) copies both changelogs into the app. The closed DMG retains the earlier wording. The revised RU/EN text is in the branch only.

**Source comparison.** The only paths changed since the DMG commit are `CHANGELOG.md`, `CHANGELOG_EN.md` and this report. The Git trees for `Sources` (`cc7413a5f200daa3da499302c59a6557ecf66f41`), `Native` (`a104d1b60ed5391d40939ac269b90d91d0c6d1fa`) and `Resources` (`edbc128fa9b77f17d556afdefbc08223476be02c`) match 265. Tests, build scripts and workflows match as well. The full repository tree differs. The CI and installed results below cover the original image only.

**RDP history.** [The 243 release notes](https://github.com/PastFly/Selective-Remote/releases/tag/v0.32.19-preview.243) describe a macOS 26.6.2 guest with previous installations. Local RDP failed from `/Applications` even with Local Network access enabled. The same account connected from `~/Applications` after permission and retry. The cause of that difference remains unknown. This observation is separate from both the historical Windows graphics error `0x112F` and the blocked live RDP test on 265.

## 30 December 2026 · Community 265 verification

[Build source](https://github.com/PastFly/Selective-Remote/commit/86339866e9ab3cc7e850e5cf042eeb8cfc708509) `86339866e9ab3cc7e850e5cf042eeb8cfc708509`, tree `b67a006e8f4e2c747d494fa550dacf8dc4771aea`.

| Check | Observed evidence |
| --- | --- |
| PASS · [Closed job](https://github.com/PastFly/Selective-Remote/actions/runs/52812703944/job/163478283356) | One dispatch, attempt 1. macOS 15 ARM64, Xcode 16.2, 1,245 Swift tests including the corrected Swift 6.0 assertion, packaged Jump, clean launch and replacement of 183. Earlier focused tests overlap. |
| PASS · Receipt | Encrypted artifact `18266409403`, 40,369,265 bytes, expiry 2027-01-06 18:48:19 UTC. A second download of the same archive completed after a timeout. Archive and inner image matched their digests. The single-use recipient was retired and absence verified separately. |
| PASS · Image | All 54 Mach-O files support ARM64. 45 require macOS 15.0 and 9 require 14.0. Checked ad hoc signatures and dependencies. FreeRDP 3.35.1 versus 3.35.0 in 243. SDL3 and SDL3_ttf report Mach-O current versions 401.22.0 and 203.0.0 respectively. These are library version fields. No Apple notarization. |

- Archive SHA-256 `811e37d9440173c88b1e47bae74436b9f801c638ac4501ef0acd41fd1bb2b90f`
- DMG SHA-256 `8066a7063557770ab1926770fc169896906e5bbb80d6f7afd758893fe6fda21f`

### Installed 265 on macOS 26.6.2 · isolated synthetic profiles

| Check | Observed evidence |
| --- | --- |
| PASS · Finder | 213 → 265 → reopen 265 → 213. A driver interruption left an early request marker on the baseline. Finder Open, actual process and window were verified separately. Both 265 starts held focus without a credential prompt over 65 seconds each. Profile identity, port 3392, Workset order and selection survived. The image was outside browser quarantine. |
| PASS · SFTP via Jump | Listing only, six listings, one tunnel. After Quit both ends closed and the app's processes were absent at the first sample 15 ms after exit. Independent SSH answered five times. |
| PASS · Transfers | Two tabs shared a master. Cancel and refused Replace preserved the original. Retry and Copy produced independent files with matching contents. Local listing updated without Refresh. Reconnect worked and both tunnels closed. A prior workspace name mismatch stopped setup before connection. |
| PASS · Optional sizes | Successful EOF produced 17,408 bytes, zero, unknown and 23,552 bytes in order. Refusal, numeric output with exit 9 and delay all left sizes unknown. Local helper exit was bracketed at 1,878–2,047 ms. The fixture finished its delay and requested close at 4,593 ms. Early remote cancellation was not observed. 23 listings, one authentication and 13 independent SSH replies. |
| PASS · Interrupted folder | After an earlier setup timeout, a fresh fixture with the same limits retained the refusal through another transfer and refresh. Retry warned about the partial folder. Existing content was read intact before and after. |
| PASS · Terminal | An ungrouped snippet inserted without execution on one click and ran once on double click. Direct SFTP remained usable during Jump terminal exit. Both connections closed. |
| PASS · Forwarding | English and Russian, each in Light and Dark. Checked the localized footer and SOCKS destination in Overview and Diagram. Filtering changed one result to zero, disabled Start and restored the rule when cleared. Each of four independent runs connected through SOCKS5 to the guest SSH fixture. Stop closed the connection before Quit, with no remaining listener or owned SSH process. |

**PASS on source only.** Twelve SwiftUI renders used the same Sources tree as 265. Overflow hid the affected speed or ETA while the neighbouring ordinary row remained unchanged. No oversized transfer was simulated in the installed application.

### Separate browser check on the same image

**PASS · guest download and installation.** A private Safari window downloaded the exact image from a one-use endpoint on guest loopback without external networking. The SHA-256 matched. Both the downloaded image and the Finder copy of 0.32.20 (265) in Applications carried natural quarantine.

**BLOCKED · launch.** Finder Open produced “Selective Remote Not Opened”. No usable app window was observed. **FAIL · process assertion.** With the refusal dialog still present, the check for absence of the app and helper processes failed. It did not record which process matched. The strict review rejected the incomplete sequence. Do not infer zero processes or a working launch. No override, quarantine change or trust change was attempted.

**PASS · restoration checked separately.** Guest cleanup removed the temporary download folder. The original app, support data, defaults, storage and Gatekeeper state were restored. All six retained copies matched by build, inode and code hash. Both guests were off after the run.

## 30 December 2026 · Community 265 preflight

[Reservation e3fed2be](https://github.com/PastFly/Selective-Remote/commit/e3fed2bee292c8c15b071c9acb392a237e8b211a) reserves Community 265 and Test 266. The only changes since the 263 run are the typed expected value in one test, the two packaging files and this report. No change to application sources, resources or workflows.

**PASS locally.** 50 focused Swift tests including the corrected assertion, five metadata tests, packaging syntax, workflow lint and diff checks. Code tree `d44227ae535f71e4adf16c6a4a8a41e68b0a1144`. Sources `cc7413a5f200daa3da499302c59a6557ecf66f41`. Tests `76ee986bf59affd0fc0576d47677a32fc3f80cef`. The closed run still requires compilation on Xcode 16.2, at least 1,245 passing Swift tests, packaged Jump and both hosted launch scenarios. Image inspection and interactive acceptance require the exact new artifact.

## 30 December 2026 · Community 263 closed build

**BLOCKED · no image.** [Source 60dda733](https://github.com/PastFly/Selective-Remote/commit/60dda733cbbf19614f59031210293a38adae93e9), tree `a980b0615caf48c085fa5b98774cb4b77c40ba7d`. The [first job](https://github.com/PastFly/Selective-Remote/actions/runs/52763857140/job/163311168345) received no runner and ran no steps. The [second job](https://github.com/PastFly/Selective-Remote/actions/runs/52763857140/job/163348040134) received a macOS 15 ARM64 runner. It passed the metadata checks and failed while compiling tests with Xcode 16.2 and Swift 6.0.3. No Swift suite result, sealed archive or DMG exists for 263. The single-use recipient was retired and absence confirmed in a new process.

[Line 309](https://github.com/PastFly/Selective-Remote/blob/60dda733cbbf19614f59031210293a38adae93e9/Tests/SelectiveRemoteTests/SFTPOwnedMasterTests.swift#L309) inferred an Int multiplication inside a dictionary that needed Int64. [1654b701](https://github.com/PastFly/Selective-Remote/commit/1654b701c4ea96471ba1394a068d878b331cf127) declares a typed expected dictionary and still checks all keys and values, including 17 KiB as 17,408 bytes. Seven targeted tests passed locally on Swift 6.4.2. That compiler also accepted the original expression, so Swift 6.0.3 confirmation is required. The app source did not change.

**PASS on source only.** Twelve offscreen SwiftUI captures covered both languages and themes. Out-of-range speed or time left was absent, and a normal row alongside stayed identical. The harness supplied synthetic queue entries. No transfer or installed app is implied.

## 30 December 2026 · Community 263 preflight

**PASS on source. Distribution remains on hold.** [Reservation de3941ad](https://github.com/PastFly/Selective-Remote/commit/de3941ad558b665b1df4c860c5cc00e718472d29) follows [a6be3b7b](https://github.com/PastFly/Selective-Remote/commit/a6be3b7bf0d644b6c6f4733e08424fa2ce99db9b). Only the packaging numbers changed. Community uses 263 and Test reserves 264. The packaging checks and workflow are unchanged. The closed run used a documentation-only child of this reservation.

- Code tree `a92c6eca3470957d1095280d2e90109d2e147ed1`. Sources `cc7413a5f200daa3da499302c59a6557ecf66f41`. Tests `37e6c696aac933a323dd81990ce4ab97dffd2a0b`.
- The local checks passed on this reservation. They covered 50 focused Swift tests, five metadata tests, shell syntax, workflow lint and whitespace. The Swift checks repeat the focused suite below. Seven new Swift tests since 261 bring the expected full count to at least 1,245. No installed checks from 261 qualify these bytes.
- Pending checks include the exact sealed image, signed components, architecture and minimum OS, installation and rollback, both tunnel labels, the lifetime of a delayed size query alongside an independent session, folder failures, Jump, transfers and a terminal snippet. RDP and browser-download launch remain separate gates.

## 30 December 2026 · Community 261 verification

**PASS · Closed build.** [Source beb429e3fbfa67179bae7c8d02913226ee86b82b](https://github.com/PastFly/Selective-Remote/commit/beb429e3fbfa67179bae7c8d02913226ee86b82b), tree `5c7b25092d5a0040022bb4f03f6b17585d44d191`. [Attempt 1](https://github.com/PastFly/Selective-Remote/actions/runs/52727718188/attempts/1) at 10:08:24 UTC could not acquire a runner. [Attempt 2](https://github.com/PastFly/Selective-Remote/actions/runs/52727718188/attempts/2) started at 11:09:31 UTC, acquired a runner at 11:19:40 and passed at 11:34:45 in [job 163222237296](https://github.com/PastFly/Selective-Remote/actions/runs/52727718188/job/163222237296) on macOS 15 ARM64 with Xcode 16.2. All 1,238 Swift tests passed. Packaged Jump, clean launch and replacement of build 183 passed on CI.

- Sealed archive 18237051448 expires `2027-01-06T11:34:12Z`. SHA-256 `eb279e3f6bad098ad792f4191d0f1defebb03bb782d14436a3307c2fa8f18668`.
- Verified `SelectiveRemote-0.32.20-arm64.dmg` (261), SHA-256 `219cb1ddd8f8c1b6cda0638c8b3e84575a667924136e428af29e3555053e44ab`. All 54 Mach-O files were ARM64. Minimum macOS was 15.0 for 45 and 14.0 for nine. Ad hoc signatures and dependencies passed inspection.
- FreeRDP 3.35.1 in 261, up from 3.35.0 in 243. Library SHA-256 `1691f8de9b66da69080f9d5cb4db01fe81838ca214b8eee21308d35264214e40`. The historical RDP graphics failure `0x112F` remains unexplained.

### Installed 261 on macOS 26.6.2 ARM64

| Check | Result | Evidence |
|---|---|---|
| Finder | PASS | Synthetic profiles survived the manual 213 → 261 → 213 round trip in Applications. Worksets persisted across relaunch on 261. The closed test copy had no quarantine flag. Both 261 launches had more than 65 seconds of window observations with no authentication prompt. Rollback preserved the profile, settings and Worksets data. |
| Listing-only SFTP through Jump | PASS | Listings rose from 2 to 7 with one authentication per hop. One channel opened and closed. Independent SSH answered eight times. |
| Separate SFTP transfer run | PASS | Cancel and a denied Replace preserved the old file. Retry and a separate Copy produced identical 10,265-byte files on distinct inodes. The list refreshed automatically. Tabs reused a connection. Disconnect and reconnect created a new Jump connection. Observed 24 direct and 16 Jump listings, two balanced Jump channels and 20 independent SSH replies. |
| Folder errors and refresh | PASS | A rejected folder creation stayed visible after three automatic listings over 14.938 s. A different folder copied successfully. Both the error and the completed transfer were visible together. Three more listings over 15.075 s showed the new folder without a manual refresh. |
| Interrupted folder and Retry | PASS within fixture | A child operation failed after creation of the destination. The queue warned about partial contents. Retry refused to replace the existing folder. The editor read the same four bytes before and after Retry. No internal command prompt or staging marker appeared in either warning. |
| Optional size request | PASS for explicit refusal | After navigation to the parent, the fixture recognized, refused and closed exactly one size request without executing it. The client kept one authentication and the same master. In the whole run the server counted 27 listings, two file reads and no file uploads. An independent SSH session answered 14 times. No owned clients were present at the first sample 13 ms after process exit. |
| Terminal inspector | PASS | An ungrouped snippet appeared in the library and inspector. A single click inserted text without submitting it. Double-click produced exactly one more response from the synthetic terminal through Jump. Direct SFTP still refreshed after terminal exit. No matching clients at the first sample 14 ms after app exit. |
| Dynamic forwarding | PASS | In English dark and Russian light modes the filter count changed from one to zero and back with correct number agreement. In each run Start opened one SOCKS5 listener. A loopback connection reached the expected SSH greeting. One channel opened and closed. Stop released the port before Quit. |
| Tunnel labels | FAIL in 261 | Russian included a mixed-language footer. The English route diagram showed a Russian destination description. Both have source fixes below. |
| Keyboard and accessibility | PARTIAL | Text entry, menu traversal, Return and context menus worked in the observed flows. Delivery of ⌘K in Tart remains unconfirmed. VoiceOver was not enabled for testing. |
| Remote forwarding | NOT RUN | The isolated fixture supports direct channels. It does not implement server-side remote listeners. |
| Cloud Keychain | NOT RUN live | The desktop tests used isolated synthetic profiles. No personal credentials or production service were used. |
| Browser first launch | NOT RUN on 261 | Gatekeeper blocked the quarantined Safari copy of 259. This remains a release gate. Community lacks Apple notarization. |
| Windows RDP | BLOCKED | No authorized password-free session. Local Network recovery, Settings focus, desktop input and reconnect from Applications remain unverified on 261. |

In the listing-only and file transfer runs the first sample 7 ms after observed app exit found no matching clients. A test workspace name with incorrect capitalization stopped one rehearsal before any network activity. Two SFTP rehearsals hit the 300 s operator timeout before disconnect and reconnect. The same checks passed with a 450 s action window. The temporary key lifetime stayed at 480 s.

The earlier folder fixture stalled after returning to the parent directory twice. In the second run two SSH clients were observed during 22 samples over about 4.93 seconds with one authentication. Neither the identity of that extra client nor a leak was established. The final fixture explicitly refused the optional size request. Its two root samples covered 239 ms. These tests used disposable files and a simulated child failure. They do not cover a network outage or concurrent users.

### Changes after the sealed 261 package

- [9b431c54](https://github.com/PastFly/Selective-Remote/commit/9b431c5472a186444f59e87f20e8cd6730e35314) corrects both tunnel labels. Separate footer and route renders covered Russian and English in light and dark modes.
- [f958da81](https://github.com/PastFly/Selective-Remote/commit/f958da81a791db62e89c464bf6fe53b66a0ffecf) bounds the optional directory size read after launching its local SSH child. Two tests previously took about 1.5 seconds despite a 75 ms test deadline. The updated reader requires EOF and successful exit. The production limit is two seconds per probe. A failed size command may print a number. The client now rejects it and preserves confirmed zeroes and neighboring rows. The timeout requests termination of that local child only. Server-side cancellation has not been demonstrated.
- [3b0f6d82](https://github.com/PastFly/Selective-Remote/commit/3b0f6d820beb9b31af2f5f262a74e266ee8ff4dc) checks progress totals and conversions for speed and remaining time. Unrepresentable values do not produce a misleading reading.
- [70bd68ad](https://github.com/PastFly/Selective-Remote/commit/70bd68ad66e2c35cd0bd702ded540134e069754a) updates the [Russian](../CHANGELOG.md) and [English](../CHANGELOG_EN.md) notes. Both sections have 25 entries relative to 243. Earlier release text is unchanged. Sources subtree `cc7413a5f200daa3da499302c59a6557ecf66f41`, tests subtree `37e6c696aac933a323dd81990ce4ab97dffd2a0b`.
- **PASS on source.** 50 focused Swift tests, including [child ownership and probe tests](../Tests/SelectiveRemoteTests/SFTPOwnedMasterTests.swift) and [range checks](../Tests/SelectiveRemoteTests/SFTPTransferLocalizationTests.swift). All 33 macOS Cloud source checks passed. The six release checks repeated after editing the notes overlap the Swift run. These results are separate from the 1,238 tests on the sealed source. Independent review of the changes after 261 found no remaining high-priority issue in that diff. Formal PR review remains open.

**Release on hold.** Review the new source, reserve unused build numbers and qualify a new private ARM64 image on macOS 15. Test a slow directory probe alongside a working session, check channel closure and repeat both tunnel labels on the installed app. Confirm browser-download launch and Windows RDP on the candidate before deciding on distribution. The original 261 image and its receipts remain unchanged. No new package, PR, merge, feed or website update accompanied this report.

## 30 December 2026 · Community 261 and Test 262 preflight

**PASS on source only.** [82381346](https://github.com/PastFly/Selective-Remote/commit/82381346f21081a86deeb92d52a4b351c34716b0) follows the [259 review](https://github.com/PastFly/Selective-Remote/commit/f0d75d250e749f83dc5112d6658dad632ff1c6ef). The new reservation is 261 for Community and 262 for Test. It leaves 259 and 260 in the history. No package acceptance is implied.

- A synthetic failed editor save reproduced four exposures of command or temporary path details. One long diagnostic lost the command prompt when shortened. Long errors are now checked before truncation. The editor and transfer row share the same message, and the initial listing failure is filtered before reaching the connection summary. These checks cover known SFTP command and staging markers in error messages.
- The editor remained open, ordinary failure text survived and a permission denial remained a file error. The combined local run passed 42 focused Swift tests, including the three changes following 259, folder failures alongside a pending action, editor retry, bilingual UI and metadata. Five additional package metadata tests, workflow lint, script syntax and the diff check passed. The earlier 27 and six checks overlap this run.
- Source tree `dfd5551d6c50ff366eb90ded0e543dc252233316`. Sources subtree `cee7cdced9689e93f4ed589a254532b16399f456`. Tests subtree `80a4188ee7ff4f719c5ef2eeb5c3e3a13411f0f9`. The workflow is unchanged from main. The build above used a documentation-only child of this source.

## 30 December 2026 · Community 259 and Test 260

**PASS for the closed build and package verification.** [Run 52702884008, job 163106296766](https://github.com/PastFly/Selective-Remote/actions/runs/52702884008/job/163106296766) took [fdf4d219b9938db4df8a02276f4e56281de7f05a](https://github.com/PastFly/Selective-Remote/commit/fdf4d219b9938db4df8a02276f4e56281de7f05a) on the first attempt. Git tree `30e15efe7a99e0058a66f935738af79d22483655`. The last code change before that documentation commit was [ccf0798](https://github.com/PastFly/Selective-Remote/commit/ccf079831cd54c47632b5245734e2f4def38d439). The following receipts refer to Community 259 only. Test 260 remains reserved.

- macOS 15 ARM64, Xcode 16.2. All 1,230 Swift tests passed, including the window language regression. Packaged Jump and hosted clean and replacement launch checks passed. The replacement source on CI was 183.
- Sealed archive 18221897034, SHA-256 `203a06b8af438031848f280cfe5624847bfaadaa8e90bf966cc43e2f69bc80c0`, expires 6 January 2027 at 07:41:50 UTC. The downloaded archive, receipt and extracted DMG matched. The one-time recipient was retired and absence verified separately.
- Community 0.32.20 (259) DMG SHA-256 `d2f0470a5de9da935b09c95eca013da6de230e178a3237ba854a2c055e3cd164`. Bundle metadata, dependencies and ad hoc signature checks passed. All 54 Mach-O files were ARM64. 45 required macOS 15.0 and nine required 14.0.

### Installed 259 on macOS 26.6.2 ARM64

The existing isolated guest used synthetic profiles, a temporary keychain and a loopback SSH service with verified host keys. The guest had no external network route. No production credentials were used.

| Check | Result | Observation |
|---|---|---|
| Finder migration and rollback | PASS | Manual 213 → 259 → relaunch 259 → 213 in Applications. The profile ID and setting for port 3392 survived. The 259 relaunch retained two Worksets, manual order, selection, favorite and profile reference. The first confirmed 259 window appeared after a second Finder double-click. Two 65-second checks observed no authentication prompt or focus interruption. This did not test a real Cloud credential or a browser download. |
| Other Server | PASS for reopening | With macOS in English the Russian interface showed the Russian SFTP title, prompts and actions. Entered a draft, cancelled, changed the app language and reopened in English. Escape dismissed the sheet. Changing language with a draft still open was tested separately in the mounted-view regression. Russian macOS with English app remains untested. |
| Listing-only Jump | PASS | One SFTP tab with no terminal or transfers. Listing count grew from 2 to 7 with one outer and one inner authentication. Idle samples were about 5 seconds apart, consistent with [the refresh loop](../Sources/SelectiveRemote/SFTPWorkspace.swift). After Quit the server balanced one open and one close, no matching client remained, and independent SSH still answered. This does not identify individual calls in 255. |
| Tabs, Worksets and Quick Connect | PASS for these actions | Worksets preview opened without a connection. Two direct SFTP tabs shared one master. Closing one left the other usable. A Jump tab opened through Quick Connect survived closing the direct tab. Disconnect and reconnect created a new master, helper and child. Both Jump channels closed. The first sample 11 ms after observed app exit showed zero remaining clients. The separate SSH control returned 20 responses. |
| Copy and Retry | PASS on a separate complete run | An earlier run stopped during temporary directory cleanup, before validating cancellation. Its app and preferences were restored and the temporary directory was absent on the next boot. In the new run, cancellation with Keep both and a server refusal with Replace preserved the original file identity, timestamps and hash. Retry replaced it. Copy to an empty folder appeared without Refresh. The two outputs were distinct files of 10,265 bytes with identical hashes. |
| Compact layout | PASS for three rows | At about 512 × 367 captured pixels, the queue label began 42 pixels below the selected first row and 7 below the list. The row and disclosure responded separately. Selection survived zooming to two panes and back, collapse and expansion. The taller Russian view scrolled between completed, cancelled and failed rows with the file selection still visible. Measurements describe screenshot pixels, not macOS points. |
| Explicit Replace cancellation, RU | PASS | Separate GUI run with one authentication. Selected Replace before the delayed read, recorded cancellation at 6.89 s of a 27 s delay, and verified the single original file again at 31.32 s. A new Copy then produced the expected replacement. |
| Terminal through Jump | PASS | Opened Terminal from Quick Connect, then selected Connect. Two status commands returned the expected reply around a refresh of a separate SFTP tab. One interactive terminal, one exit, two balanced Jump channels. Switching back reused the same client and proxy processes. SFTP still refreshed after terminal exit. |
| Local forwarding | PASS for Start and Stop | One loopback listener and one completed channel. The client received an SSH greeting through the tunnel. Stop released the listener before Quit. Dynamic mode was checked separately below. The English footer displayed “1 tunnels” for one rule in 259. |
| Long queue | PASS for 18 actions | 18 individual Copy actions with Keep both. One expected server refusal, 17 distinct local files with verified hashes and one authentication. The list updated without Refresh. The list and queue scrolled separately. The failure remained visible near the end. Returning to compact view, collapsing and expanding kept the selected file and active tab. |
| Windows RDP | BLOCKED | No authorized password-free desktop session. No end-to-end confirmation of Local Network refusal, Settings focus, recovery, input or reconnect from Applications on 259. The historical graphics error remains unexplained. |
| First launch after browser download | BLOCKED | The separate Safari loopback trial below produced a quarantined copy. Gatekeeper refused to open it. This ad hoc package has no Apple notarization. |
| Release | NOT RUN | Keep distribution on hold. No PR, merge, release, feed change or site promotion. |

Guest restoration and shutdown were checked after each completed run. The earlier 140 captures are rendered fixtures and the 34-test local run overlaps CI. Neither is added to the 1,230 CI count.

### Additional installed checks on 259

| Check | Result | Evidence and limits |
|---|---|---|
| Quick Connect and keyboard | PARTIAL | The menu opened Quick Connect. Escape dismissed it. Reopening accepted search input. Selecting Terminal showed the requested disconnected profile. Explicit Connect opened a terminal through Jump. Sending ⌘K via the VM left a literal k in the host search. Delivery of Command to the app remains unverified. |
| Terminal inspector | FAIL on 259 | The terminal context menu opened and inspector search accepted input. A saved ungrouped snippet for the active target appeared in the library but was missing in the inspector after resizing, searching and reopening. One command returned a reply and a second tab refreshed. The fixture timed out during inspection. This diagnostic did not complete the second command or Exit. The earlier completed terminal run is separate. |
| Remote editor | PASS | Context menu → Edit → Cancel → reopen restored the original bytes. Another writer changed the file during a staged save without changing its size or timestamp. The conflict kept the draft until explicit cancellation. Reopening showed the other writer’s bytes. Four reads, one temporary draft, no publication attempts, one authentication and 18 independent control replies. |
| Folder failure and Retry | PASS for preservation, FAIL for feedback | Unsupported folder creation created nothing. No clear warning was visible in two observations. Copy created a root but the server rejected a staging subdirectory. Retry stopped at the existing root. Both attempts failed and preserved the local source. The queue clipped the recovery information. This exercised an operation refusal. A real transport interruption remains untested. |
| Dynamic forwarding | PASS on loopback | Start opened one local SOCKS5 listener. One successful CONNECT reached the expected SSH greeting. The server recorded one channel opened and one closed. Stop released the port before Quit. An earlier probe incorrectly required an all-zero bind address and port. The follow-up parsed the reply and checked the destination greeting. Remote forwarding remains untested because the fixture lacks remote listen support. |
| Safari download and quarantine | PASS on guest loopback | An isolated private window downloaded the exact 259 DMG from a single-use endpoint bound only to guest loopback. SHA-256 matched. Safari quarantine was present on the image and the Finder copy in Applications. This does not qualify a public GitHub download. |
| Finder launch of the quarantined copy | BLOCKED | macOS displayed “Selective Remote Not Opened” and could not verify the app. No new app process was observed. The operator dismissed the refusal and restored the guest. No override or quarantine change. The earlier installation from isolated media remains separate evidence. |

### Source changes after 259

The starting [checkpoint](https://github.com/PastFly/Selective-Remote/commit/8e150bc4d6d279b732087b4a081e22e3fcb2cdc5) only documented 259. **None of the following changes are in that image.**

| Change | Result on isolated fixtures |
|---|---|
| [Tunnel count](https://github.com/PastFly/Selective-Remote/commit/5a0dd0957d5b98ceccb66b9149d3235caa800ac7) | PASS. Six incorrect strings in the old footer. All 22 examples now match, covering 11 counts in two languages. |
| [Ungrouped snippets](https://github.com/PastFly/Selective-Remote/commit/b7375b0b7f00b774bddd2cd1fbc26e4c304708f4) | PASS. The old inspector produced no single or double click action in either language. The AppKit test now sees one insertion or one execution callback. Selection by identity, stored order, targets and search are covered. No command was sent to a live terminal by this test. |
| [SFTP feedback](https://github.com/PastFly/Selective-Remote/commit/d5ae5c3480ed6cf5910436e600e7c55193e7985b) | PASS. A failed folder action stays visible across background listings and adjacent completions. A partial upload warns users to check the remote tree. Command echoes and internal staging markers are filtered. If a completion arrives during a pending or failed action the next background listing picks up the change. The existing no-replace rule remains in effect. |
| [RU/EN notes](https://github.com/PastFly/Selective-Remote/commit/caa4c6935eba4d29374163a73c339f82f95d44f0) | PASS on source. Six release metadata and notes checks. Last build input tree `4c6507feb779fdaedea258e53956a4c2815cea8f`. No new DMG or CI. |

**Targeted checks.** 27 Swift tests passed in one combined run on the changed code. Earlier narrower runs overlap it. The six notes checks were separate. A synthetic AppKit window rendered the three-row queue in English and Russian in light and dark modes. Twenty captures covered widths of 690 and 1180 points and heights from 530 to 800. Four more at 690 × 530 checked independent scrolling, retained selection, the error and the Retry control. At that height scroll the file pane and transfer queue to see both messages. These are source checks. VoiceOver and the new installed UI remain open.

**Build comparison.** [Public 243](https://github.com/PastFly/Selective-Remote/commit/deafb0cbf618d6db81f6aa0db1271fd3e1230dba) used FreeRDP 3.35.0. The 259 job used 3.35.1. The [package workflow](../.github/workflows/test-dmg.yml) installs FreeRDP through Homebrew. Record the resolved version again for the next build. The package manifest and workflows did not change from 243 to 259. The build script changed the version and number and the metadata checker advanced Test reservations. The earlier local RDP failure from Applications on 243 and the historical Windows graphics error 0x112F are distinct. Neither is established as resolved.

### Previous failure and source-level regressions

**FAIL on 257, no package.** [Run 52698882370, job 163093199073](https://github.com/PastFly/Selective-Remote/actions/runs/52698882370/job/163093199073) took [aa977e4](https://github.com/PastFly/Selective-Remote/commit/aa977e4d0f777dd3674c87a9225f9558b2dc9027) on macOS 15 ARM64 on its first attempt. The 1,230-test Swift run reported two issues in one [sheet test](https://github.com/PastFly/Selective-Remote/blob/aa977e4d0f777dd3674c87a9225f9558b2dc9027/Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift#L86). The initial locale matched. The immediate post-switch read still saw the previous locale in each direction. The failure does not establish whether a subsequent display pass on macOS 15 would have updated it. There were no artifacts. The one-time recipient was retired and its absence verified. No capacity retry applies.

| Check | Result | Evidence and limits |
|---|---|---|
| [Pane height](https://github.com/PastFly/Selective-Remote/commit/da894834b0e69393f82ba4b378ebd2a0831b7711) | PASS on fixtures | The first simplified test missed a second collision. With large controls at 690 × 530 points, the switcher ended at y=109 and the pane header started at y=92. The wide layout clipped the header. The new minimum accounts for navigation and status controls. The header starts at y=117 in the compact fixture. The visible list ends at 408 and the queue label starts at 422. The [regression](../Tests/SelectiveRemoteTests/SFTPWorkspaceRegionTests.swift) now checks both headers and the switcher. |
| Rendered panels | PASS on fixtures | 140 captures in RU/EN and light/dark with 0, 1, 3 or 18 transfers. Each sequence used a 690-point workspace at heights 590, 530 and 800, then 1180 × 590 and back to 690 × 590. The views used synthetic entries, no transport and no credentials. In two window-event checks, the file list and queue scrolled independently. The active tab, selection and queue survived resizing and collapse/reopen. |
| [Language and packaging](https://github.com/PastFly/Selective-Remote/commit/ccf079831cd54c47632b5245734e2f4def38d439) | PASS locally | The [test](../Tests/SelectiveRemoteTests/SFTPConnectionSheetLanguageTests.swift) waits up to two seconds for the mounted title in each direction, switches back and verifies the draft. Separate window fixtures exercised Cancel and Escape, reopening in the other language without committing edits. 34 targeted Swift tests passed in a single isolated run on macOS 26.6.2 ARM64, plus five metadata tests. Shell syntax, workflow lint and diff checks passed. |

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

1. **BLOCKED · first launch from a browser download.** Gatekeeper refused 265 in the isolated guest. A supported first launch with natural quarantine is required for an ordinary download claim. Public GitHub delivery is **NOT RUN**. Keep the original safeguards.
2. **BLOCKED · live Windows desktop.** No authorized password-free session. Local Network denial, Settings focus, access recovery, desktop, input, reconnect and disconnect from Applications need a matched session. The FreeRDP version change does not establish that the historical graphics failure `0x112F` was fixed.
3. **NOT RUN on 265.** Three physical displays, an existing Cloud session with Keychain cancel, denial and explicit retry, full keyboard and VoiceOver coverage, and remote forwarding on a supporting isolated server. The two quiet launches used local profiles.
4. **Review and distribution on hold.** Compare [main and the package source](https://github.com/PastFly/Selective-Remote/compare/05609ae4ede8a6ccfde048dac88bce2220e52ac1...86339866e9ab3cc7e850e5cf042eeb8cfc708509). Retain reservations through 265/266. The closed job covers the package source only. Opening a PR to main triggers more CI. Required review, PR checks, merge and post-merge CI are outstanding. A limited manual pre-release would require an explicit decision on the open criteria, transparent limitations and a separate publication decision. No change to either update channel, the site or production.

[Русский список изменений](../CHANGELOG.md) · [English changelog](../CHANGELOG_EN.md)
