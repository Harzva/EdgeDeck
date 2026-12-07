import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeMultiHomeRuntimeProbeTests: XCTestCase {
    func testCodexUsesExplicitHomeBeforeDefaultHome() {
        let defaultAccount = account("codex", home: "/Users/fixture", isDefault: true)
        let directProfile = account("codex", home: "/Users/fixture/profiles/direct", directCodexHome: true)
        let isolatedHome = account("codex", home: "/Users/fixture/profiles/home")
        let group = provider([defaultAccount, directProfile, isolatedHome])

        XCTAssertEqual(
            EdgeMultiHomeRuntimeProbe.attribution(in: group, identity: .init(home: defaultAccount.accountPath, codexHome: directProfile.accountPath)),
            .account(directProfile.id)
        )
        XCTAssertEqual(
            EdgeMultiHomeRuntimeProbe.attribution(in: group, identity: .init(home: defaultAccount.accountPath, codexHome: defaultAccount.accountPath + "/.codex")),
            .account(defaultAccount.id)
        )
        XCTAssertEqual(
            EdgeMultiHomeRuntimeProbe.attribution(in: group, identity: .init(home: isolatedHome.accountPath)),
            .account(isolatedHome.id)
        )
        XCTAssertEqual(
            EdgeMultiHomeRuntimeProbe.attribution(in: group, identity: .init(home: defaultAccount.accountPath, codexHome: directProfile.accountPath + "-other")),
            .other
        )
    }

    func testAntigravityProfileDirectoryDoesNotDetermineGeminiAccount() {
        let defaultAccount = account("google", home: "/Users/fixture", isDefault: true)
        let isolatedAccount = account("google", home: "/Users/fixture/agy home")
        let group = provider([defaultAccount, isolatedAccount])
        let identity = EdgeMultiHomeRuntimeProbe.Identity(
            home: defaultAccount.accountPath,
            userDataDirectory: isolatedAccount.accountPath + "/.antigravity-user-data"
        )

        XCTAssertEqual(EdgeMultiHomeRuntimeProbe.attribution(in: group, appTargetID: "antigravity", identity: identity), .account(isolatedAccount.id))
        XCTAssertEqual(EdgeMultiHomeRuntimeProbe.attribution(in: group, appTargetID: "gemini", identity: identity), .account(defaultAccount.id))
        XCTAssertEqual(EdgeMultiHomeRuntimeProbe.attribution(in: group, appTargetID: "gemini", identity: nil), .unknown)
    }

    func testConfirmedMatchWinsOverAnUnattributedProcess() {
        let first = account("codex", home: "/Users/fixture", isDefault: true)
        let second = account("codex", home: "/Users/fixture/profile")
        var status = EdgeMultiHomeRuntimeSnapshot.Status()
        XCTAssertEqual(status.state(for: first), .stopped)
        status.observe(.unknown)
        XCTAssertEqual(status.state(for: first), .unknown)
        status.observe(.account(second.id))
        XCTAssertEqual(status.state(for: second), .running)
        XCTAssertEqual(status.state(for: first), .unknown)
    }

    func testArgumentParserSeparatesProfileFlagsAndEnvironment() throws {
        let args = try arguments(
            ["node", "/Users/fixture/bin/codex.js", "app-server", "--user-data-dir", "/Users/fixture/space profile", "HOME=/different"],
            environment: ["HOME=/Users/fixture", "CODEX_HOME=/Users/fixture/direct"]
        )
        XCTAssertTrue(args.isHelper(interpreted: true))
        XCTAssertEqual(args.commandArgument, "/Users/fixture/bin/codex.js")
        XCTAssertEqual(args.identity(), .init(
            home: "/Users/fixture",
            codexHome: "/Users/fixture/direct",
            userDataDirectory: "/Users/fixture/space profile"
        ))
        let invocation = try arguments(["codex", "exec", "app-server"], environment: ["HOME=/Users/fixture"])
        XCTAssertFalse(invocation.isHelper(interpreted: false))
    }

    private func account(_ key: String, home: String, isDefault: Bool = false, directCodexHome: Bool = false) -> EdgeMultiHomeAccountEntry {
        EdgeMultiHomeAccountEntry(providerKey: key, name: home, accountPath: home, displayPath: home, isDefault: isDefault, usesCodexHomeEnv: directCodexHome)
    }

    private func provider(_ accounts: [EdgeMultiHomeAccountEntry]) -> EdgeMultiHomeProviderGroup {
        let key = accounts[0].providerKey
        return EdgeMultiHomeProviderGroup(providerKey: key, displayName: key, cliBinaryName: key, cliLabel: "CLI", cliExecutablePath: nil, appTargets: [], accounts: accounts)
    }

    private func arguments(_ arguments: [String], environment: [String]) throws -> EdgeMultiHomeRuntimeProbe.ProcessArguments {
        var count = Int32(arguments.count)
        var bytes = withUnsafeBytes(of: &count) { Array($0) }
        bytes.append(contentsOf: "/usr/bin/fixture".utf8)
        bytes.append(contentsOf: [0, 0, 0])
        for value in arguments + environment {
            bytes.append(contentsOf: value.utf8)
            bytes.append(0)
        }
        bytes.append(0)
        return try XCTUnwrap(EdgeMultiHomeRuntimeProbe.ProcessArguments(bytes: bytes))
    }
}
