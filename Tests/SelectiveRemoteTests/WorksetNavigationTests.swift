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
