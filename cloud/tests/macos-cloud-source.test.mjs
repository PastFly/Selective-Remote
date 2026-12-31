import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import test from "node:test";
import { validateVaultDocument } from "../public/vault-model.js";

const sourceRoot = new URL("../../Sources/SelectiveRemote/", import.meta.url);

test("macOS Cloud foundation keeps sessions in device-only unified Keychain storage", async () => {
  const [client, store, envelope, unified] = await Promise.all([
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSessionStore.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSecureEnvelopeStore.swift", sourceRoot), "utf8"),
    readFile(new URL("UnifiedCredentialVault.swift", sourceRoot), "utf8"),
  ]);
  assert.match(store, /local\.selectiveremote\.cloud\.session\.v1/);
  assert.match(unified, /kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly/);
  assert.match(envelope, /UnifiedCredentialVault\.shared/u);
  assert.doesNotMatch(store + envelope, /UserDefaults/);
  assert.match(client, /Bearer.*Authorization/);
  assert.match(client, /http\.statusCode == 401[\s\S]*removeToken/);
  assert.match(client, /no-store.*Cache-Control/);
});

test("macOS Team crypto source pins the browser protocol labels and strict JWK shape", async () => {
  const [source, identity, unified] = await Promise.all([
    readFile(new URL("CloudTeamCrypto.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamDeviceIdentity.swift", sourceRoot), "utf8"),
    readFile(new URL("UnifiedCredentialVault.swift", sourceRoot), "utf8"),
  ]);
  assert.match(source, /selective-remote\/team-device-key\/v1/);
  assert.match(source, /selective-remote\/team-vault-wrapper\/v1/);
  assert.match(source, /selective-remote\/team-vault-wrapper-key\/v1/);
  assert.match(source, /selective-remote\/team-vault-payload\/v1/);
  assert.match(source, /actualKeys == \["crv", "ext", "key_ops", "kty", "x", "y"\]/);
  assert.match(source, /P256\.KeyAgreement\.PublicKey/);
  assert.match(source, /hkdfDerivedSymmetricKey/);
  assert.match(source, /AES\.GCM\.(seal|SealedBox)/);
  assert.match(identity, /local\.selectiveremote\.cloud\.team-device-key\.v1/);
  assert.match(unified, /kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly/);
  assert.match(identity, /savePrivateKeyIfAbsent/);
  assert.doesNotMatch(identity, /UserDefaults/);
});

test("macOS Team payload transport persists ciphertext-only offline snapshots", async () => {
  const [client, crypto, snapshots] = await Promise.all([
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamCrypto.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultSnapshotStore.swift", sourceRoot), "utf8"),
  ]);
  assert.match(crypto, /static func encryptPayload/);
  assert.match(crypto, /static func decryptPayload/);
  assert.match(crypto, /payloadContentHashMismatch/);
  assert.match(client, /Idempotency-Key/);
  assert.match(client, /http\.statusCode == 200 \|\| http\.statusCode == 409/);
  assert.match(client, /key-devices/);
  assert.match(snapshots, /\.write\(to: url, options: \[\.atomic\]\)/);
  assert.match(snapshots, /posixPermissions: 0o600/);
  assert.doesNotMatch(snapshots, /\b(?:let|var)\s+(?:vaultKey|plaintext|password|token)\b/iu);
});

test("macOS Team Vault coordinator preserves causal dirty and conflict state", async () => {
  const coordinator = await readFile(
    new URL("CloudTeamVaultSyncCoordinator.swift", sourceRoot),
    "utf8",
  );
  assert.match(coordinator, /actor SelectiveRemoteTeamVaultSyncCoordinator/);
  assert.match(coordinator, /case rotationRequired/);
  assert.match(coordinator, /case remoteRevisionRollback/);
  assert.match(coordinator, /case remoteRevisionDivergence/);
  assert.match(coordinator, /localRevision > local\.syncedLocalRevision/);
  assert.match(coordinator, /return \.conflict\(\.init\(local: localVersion, remote: remoteVersion\)\)/);
  assert.match(coordinator, /macos:team-vault:/);
  assert.match(coordinator, /try commit\(staged, replacing: current\)/);
  assert.match(coordinator, /snapshots\.saveIfCurrent\(next, endpoint: endpoint, replacing: expected\)/);
  assert.match(coordinator, /write\.revision == expectedServerRevision/);
  assert.match(coordinator, /func resolveConflict\(/);
  assert.match(coordinator, /latestRemote == conflict\.remote/);
  assert.match(coordinator, /baseRevision: latestRemote\.revision/);
  assert.match(coordinator, /return try await push\(teamID: teamID, vaultID: vaultID, identity: identity\)/);
  assert.match(coordinator, /revalidated == current/);
  assert.match(coordinator, /func initialize\(/);
  assert.match(coordinator, /wrappers: wrappers/);
});

test("macOS automatically provisions and synchronizes Team Vaults while unlocked", async () => {
  const [client, coordinator, autoSync, app] = await Promise.all([
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultSyncCoordinator.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultAutoSync.swift", sourceRoot), "utf8"),
    readFile(new URL("SelectiveRemoteApp.swift", sourceRoot), "utf8"),
  ]);
  assert.match(client, /func grantSharedVaultWrapper\(/);
  assert.match(client, /\/wrappers/);
  assert.match(coordinator, /func provisionMissingWrappers\(/);
  assert.match(coordinator, /actor\.membershipID == remoteVersion\.wrapper\.membershipID/);
  assert.match(autoSync, /pollInterval: Duration = \.seconds\(15\)/);
  assert.match(autoSync, /case \.localChanges:/);
  assert.match(autoSync, /resolveRecordConflictsKeepingNewest/u);
  assert.doesNotMatch(autoSync, /func initialize\(/);
  assert.match(app, /appLock\.isLocked/);
  assert.match(app, /teamVaultAutoSync\.stop\(\)/);
});

test("Host context menu opens a real encrypted Team Vault share flow", async () => {
  const [content, sharing, coordinator] = await Promise.all([
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudProfileShareView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultSyncCoordinator.swift", sourceRoot), "utf8"),
  ]);
  assert.match(content, /Share with Team/);
  assert.match(content, /SelectiveRemoteCloudProfileShareView/);
  assert.match(sharing, /boundClient\.teamKeyDevices/);
  assert.match(sharing, /coordinator\.initialize/);
  assert.match(sharing, /coordinator\.stage/);
  assert.match(sharing, /coordinator\.push/);
  assert.match(sharing, /includePassword = false/);
  assert.match(sharing, /authenticateDeviceOwner/);
  assert.match(sharing, /credentialsForShare/);
  assert.match(sharing, /SelectiveRemoteHostFolderPath\.normalize\(sharedFolder\)/);
  assert.match(sharing, /text: \$teamSearch/u);
  assert.match(sharing, /Cloud receives E2EE ciphertext only/);
  assert.match(coordinator, /enum SelectiveRemoteTeamVaultSyncError: LocalizedError, Equatable/);
  assert.match(coordinator, /case \.missingDeviceWrapper:[\s\S]*?wrapper будет выдан автоматически/);
  assert.doesNotMatch(coordinator, /выдайте недостающие wrappers/);
  assert.match(sharing, /catch SelectiveRemoteTeamVaultSyncError\.missingDeviceWrapper/);
  assert.match(sharing, /needsDeviceWrapper = true/);
  assert.match(sharing, /Открыть Team Vaults в браузере/);
});

test("macOS Team Vault record workflow mirrors the bounded browser causal model", async () => {
  const model = await readFile(new URL("CloudVaultRecordModel.swift", sourceRoot), "utf8");
  assert.match(model, /static let schemaVersion = 1/);
  assert.match(model, /case host[\s\S]*case credential[\s\S]*case snippet[\s\S]*case forwarding/);
  assert.match(model, /maximumBytes = 24 \* 1024 \* 1024/);
  assert.match(model, /maximumEntities = 10_000/);
  assert.match(model, /case left, right, equal, concurrent/);
  assert.match(model, /incompleteConflictResolutions/);
  assert.match(model, /func prepareRecordConflict\(/);
  assert.match(model, /func resolveRecordConflicts\(/);
  assert.match(model, /resolvedPayload: resolved\.encoded\(\)/);
});

test("macOS exposes a complete-choice conflict review without rendering secrets", async () => {
  const [review, settings] = await Promise.all([
    readFile(new URL("CloudVaultConflictReviewView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(review, /Resolve and Sync/);
  assert.match(review, /choices\.count == conflicts\.count/);
  assert.match(review, /conflicts\.allSatisfy \{ choices\[\$0\.id\] != nil \}/);
  assert.match(review, /values\["title"\]/);
  assert.doesNotMatch(review, /values\["(?:secret|body|username)"\]/);
  assert.match(review, /must-not-render/);
  assert.match(settings, /Open Test Conflict/);
  assert.match(settings, /sends nothing to Cloud/);
});

test("macOS Cloud settings expose device-bound sign-in and native Team management", async () => {
  const [settings, accountViews, teamManagement, teamWindow, client, sessions, envelope] = await Promise.all([
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudAccountViews.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamManagementView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamManagementWindow.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSessionStore.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSecureEnvelopeStore.swift", sourceRoot), "utf8"),
  ]);
  assert.match(accountViews, /SecureField/);
  assert.doesNotMatch(accountViews, /@AppStorage/);
  assert.match(accountViews, /Create New Account/);
  assert.match(accountViews, /Registration is currently disabled on this server/);
  assert.match(accountViews, /Confirm Password/);
  assert.match(accountViews, /Verify Your Email/);
  assert.match(settings, /identityManager\.identity/);
  assert.match(settings, /publicKey: identity\.publicKey/);
  assert.match(settings, /restoreStoredSession/);
  assert.match(settings, /client\.currentAccount\(endpoint: url, session: session\)/);
  assert.match(settings, /NativeCloudWorkspace\.bindCloudIdentity\(endpoint: url, accountID: accountID, deviceID: deviceID\)/);
  assert.match(settings, /client\.teams/);
  assert.match(settings, /client\.sharedVaults/);
  assert.match(settings, /client\.logout/);
  assert.match(settings, /client\.register/);
  assert.match(settings, /onManage: \{ openWindow\(id: SelectiveRemoteWindowID\.teams\) \}/u);
  assert.match(teamWindow, /SelectiveRemoteCloudTeamManagementView\(/u);
  assert.match(settings, /metadata\?\.registrationEnabled == true/);
  assert.match(accountViews, /Teams & Shared Vaults/);
  assert.match(teamManagement, /NavigationSplitView/);
  assert.match(teamManagement, /client\.createTeam/);
  assert.match(teamManagement, /client\.teamMembers/);
  assert.match(teamManagement, /client\.teamMembersPage/);
  assert.match(client, /validTeamMembersJSON\(data\)[\s\S]*legacy\.members/u);
  assert.match(teamManagement, /TextField\([\s\S]*text: \$memberSearch/u);
  assert.match(teamManagement, /memberRoleFilter/);
  assert.match(teamManagement, /client\.inviteTeamMember/);
  assert.match(teamManagement, /client\.createTeamInvitationLink/);
  assert.match(teamManagement, /client\.pendingTeamInvitations/);
  assert.match(teamManagement, /client\.acceptTeamInvitation/);
  assert.match(teamManagement, /client\.cancelTeamInvitation/);
  assert.match(teamManagement, /client\.createSharedVault/);
  assert.match(teamManagement, /client\.renameSharedVault/);
  assert.match(teamManagement, /SelectiveRemoteTeamVaultAutoSync\.shared\.synchronizeOnce/);
  assert.match(teamManagement, /SelectiveRemoteCloudTeamHostDirectoryView\(/u);
  assert.match(teamWindow, /onOpenHosts\(\.init\(teamID: team\.id, title: team\.name, hostID: host\.id\)\)/u);
  assert.match(teamWindow, /model\.requestedTeamHostsRoute = route/u);
  assert.match(teamManagement, /@\\\(member\.username\)/);
  assert.doesNotMatch(teamManagement, /Text\(member\.email\)/);
  assert.match(teamManagement, /invitationEmail|TextField\("Email"/);
  assert.match(client, /email: normalizedEmail, type: "email"/);
  assert.match(client, /v1\/auth\/register/);
  assert.match(client, /verificationRequired/);
  assert.match(client, /validLoginJSON/);
  assert.match(client, /"displayName", "createdAt"/u);
  assert.match(client, /validTeamsJSON/);
  assert.match(client, /validTeamMembersJSON/);
  assert.match(client, /deviceID/);
  assert.match(envelope, /UnifiedCredentialVault\.shared/u);
  assert.doesNotMatch(sessions + envelope, /UserDefaults/);
});

test("macOS groups Cloud and Settings in the sidebar footer and preserves outline disclosure", async () => {
  const [content, service, hosts, rows] = await Promise.all([
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("SyncStatusUtilityView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("PersistentOutlineRows.swift", sourceRoot), "utf8"),
  ]);
  const sidebarFooter = content.match(/\.safeAreaInset\(edge: \.bottom, spacing: 0\) \{[\s\S]*?\.background \{/u)?.[0] ?? "";
  assert.match(sidebarFooter, /accessibilityIdentifier\("sidebar.settings"\)\s*CloudSyncMenu\(/u);
  assert.match(sidebarFooter, /onCloud: \{ openCloudManagement\(\) \},\s*onSync: \{ showsSyncCenter = true \}/u);
  assert.doesNotMatch(content, /sidebarCloudExpanded|Облачные сервисы/u);
  assert.match(service, /english \? "Sync Center" : "Центр синхронизации"/u);
  assert.match(service, /english \? "Cloud Management" : "Управление Cloud"/u);
  assert.match(content, /private func openCloudManagement\(\) \{\s*refreshCloudSessionAvailability\(userInitiated: true\) \{ available in\s*if available \{ openWindow\(id: SelectiveRemoteWindowID\.teams\) \}/u);
  assert.match(content, /SelectiveRemote\.personal-host\.expanded-folders\.v1/u);
  assert.match(hosts, /SelectiveRemote\.team-host\.expanded-teams\.v1/u);
  assert.match(hosts, /SelectiveRemote\.team-host\.expanded-folders\.v1/u);
  assert.match(rows, /DisclosureGroup\(isExpanded:/u);
  assert.match(rows, /@Binding var expandedIDs/u);
});

test("macOS keeps Hosts navigation stable and gates Team UI behind a Cloud session", async () => {
  const [content, hosts, teamManagement] = await Promise.all([
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamManagementView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(content, /private let primaryMainAreas: \[MainArea\] = \[\s*\.connectionCenter, \.worksets, \.hosts, \.ssh, \.terminal, \.sftp\b/u);
  assert.match(content, /private let secondaryMainAreas[\s\S]*\.sessionLogs/u);
  assert.match(content, /sidebarHostSearchBinding/u);
  assert.match(content, /SelectiveRemote\.sidebar-host-quick-access-visible\.v1/u);
  assert.match(content, /private var showsHostQuickAccess: Bool \{\s*sidebarConnectionsOnly \|\| sidebarHostQuickAccessVisible\s*\}/u);
  assert.match(content, /Показывать Host Shelf/u);
  assert.match(content, /if showsHostQuickAccess \{[\s\S]*Picker\("", selection: \$hostScope\)/u);
  assert.match(content, /if cloudSessionAvailable \|\| !teamHosts\.hosts\.isEmpty/u);
  assert.match(content, /SelectiveRemoteCloudOnboardingSheet/u);
  assert.match(content, /personalHostsManagementDetail/u);
  assert.match(content, /selectedHostID: \$selectedTeamHostID/u);
  assert.match(hosts, /@Binding var selectedHostID: UUID\?/u);
  assert.match(teamManagement, /navigationSplitViewColumnWidth\(min: \d+, ideal: \d+, max: \d+\)/u);
  assert.match(teamManagement, /accessibilityIdentifier\("team-management-team-search"\)/u);
  assert.doesNotMatch(teamManagement, /\.searchable\(/u);
});

test("connection checks preserve the signed-in account and inventory failures stay isolated", async () => {
  const settings = await readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8");
  const checkConnection = settings.match(/private func checkConnection\(\)[\s\S]*?\n    \}\n\n    @MainActor/u)?.[0] ?? "";
  assert.match(checkConnection, /refreshCloudMetadata/);
  assert.doesNotMatch(checkConnection, /restoreStoredSession|resetAccountPresentation|loadInventory/);
  assert.match(settings, /private func refreshCloudMetadata\(\) async -> URL\?/);
  assert.match(settings, /personalVaultLoadErrorMessage/);
  assert.match(settings, /do \{[\s\S]*client\.personalVault[\s\S]*\} catch \{[\s\S]*personalVaultLoadErrorMessage[\s\S]*\}\n\n        do \{[\s\S]*client\.teams/u);
  assert.match(settings, /Register on the Website/);
});

test("macOS Cloud commands use the supported settings action and backwards-compatible portal URLs", async () => {
  const [application, client, settings] = await Promise.all([
    readFile(new URL("SelectiveRemoteApp.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(application, /@Environment\(\\\.openSettings\)/);
  assert.match(application, /openSettings\(\)/);
  assert.doesNotMatch(application, /showSettingsWindow:/);
  assert.match(application, /SelectiveRemoteCloudPortalURL\.login\(endpoint: endpoint\)/);
  assert.match(client, /URLQueryItem\(name: "auth", value: "login"\)/);
  assert.match(client, /URLQueryItem\(name: "auth", value: "registration"\)/);
  assert.match(settings, /SelectiveRemoteCloudPortalURL\.registration/);
  assert.doesNotMatch(`${application}\n${settings}`, /appending\(path: "login"\)|cloud\.pastfly\.ru\/login/);
});

test("macOS Personal Vault first upload is encrypted, explicit and non-destructive", async () => {
  const [sync, settings, appSettings] = await Promise.all([
    readFile(new URL("CloudPersonalVaultSync.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
    readFile(new URL("UpdateExperienceView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(sync, /PBKDF2-SHA256\+A256KW/);
  assert.match(sync, /600_000/);
  assert.match(sync, /selective-remote:vault-envelope:v1/);
  assert.match(sync, /AES\.GCM\.seal/);
  assert.match(sync, /wrapRFC3394/);
  assert.match(sync, /remoteVaultNotEmpty/);
  assert.match(sync, /uploadConflict/);
  assert.match(settings, /includePersonalVaultCredentials = false/);
  assert.match(settings, /authenticateDeviceOwner/);
  assert.match(settings, /guard remote\.revision == 0/);
  assert.match(settings, /Task\.detached/);
  assert.match(settings, /personalVaultRecoveryPhrase = ""/);
  assert.match(appSettings, /CloudSettingsView\(model: model\)/);
});


test("browser and macOS share the bounded Team Host record fixture", async () => {
  const fixtureURL = new URL(
    "../../Tests/SelectiveRemoteTests/Fixtures/team-host-record-v1.json",
    import.meta.url,
  );
  const fixture = validateVaultDocument(JSON.parse(await readFile(fixtureURL, "utf8")));
  assert.equal(fixture.records.length, 2);

  const browser = fixture.records.find((record) => record.id === "33333333-3333-4333-8333-333333333333");
  assert.deepEqual(Object.keys(browser.data).sort(), ["address", "title"]);
  assert.equal(browser.data.address, "ssh://deployer@bastion.example.invalid:2222");

  const mac = fixture.records.find((record) => record.id === "77777777-7777-4777-8777-777777777777");
  assert.deepEqual(
    Object.keys(mac.data).sort(),
    ["address", "connectionType", "profile", "title", "username"],
  );
  const decodedProfile = JSON.parse(Buffer.from(mac.data.profile, "base64url").toString("utf8"));
  assert.equal(decodedProfile.id, mac.id);
  assert.equal(decodedProfile.connectionType, "rdp");
  assert.equal(decodedProfile.host, mac.data.address);
  assert.equal(decodedProfile.username, mac.data.username);
});

test("macOS accepts encrypted browser organization without weakening Host structure", async () => {
  const hosts = await readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8");
  assert.match(hosts, /organizationKeys: Set<String> = \["folder", "tags", "description"\]/u);
  assert.match(hosts, /let structuralKeys = keys\.subtracting\(organizationKeys\)/u);
  assert.match(hosts, /input = try applyingOrganization\(data, to: input, published: snapshot\.publication != nil\)/u);
});

test("macOS projects Team Hosts separately and connects without Personal persistence", async () => {
  const [hosts, autoSync, content, appModel, terminal] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultAutoSync.swift", sourceRoot), "utf8"),
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("AppModel.swift", sourceRoot), "utf8"),
    readFile(new URL("TerminalWorkspace.swift", sourceRoot), "utf8"),
  ]);
  assert.match(hosts, /final class SelectiveRemoteTeamHostStore: ObservableObject/);
  assert.match(hosts, /browserKeys[\s\S]*"title", "address"/);
  assert.match(hosts, /macOSKeys[\s\S]*"connectionType", "profile"/);
  assert.match(hosts, /selective-remote\/team-host\/v1/);
  assert.match(hosts, /sshIdentityID = nil/);
  assert.match(hosts, /redirectedFolders = \[\]/);
  assert.match(hosts, /clipboardMode = \.disabled/);
  assert.doesNotMatch(hosts, /profiles\.append|model\.profiles/);

  assert.match(autoSync, /case let \.synchronized\(value\)/);
  assert.match(autoSync, /case let \.uploaded\(value\)/);
  assert.match(autoSync, /await snapshotConsumer\(materialized\)/);
  assert.match(autoSync, /func stop\(\) async[\s\S]*snapshotConsumer\(\[\]\)/);

  assert.match(content, /case hosts = "Hosts"/);
  assert.match(content, /case personal[\s\S]*case team/u);
  assert.match(content, /Picker\("", selection: \$hostScope\)/u);
  assert.match(content, /private enum PersonalHostCollectionSurface:[\s\S]*case sidebar[\s\S]*case navigator/u);
  assert.match(content, /profileCollection\(surface: \.sidebar\)/u);
  assert.match(content, /profileCollection\(surface: \.navigator\)/u);
  assert.match(content, /hostScopePresentationID = UUID\(\)/u);
  assert.match(content, /personalHostSidebarPresentationID = UUID\(\)/u);
  assert.match(content, /personalHostNavigatorPresentationID = UUID\(\)/u);
  assert.match(content, /refreshHostPresentations\(\)/u);
  assert.match(content, /showsPersonalHostSelection\(on: surface\)/u);
  assert.doesNotMatch(content, /List\(selection: Binding\(/u);
  assert.match(content, /private var personalHostNavigatorFooter: some View/u);
  assert.match(content, /ru: "Добавить Host", en: "Add Host"/u);
  assert.doesNotMatch(content, /@State private var personalHostsPresentationID/u);
  assert.match(content, /ForEach\(primaryMainAreas\)/u);
  assert.match(content, /ru: "Инструменты"/u);
  assert.match(content, /SelectiveRemoteTeamHostsView/);
  assert.match(content, /ephemeral: true/);
  assert.match(appModel, /func connectTeamHost\(/);
  assert.match(appModel, /allowsStoredCredentials: false/);
  assert.match(appModel, /persistsProfileState: false/);
  assert.doesNotMatch(
    appModel.match(/func connectTeamHost\([\s\S]*?\n    \}\n\n    func sshConnectionSettings/u)?.[0] ?? "",
    /profiles\.append/,
  );
  assert.match(terminal, /var isEphemeral: Bool/);
  assert.match(terminal, /tabs\.filter \{ !\$0\.isEphemeral \}\.map/);
});


test("macOS Team Host controls expose writes only through the encrypted role-aware service", async () => {
  const [hosts, editor, mutation] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostEditor.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostMutation.swift", sourceRoot), "utf8"),
  ]);
  assert.match(hosts, /writableVaults[\s\S]*isWritable\(role:/u);
  assert.match(hosts, /if host\.publication == nil && SelectiveRemoteTeamHostDocumentMutation\.isWritable\(role: host\.role\)/u);
  assert.match(hosts, /\.create\(profile, credentials\)/u);
  assert.match(hosts, /\.update\(recordID:/u);
  assert.match(hosts, /\.delete\(recordID:/u);
  assert.match(hosts, /delivery\.bind\(snapshot\)/u);
  assert.match(hosts, /store\.replaceVault\(with: boundSnapshot\)/u);
  assert.doesNotMatch(hosts, /model\.profiles|profiles\.append/u);
  assert.match(editor, /Shared passwords are encrypted inside Team Vault/u);
  assert.match(editor, /SecureField/u);
  assert.match(mutation, /case \.readOnlyRole/u);
  assert.match(mutation, /coordinator\.refresh/u);
  assert.match(mutation, /coordinator\.stage/u);
  assert.match(mutation, /coordinator\.push/u);
});


test("macOS Team Host credentials stay inside the encrypted Team Vault lifecycle", async () => {
  const [hosts, editor, mutation] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostEditor.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostMutation.swift", sourceRoot), "utf8"),
  ]);
  assert.match(hosts, /let credentials: SelectiveRemoteTeamHostCredentials/u);
  assert.match(hosts, /record\.type == \.credential/u);
  assert.match(hosts, /credentials\.keys\.allSatisfy\(hostIDs\.contains\)/u);
  assert.match(hosts, /host\.credentials\.password/u);
  assert.match(editor, /Shared Password \(Team Vault\)/u);
  assert.match(mutation, /selective-remote\/team-host-credential\/v1/u);
  assert.match(mutation, /"sourceID": \.string\(recordID\.canonicalCloudString\)/u);
  assert.match(mutation, /isCredential\(record, for: recordID\)/u);
  assert.match(mutation, /credentialTombstones/u);
  assert.doesNotMatch(hosts, /KeychainService\.savePassword/u);
  assert.doesNotMatch(mutation, /KeychainService\.savePassword/u);
});


test("macOS Team Hosts expose nested shared folders, tags, filtering, and drag-and-drop", async () => {
  const [hosts, editor, tree] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostEditor.swift", sourceRoot), "utf8"),
    readFile(new URL("HostFolderTree.swift", sourceRoot), "utf8"),
  ]);
  assert.match(hosts, /safe\.group = input\.group/u);
  assert.match(hosts, /safe\.tags = input\.tags/u);
  assert.match(hosts, /safe\.profileDescription = input\.profileDescription/u);
  assert.match(hosts, /@Binding var searchText: String/u);
  assert.match(hosts, /selectedFolder/u);
  assert.match(hosts, /SelectiveRemotePersistentOutlineRows\([\s\S]*outlineItems\(in: teamID\)/u);
  assert.match(hosts, /SelectiveRemote\.team-host\.expanded-folders\.v1/u);
  assert.match(hosts, /identity: SelectiveRemoteHostDragIdentity\.teamHost\(host\.id\)\.value/u);
  assert.match(hosts, /moveTeamItem/u);
  assert.match(hosts, /SelectiveRemoteHostFolderOrganizer\.move/u);
  assert.match(tree, /SelectiveRemoteTeamHostOutlineItem/u);
  assert.match(tree, /groupedChildFolders\(parent: parent, entries: entries\) \{ \$0\.profile\.folderOrderPath \}/u);
  assert.match(tree, /let prefix = parent\.isEmpty \? "" : "\\\(parent\)\/"/u);
  assert.match(tree, /prefix \+ \$0\.key, \$0\.value/u);
  assert.match(editor, /Теги через запятую/u);
  assert.match(editor, /Папка/u);
  assert.match(editor, /profile\.group = folder/u);
  assert.match(editor, /profile\.tags = parsedTags/u);
});


test("macOS Team Hosts keep per-user connection settings local and secret-free", async () => {
  const [hosts, personal] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostPersonalSettings.swift", sourceRoot), "utf8"),
  ]);
  assert.match(personal, /SelectiveRemote\.team-host\.personal-settings\.v1/u);
  assert.match(personal, /UserDefaults/u);
  assert.match(personal, /func appliedProfile\(/u);
  assert.match(personal, /endpoint: String/u);
  assert.match(personal, /do not change the shared Host/u);
  assert.doesNotMatch(personal, /password|secret|Keychain/u);
  assert.match(hosts, /personalSettingsStore\.appliedProfile\(/u);
  assert.match(hosts, /personalSettingsHost/u);
});


test("macOS Team Hosts nest teams and folders and expose SSH tools", async () => {
  const [hosts, editor, content, sftp] = await Promise.all([
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostEditor.swift", sourceRoot), "utf8"),
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("SFTPWorkspace.swift", sourceRoot), "utf8"),
  ]);
  assert.match(hosts, /DisclosureGroup\(/u);
  assert.match(hosts, /Label\(teamName\(teamID\), systemImage: "person\.3\.fill"\)/u);
  assert.match(hosts, /SelectiveRemotePersistentOutlineRows\([\s\S]*outlineItems\(in: teamID\)/u);
  assert.match(editor, /ru: "Порт", en: "Port"/u);
  assert.match(editor, /profile\.sshPort = port/u);
  assert.match(hosts, /onOpenSFTP/u);
  assert.match(content, /private func openTeamSFTP/u);
  assert.match(content, /temporaryPassword: temporaryPassword/u);
  assert.match(sftp, /let temporaryPassword: String\?/u);
  assert.match(sftp, /temporaryPassword: request\.temporaryPassword/u);
});


test("macOS Team Host personal settings preserve per-Mac display selection", async () => {
  const personal = await readFile(
    new URL("CloudTeamHostPersonalSettings.swift", sourceRoot),
    "utf8",
  );
  assert.match(personal, /var selectedDisplayIDs: Set<String>\?/u);
  assert.match(personal, /DisplayManager\(\)\.currentDisplays\(\)/u);
  assert.match(personal, /MonitorMapView\(/u);
  assert.match(personal, /profile\.selectedDisplayIDs = selectedDisplayIDs/u);
  assert.match(personal, /profile\.primaryDisplayID = primaryDisplayID/u);
  assert.match(personal, /private func toggleDisplay/u);
  assert.match(personal, /guard selected\.count > 1/u);
});


test("macOS credentials, Cloud session, and device keys share one Keychain item", async () => {
  const [envelope, unified, session, teamDevice] = await Promise.all([
    readFile(new URL("CloudSecureEnvelopeStore.swift", sourceRoot), "utf8"),
    readFile(new URL("UnifiedCredentialVault.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSessionStore.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamDeviceIdentity.swift", sourceRoot), "utf8"),
  ]);
  assert.match(envelope, /local\.selectiveremote\.cloud\.secure-envelope\.v1/u);
  assert.match(envelope, /var sessionToken: String\?/u);
  assert.match(envelope, /var teamDevicePrivateKeys: \[String: Data\]/u);
  assert.match(envelope, /var personalVaultKeyMaterials: \[String: Data\]/u);
  assert.match(envelope, /UnifiedCredentialVault\.shared\.readProtectedData/u);
  assert.match(envelope, /UnifiedCredentialVault\.shared\.saveProtectedData/u);
  assert.match(unified, /local\.selectiveremote\.credentials\.unified\.v1/u);
  assert.match(unified, /kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly/u);
  assert.match(unified, /exportedSecrets[\s\S]*isProtectedDataKey/u);
  assert.match(session, /SelectiveRemoteCloudSecureEnvelopeStore/u);
  assert.match(session, /legacyService = "local\.selectiveremote\.cloud\.session\.v1"/u);
  assert.match(teamDevice, /SelectiveRemoteCloudSecureEnvelopeStore/u);
  assert.match(teamDevice, /legacyService = "local\.selectiveremote\.cloud\.team-device-key\.v1"/u);
  assert.doesNotMatch(envelope, /teamID|vaultID|hostID/u);
});

test("macOS surfaces username Team invitations and uses a roomier settings window", async () => {
  const [prompt, app, settings] = await Promise.all([
    readFile(new URL("CloudTeamInvitationPrompt.swift", sourceRoot), "utf8"),
    readFile(new URL("SelectiveRemoteApp.swift", sourceRoot), "utf8"),
    readFile(new URL("UpdateExperienceView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(prompt, /pendingTeamInvitations/u);
  assert.match(prompt, /acceptTeamInvitation/u);
  assert.match(prompt, /Приглашение в команду/u);
  assert.match(prompt, /Позже/u);
  assert.match(prompt, /Task\.sleep\(for: \.seconds\(60\)\)/u);
  assert.match(app, /SelectiveRemoteCloudTeamInvitationPrompt/u);
  assert.match(settings, /\.frame\(minWidth: 760, idealWidth: 820, minHeight: 600, idealHeight: 680\)/u);
});

test("macOS Team management uses a resizable window and preserves invitation actions and error mapping", async () => {
  const [application, management, client, records, sync] = await Promise.all([
    readFile(new URL("SelectiveRemoteApp.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamManagementView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudVaultRecordModel.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultAutoSync.swift", sourceRoot), "utf8"),
  ]);
  const teamScene = application.match(/id: SelectiveRemoteWindowID\.teams\) \{[\s\S]*?(?=\n\s*Settings \{)/u)?.[0] ?? "";
  assert.match(teamScene, /SelectiveRemoteCloudTeamManagementWindow\(\)/u);
  assert.match(teamScene, /\.defaultSize\(width:[\s\S]*?\.windowResizability\(\.contentMinSize\)/u);
  assert.match(management, /NavigationSplitView/u);
  assert.match(management, /invitationOptions\(team\)/u);
  assert.match(management, /Пригласить по username/u);
  assert.match(management, /Активные приглашения/u);
  assert.match(client, /case "team_member_exists"/u);
  assert.match(client, /case "account_not_found"/u);
  assert.match(records, /mergedKeepingNewest/u);
  assert.match(sync, /resolveRecordConflictsKeepingNewest/u);
});

test("macOS Personal Hosts use an unambiguous drag gesture and visible nested-folder creator", async () => {
  const [content, teamEditor] = await Promise.all([
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHostEditor.swift", sourceRoot), "utf8"),
  ]);
  const personalDragSources = [...content.matchAll(/SelectiveRemoteHostDragIdentity\.personalHost\(item\.id\)\.value/gu)];
  assert.ok(personalDragSources.length >= 2);
  assert.match(content, /\.dropDestination\(for: String\.self\)/u);
  assert.match(content, /Новая папка для выбранного Host/u);
  assert.match(content, /Родительская папка/u);
  assert.match(content, /Работа\/Серверы\/Linux/u);
  assert.match(content, /Символ \/ создаёт вложенный уровень папки/u);
  assert.match(teamEditor, /Работа\/Серверы\/Linux/u);
});


test("macOS Personal Vault auto-sync preserves encrypted credentials without extra Keychain items", async () => {
  const [sync, crypto, settings, app, snippets, credentials, importer, reconciliation] = await Promise.all([
    readFile(new URL("CloudPersonalVaultAutoSync.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudPersonalVaultSync.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
    readFile(new URL("SelectiveRemoteApp.swift", sourceRoot), "utf8"),
    readFile(new URL("TerminalCommandHistory.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudPersonalVaultCredentials.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudPersonalVaultImport.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudPersonalVaultReconciliation.swift", sourceRoot), "utf8"),
  ]);
  assert.doesNotMatch(sync, /!material\.includesCredentials/u);
  assert.match(sync, /SelectiveRemotePersonalVaultCrypto\.open/u);
  assert.match(sync, /\$0\.type == \.credential/u);
  assert.match(sync, /personalVaultKeyMaterials/u);
  assert.match(sync, /legacyService = "local\.selectiveremote\.cloud\.personal-vault-key\.v1"/u);
  assert.match(sync, /removeLegacy\(endpoint:/u);
  assert.match(crypto, /static func open\(/u);
  assert.match(settings, /var personalVaultAutoSyncConfigured: Bool \{ personalVaultSetup == \.connected \}/u);
  assert.match(settings, /personalVaultSetup = \.connected/u);
  assert.match(settings, /try await enrollment\.unlockExistingVault\(\s*session: session,/u);
  assert.doesNotMatch(settings, /Background sync is disabled/u);
  assert.match(sync, /func checkForChanges\(/u);
  assert.match(sync, /enum CheckResult: Sendable/u);
  assert.match(sync, /func acceptDownload\(/u);
  assert.match(sync, /SelectiveRemotePersonalVaultReconciliation\.reconcile/u);
  assert.match(sync, /personalVaultRevision\(/u);
  assert.match(reconciliation, /if try equivalent\(before\[id\], changed\) \{ continue \}/u);
  assert.match(app, /runPersonalVaultInboundSyncLoop/u);
  assert.match(app, /Task\.sleep\(for: \.seconds\(15\)\)/u);
  assert.match(app, /KeychainService\.applySyncedPasswords\(\s*snapshot\.credentials/u);
  assert.match(app, /SelectiveRemotePersonalVaultSSHKeyStore\.install\(snapshot\.sshKeys\)/u);
  assert.match(snippets, /func replaceSyncedTemplates\(/u);
  assert.match(sync, /enum SelectiveRemotePersonalVaultSyncStatus/u);
  assert.match(sync, /recordSuccess\(revision:/u);
  assert.match(sync, /recordError\(_ error:/u);
  assert.match(sync, /catch \{[\s\S]*SelectiveRemotePersonalVaultSyncStatus\.recordError\(error\)/u);
  assert.doesNotMatch(credentials, /authenticateDeviceOwner/u);
  assert.match(app, /guard !appLock\.isLocked else \{\s*syncPresentation\.setPrerequisite\(\.personal, lifecycle: \.locked\)\s*return\s*\}/u);
  assert.match(crypto, /"folder": \.string\(profile\.group\)/u);
  assert.match(crypto, /"tags": \.array\(profile\.tags\.map/u);
  assert.match(crypto, /"description": \.string\(profile\.profileDescription\)/u);
  assert.match(importer, /Browser-created standalone credentials/u);
  assert.match(importer, /if source == nil, kindText == nil/u);
  assert.match(app, /selectiveRemotePersonalVaultSyncNow/u);
  assert.match(settings, /Последняя синхронизация/u);
  assert.match(settings, /Синхронизировать сейчас/u);
  assert.match(settings, /personalVaultSyncError/u);
  assert.match(sync, /catch SelectiveRemotePersonalVaultError\.invalidRecoveryPhrase/u);
  assert.match(sync, /baseRevision: remote\.revision/u);
  assert.match(sync, /throw EnrollmentError\.existingVaultUnlockFailed/u);
});

test("macOS registration checks username availability and explains password strength", async () => {
  const [client, accountViews, settings] = await Promise.all([
    readFile(new URL("CloudAPIClient.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudAccountViews.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudSettingsView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(client, /v1\/auth\/username-availability/u);
  assert.match(client, /UsernameAvailabilityResponse/u);
  assert.match(accountViews, /Checking username/u);
  assert.match(accountViews, /Username is available/u);
  assert.match(accountViews, /This username is already taken/u);
  assert.match(accountViews, /Password strength/u);
  assert.match(accountViews, /case weak/u);
  assert.match(accountViews, /case medium/u);
  assert.match(accountViews, /case strong/u);
  assert.match(accountViews, /usernameAvailability == \.available/u);
  assert.match(settings, /registrationUsernameAvailable/u);
});


test("macOS Hosts workspace falls back to Personal and persists layout controls", async () => {
  const [content, teamHosts, folderTree] = await Promise.all([
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
    readFile(new URL("HostFolderTree.swift", sourceRoot), "utf8"),
  ]);
  assert.match(content, /if !available \{\s*if endpoint == nil \|\| teamHosts\.hosts\.isEmpty \{\s*hostScope = \.personal/u);
  assert.match(content, /private func openTeamHosts\(_ route: SelectiveRemoteTeamHostsRoute\)[\s\S]*?teamHostsRoute = route[\s\S]*?hostScope = \.team/u);
  assert.match(content, /SelectiveRemote\.personal-host\.detail-visible\.v1/);
  assert.match(content, /selection: \$model\.profileCollectionDisplayMode/);
  assert.match(content, /selection: \$model\.profileSortMode/);
  assert.match(teamHosts, /SelectiveRemote\.team-host\.detail-visible\.v1/);
  assert.match(teamHosts, /SelectiveRemote\.team-host\.display-mode\.v1/);
  assert.match(teamHosts, /SelectiveRemote\.team-host\.sort-mode\.v1/);
  assert.match(teamHosts, /teamHostNavigatorCollection/);
  assert.match(teamHosts, /GridItem\(\.adaptive\(minimum: 190\)/);
  assert.match(teamHosts, /areInIncreasingOrder: \{ lhs, rhs in teamHostComesBefore\(lhs, rhs\) \}/);
  assert.match(folderTree, /sorted\(by: areInIncreasingOrder\)/);
  assert.match(content, /SelectiveRemote\.sidebar-team-host\.expanded-folders\.v1/);
  assert.match(content, /sidebarTeamOutlineItems/);
  assert.match(content, /teamHostContextMenu/);
  assert.match(content, /requestedAction: \$requestedTeamHostAction/);
  assert.match(content, /DispatchQueue\.main\.async[\s\S]*refreshHostPresentations\(\)/);
  assert.match(teamHosts, /Все командные хосты/u);
  assert.match(teamHosts, /@Binding var searchText: String/);
  assert.match(teamHosts, /handleRequestedAction/);
  assert.doesNotMatch(teamHosts, /\.searchable\([\s\S]{0,160}text: \$searchText/);
});


test("macOS Team Host second column exposes actions and visible drag-and-drop targets", async () => {
  const hosts = await readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8");
  assert.match(hosts, /\.contextMenu \{ teamHostContextMenu\(host\) \}/u);
  assert.match(hosts, /Открыть карточку/u);
  assert.match(hosts, /Подключить RDP/u);
  assert.match(hosts, /Открыть терминал/u);
  assert.match(hosts, /Открыть SFTP/u);
  assert.match(hosts, /Мои настройки/u);
  assert.match(hosts, /teamHostTeamDropTargetID/u);
  assert.match(hosts, /teamHostFolderDropTargetID/u);
  assert.match(hosts, /teamHostInsertionIndicator/u);
  assert.match(hosts, /isTargeted: \{ isTargeted in/u);
  assert.match(hosts, /private func moveTeamItem\([\s\S]*sortMode = \.manual/u);
});

test("macOS Team Snippets use a separate fail-closed memory-only projection", async () => {
  const [snippets, targets, autoSync, library, content, terminal] = await Promise.all([
    readFile(new URL("CloudTeamSnippets.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamSnippetTargets.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultAutoSync.swift", sourceRoot), "utf8"),
    readFile(new URL("TerminalSnippetsLibraryView.swift", sourceRoot), "utf8"),
    readFile(new URL("ContentView.swift", sourceRoot), "utf8"),
    readFile(new URL("LocalTerminalView.swift", sourceRoot), "utf8"),
  ]);
  assert.match(snippets, /keys == Set\(\["title", "body"\]\)[\s\S]{0,100}keys == Set\(\["title", "body", "folder"\]\)/u);
  assert.match(snippets, /value\.count <= 32_768/u);
  assert.match(snippets, /selective-remote\/team-snippet\/v1/u);
  assert.match(snippets, /private var snapshots: \[String: SelectiveRemoteTeamVaultMaterializedSnapshot\]/u);
  assert.match(snippets, /NSPasteboard\.general/u);
  assert.match(snippets, /Она не запускается автоматически/u);
  assert.match(snippets, /SelectiveRemote\.team-snippet\.display-mode\.v1/u);
  assert.match(snippets, /SelectiveRemote\.team-snippet\.sort-mode\.v1/u);
  assert.match(snippets, /SelectiveRemote\.team-snippet\.collapsed-folders\.v1/u);
  assert.match(snippets, /SelectiveRemoteTeamSnippetFolderNode/u);
  assert.match(snippets, /folderExpansionBinding\(for: node\.path\)/u);
  assert.match(snippets, /teamSnippetListFolder\(child\)/u);
  assert.match(snippets, /teamSnippetGridFolder\(child\)/u);
  assert.match(snippets, /SelectiveRemoteTeamSnippetFolderEditor/u);
  assert.match(snippets, /DisclosureGroup\(/u);
  assert.match(snippets, /LazyVGrid/u);
  assert.match(snippets, /Все папки/u);
  assert.doesNotMatch(snippets, /UserDefaults|FileManager|KeychainService/u);
  assert.match(autoSync, /SelectiveRemoteTeamHostStore\.shared\.replace\(with: snapshots\)/u);
  assert.match(autoSync, /SelectiveRemoteTeamSnippetStore\.shared\.replace\(with: snapshots\)/u);
  assert.match(library, /SelectiveRemote\.snippets\.scope\.v1/u);
  assert.match(library, /Picker\([\s\S]*SelectiveRemoteSnippetScope\.allCases/u);
  assert.match(targets, /Persists only the user's local mapping/u);
  assert.doesNotMatch(targets, /\.body|\.command|vaultName|teamName/u);
  assert.match(library, /SelectiveRemoteTeamSnippetsView\([\s\S]{0,220}store: teamStore,[\s\S]{0,160}model: model,[\s\S]{0,160}createFolderRequest: teamCreateFolderRequest,[\s\S]{0,160}createRequest: teamCreateRequest/u);
  assert.match(library, /Новая вложенная группа/u);
  assert.match(library, /groupParentPath/u);
  assert.match(library, /teamCreateRequest \+= 1/u);
  assert.match(content, /@StateObject private var teamSnippets = SelectiveRemoteTeamSnippetStore\.shared/u);
  assert.match(terminal, /teamStore: SelectiveRemoteTeamSnippetStore\.shared/u);
});

test("macOS Team Credentials use the shared sync lifecycle and a separate memory-only UI", async () => {
  const [credentials, autoSync, vault, hosts] = await Promise.all([
    readFile(new URL("CloudTeamCredentials.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamVaultAutoSync.swift", sourceRoot), "utf8"),
    readFile(new URL("CredentialVaultView.swift", sourceRoot), "utf8"),
    readFile(new URL("CloudTeamHosts.swift", sourceRoot), "utf8"),
  ]);
  assert.match(credentials, /selective-remote\/team-credential\/v1/u);
  assert.match(credentials, /let keys = SelectiveRemoteVaultBrowserMetadata\.coreKeys\(data\)/u);
  assert.match(credentials, /keys == hostCredentialKeys/u);
  assert.match(credentials, /keys == credentialKeys/u);
  assert.match(credentials, /NSPasteboard\.general/u);
  assert.match(credentials, /revealedCredentialIDs/u);
  assert.match(credentials, /CredentialDisclosurePolicy\.visibleNanoseconds/u);
  assert.match(credentials, /CredentialDisclosurePolicy\.clipboardNanoseconds/u);
  assert.match(credentials, /sourceHostTitle/u);
  assert.match(credentials, /credentialKindTitle/u);
  assert.match(credentials, /DisclosureGroup/u);
  assert.match(credentials, /expandedVaultKeysStorage/u);
  assert.match(credentials, /expandedFolderKeysStorage/u);
  assert.match(credentials, /credential\.tags\.joined/u);
  assert.match(credentials, /SelectiveRemoteTeamCredentialMutationService/u);
  assert.match(credentials, /Изменить папку и теги/u);
  assert.match(credentials, /NSApplication\.didResignActiveNotification/u);
  assert.match(credentials, /Только в памяти/u);
  assert.doesNotMatch(credentials, /UserDefaults|FileManager|KeychainService/u);
  assert.match(autoSync, /SelectiveRemoteTeamCredentialStore\.shared\.replace\(with: snapshots\)/u);
  assert.match(vault, /SelectiveRemote\.credentials\.scope\.v1/u);
  assert.match(vault, /Picker\([\s\S]*CredentialVaultScope\.allCases/u);
  assert.match(vault, /SelectiveRemoteTeamCredentialsView\(store: teamCredentials\)/u);
  assert.match(hosts, /Only an explicit sourceID makes a Credential part of the Host/u);
  assert.match(hosts, /data\["sourceID"\] != nil else \{ continue \}/u);
});
