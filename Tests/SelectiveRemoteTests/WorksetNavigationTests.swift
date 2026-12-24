import Foundation
import Testing
@testable import SelectiveRemote

@Test("Worksets have a separate destination from profiles, terminal layouts and live sessions")
func worksetsHaveTheirOwnArea() throws {
    let area = try #require(MainArea(rawValue: "Worksets"))
    #expect(area != .hosts)
    #expect(area != .connectionCenter)
    #expect(area != .terminal)
    #expect(!area.systemImage.isEmpty)
    #expect(["Рабочие наборы", "Worksets"].contains(area.title))
}

@Test("Workset SSH and SFTP rows distinguish ports without copying login details")
func worksetEndpointDisambiguatesProfiles() {
    var ssh = ConnectionProfile(connectionType: .ssh)
    ssh.host = "ssh.example.invalid"
    ssh.username = "hidden"
    ssh.sshPort = 2222
    #expect(ssh.worksetEndpoint == "ssh.example.invalid:2222")
    ssh.host = "2001:db8::5"
    #expect(ssh.worksetEndpoint == "[2001:db8::5]:2222")
    ssh.host = "[2001:db8::5]"
    #expect(ssh.worksetEndpoint == "[2001:db8::5]:2222")
    var desktop = ConnectionProfile(connectionType: .rdp)
    desktop.host = "qa.example.invalid:3392"
    #expect(desktop.worksetEndpoint == desktop.host)
}

@MainActor
@Test("Opening a Workset SFTP entry reveals the destination in a compact workspace")
func worksetSFTPShowsSelectedPane() throws {
    let workspace = SFTPWorkspaceModel()
    let request = TerminalTabConnection.savedProfile(UUID())
    let target = try #require(workspace.preferredPane(for: request))
    #expect(target === workspace.selectedTab.right)
    #expect(workspace.compactPane == .right)
    workspace.selectedTab.right.setLocal()
    workspace.selectedTab.left.clear()
    let second = try #require(workspace.preferredPane(for: request))
    #expect(second === workspace.selectedTab.left)
    #expect(workspace.compactPane == .left)
}

@MainActor
@Test("Worksets never reuse an SFTP pane for a changed destination or failed session")
func worksetReopenSFTP() throws {
    let workspace = SFTPWorkspaceModel()
    var profile = ConnectionProfile(connectionType: .ssh)
    profile.host = "old.example.invalid"
    profile.username = "operator"
    let saved = TerminalTabConnection.savedProfile(profile.id)
    let old = workspace.selectedTab.right
    old.beginRemote(connection: saved, title: "Old")
    old.session.settings = try SSHConnectionSettings(profile: profile, identity: nil)
    profile.sshPort = 2222
    let current = try SSHConnectionSettings(profile: profile, identity: nil)
    let next = try #require(workspace.preferredPane(for: saved, matching: current))
    #expect(next !== old)
    #expect(next.kind == .empty)
    #expect(old.settings?.port == 22)
    #expect(workspace.tabs.count == 2)
    #expect(!SFTPConnectionState.error.hasLiveSession)
    #expect(!SFTPConnectionState.disconnected.hasLiveSession)
    #expect(SFTPConnectionState.connecting.hasLiveSession)
    #expect(SFTPConnectionState.connected.hasLiveSession)
}

@MainActor
@Test("Connection Center returns to the exact Workset SFTP pane including its compact side")
func worksetRevealSFTP() throws {
    let workspace = SFTPWorkspaceModel()
    let first = workspace.selectedTab
    let second = try #require(workspace.addTab())
    workspace.revealPane(id: first.right.id)
    #expect(workspace.selectedTab === first)
    #expect(workspace.compactPane == .right)
    workspace.revealPane(id: second.left.id)
    #expect(workspace.selectedTab === second)
    #expect(workspace.compactPane == .left)
    workspace.revealPane(id: UUID())
    #expect(workspace.selectedTab === second)
}

@Test("Workset actions distinguish showing a running desktop from starting a session")
func worksetShowActiveRDP() {
    let desktop = WorksetEntry(profileID: UUID(), kind: .rdp)
    let shell = WorksetEntry(profileID: desktop.profileID, kind: .ssh)
    #expect(["Показать", "Show"].contains(desktop.actionTitle(runningRDP: [desktop.profileID])))
    #expect(["Подключить", "Connect"].contains(desktop.actionTitle(runningRDP: [])))
    #expect(["Подключить", "Connect"].contains(shell.actionTitle(runningRDP: [desktop.profileID])))
}
