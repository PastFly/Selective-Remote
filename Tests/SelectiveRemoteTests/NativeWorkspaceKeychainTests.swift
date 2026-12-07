import Foundation
import Testing
@testable import SelectiveRemote

@Suite("Native workspace Keychain routing")
struct NativeWorkspaceKeychainTests {
    @Test("Legacy keeps its physical service and only legacy can import old items")
    func legacyKeychainRouteRemainsCompatible() {
        let legacy = UnifiedCredentialVault(credentialNamespace: nil)
        #expect(legacy.serviceName(for: "local.selectiveremote.credentials.unified.v2")
                == "local.selectiveremote.credentials.unified.v2")
        #expect(legacy.allowsLegacyKeychainFallback)
    }

    @Test("Workspace items and migration checkpoints use distinct physical services")
    func workspacesNeverSharePhysicalKeychainItems() {
        let first = UnifiedCredentialVault(credentialNamespace: "30000000-0000-4000-8000-000000000001")
        let second = UnifiedCredentialVault(credentialNamespace: "30000000-0000-4000-8000-000000000002")

        #expect(first.serviceName(for: "local.selectiveremote.credentials.unified.v2")
                == "local.selectiveremote.credentials.unified.v2.workspace.30000000-0000-4000-8000-000000000001")
        #expect(second.serviceName(for: "local.selectiveremote.credentials.unified.v2")
                == "local.selectiveremote.credentials.unified.v2.workspace.30000000-0000-4000-8000-000000000002")
        #expect(first.serviceName(for: "local.selectiveremote.credentials.unified.v2-migration")
                == "local.selectiveremote.credentials.unified.v2-migration.workspace.30000000-0000-4000-8000-000000000001")
        #expect(!first.allowsLegacyKeychainFallback)
        #expect(!second.allowsLegacyKeychainFallback)
    }
}
