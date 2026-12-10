import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeAppUpdateTests: XCTestCase {
    func testVersionCaptionUsesBundleVersionAndBuild() {
        XCTAssertEqual(EdgeAppUpdateEnvironment.currentAppVersionDisplay(infoDictionary: ["CFBundleShortVersionString": "0.9.2", "CFBundleVersion": "30"]), "v0.9.2 · Build 30")
        XCTAssertEqual(EdgeAppUpdateEnvironment.currentAppVersionDisplay(infoDictionary: ["CFBundleShortVersionString": "0.9.2"]), "v0.9.2")
        XCTAssertEqual(EdgeAppUpdateEnvironment.currentAppVersionDisplay(infoDictionary: nil), "v0.0.0-dev")
    }

    // MARK: - SemVer Parsing & Comparison

    func testSemVerParsingAndNormalization() {
        let v1 = EdgeAppSemVer("v0.8.0")
        XCTAssertEqual(v1?.major, 0)
        XCTAssertEqual(v1?.minor, 8)
        XCTAssertEqual(v1?.patch, 0)
        XCTAssertEqual(v1?.prerelease, [])
        XCTAssertNil(v1?.buildMetadata)
        XCTAssertEqual(v1?.normalizedString, "0.8.0")

        let v2 = EdgeAppSemVer("  V1.4  ")
        XCTAssertEqual(v2, EdgeAppSemVer(major: 1, minor: 4, patch: 0))

        let v3 = EdgeAppSemVer("0.8.0-beta.1+build.42")
        XCTAssertEqual(v3?.major, 0)
        XCTAssertEqual(v3?.minor, 8)
        XCTAssertEqual(v3?.patch, 0)
        XCTAssertEqual(v3?.prerelease, ["beta", "1"])
        XCTAssertEqual(v3?.buildMetadata, "build.42")
        XCTAssertTrue(v3?.isPrerelease == true)
        XCTAssertEqual(v3?.description, "0.8.0-beta.1+build.42")

        // Build metadata does not affect SemVer equality or ordering.
        XCTAssertEqual(EdgeAppSemVer("v0.8.0+100"), EdgeAppSemVer("0.8.0+200"))

        // Invalid formats must return nil.
        for invalid in ["", "   ", "v", "abc", "1.2.3.4", "1.0-", "1.0-alpha..1", "1.0+", "-1.0.0"] {
            XCTAssertNil(EdgeAppSemVer(invalid), "Expected nil for invalid SemVer '\(invalid)'")
        }
    }

    func testSemVerOrderingAndBuildNumberComparison() throws {
        let ordered = [
            "0.7.3",
            "0.8.0-1",
            "0.8.0-alpha",
            "0.8.0-alpha.1",
            "0.8.0-beta.2",
            "0.8.0-beta.10",
            "0.8.0-rc.1",
            "0.8.0",
            "0.8.1",
            "0.10.0",
            "1.0.0",
        ]
        let parsed = try ordered.map { try XCTUnwrap(EdgeAppSemVer($0)) }
        for idx in 0..<(parsed.count - 1) {
            XCTAssertLessThan(parsed[idx], parsed[idx + 1], "\(ordered[idx]) should be < \(ordered[idx + 1])")
            XCTAssertFalse(parsed[idx + 1] < parsed[idx])
        }

        // Same marketing version, higher build number is newer.
        XCTAssertTrue(
            EdgeAppSemVer.isNewer(
                candidateVersion: "0.8.0",
                candidateBuild: "42",
                thanCurrentVersion: "0.8.0",
                currentBuild: "41"
            )
        )
        XCTAssertFalse(
            EdgeAppSemVer.isNewer(
                candidateVersion: "0.8.0",
                candidateBuild: "41",
                thanCurrentVersion: "0.8.0",
                currentBuild: "41"
            )
        )
        // Higher marketing version wins regardless of build number.
        XCTAssertTrue(
            EdgeAppSemVer.isNewer(
                candidateVersion: "0.8.1",
                candidateBuild: "1",
                thanCurrentVersion: "0.8.0",
                currentBuild: "99"
            )
        )
    }

    // MARK: - Appcast XML Parser

    func testAppcastParserSelectsNewestCompatibleRelease() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <title>EdgeDeck Releases</title>
            <item>
              <title>EdgeDeck 0.7.3</title>
              <pubDate>Sun, 06 Dec 2026 08:00:00 +0000</pubDate>
              <sparkle:version>35</sparkle:version>
              <sparkle:shortVersionString>0.7.3</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
              <description><![CDATA[<ul><li>Baseline release</li></ul>]]></description>
              <enclosure
                url="https://github.com/Harzva/EdgeDeck/releases/download/v0.7.3/EdgeDeck-0.7.3.zip"
                length="12000000"
                type="application/octet-stream"
                sparkle:edSignature="SIG_OLD" />
            </item>
            <item>
              <title>EdgeDeck 0.8.0</title>
              <pubDate>Mon, 07 Dec 2026 12:30:00 +0000</pubDate>
              <link>https://github.com/Harzva/EdgeDeck/releases/tag/v0.8.0</link>
              <description><![CDATA[<h3>Highlights</h3><ul><li>1-click Sparkle 2 updates &amp; notarization</li><li>Zero-TCC onboarding</li></ul>]]></description>
              <enclosure
                url="https://github.com/Harzva/EdgeDeck/releases/download/v0.8.0/EdgeDeck-0.8.0.zip"
                length="14500000"
                type="application/octet-stream"
                sparkle:version="42"
                sparkle:shortVersionString="0.8.0"
                sparkle:minimumSystemVersion="13.0"
                sparkle:edSignature="SIG_NEW_080" />
            </item>
            <item>
              <title>EdgeDeck 0.9.0 Beta 1</title>
              <sparkle:version>50</sparkle:version>
              <sparkle:shortVersionString>0.9.0-beta.1</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>13.0</sparkle:minimumSystemVersion>
              <enclosure
                url="https://github.com/Harzva/EdgeDeck/releases/download/v0.9.0-beta.1/EdgeDeck-0.9.0-beta.1.zip"
                length="14600000"
                type="application/octet-stream"
                sparkle:edSignature="SIG_BETA" />
            </item>
            <item>
              <title>EdgeDeck 2.0.0 Future macOS</title>
              <sparkle:version>99</sparkle:version>
              <sparkle:shortVersionString>2.0.0</sparkle:shortVersionString>
              <sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion>
              <enclosure
                url="https://github.com/Harzva/EdgeDeck/releases/download/v2.0.0/EdgeDeck-2.0.0.zip"
                length="15000000"
                type="application/octet-stream"
                sparkle:edSignature="SIG_FUTURE" />
            </item>
            <item>
              <title>EdgeDeck 3.0.0 Windows Only</title>
              <sparkle:version>120</sparkle:version>
              <sparkle:shortVersionString>3.0.0</sparkle:shortVersionString>
              <enclosure
                url="https://github.com/Harzva/EdgeDeck/releases/download/v3.0.0/EdgeDeck.exe"
                sparkle:os="windows"
                type="application/octet-stream" />
            </item>
          </channel>
        </rss>
        """
        let data = Data(xml.utf8)

        let allItems = try EdgeAppcastParser.parseItems(from: data)
        XCTAssertEqual(allItems.count, 4, "Non-macOS items must be excluded")

        let stable = try EdgeAppcastParser.latestCompatibleRelease(
            from: data,
            currentOSVersion: EdgeAppSemVer(major: 15, minor: 2, patch: 0),
            includePrereleases: false
        )
        XCTAssertEqual(stable?.version, "0.8.0")
        XCTAssertEqual(stable?.buildNumber, "42")
        XCTAssertEqual(stable?.displayVersion, "v0.8.0")
        XCTAssertEqual(stable?.edSignature, "SIG_NEW_080")
        XCTAssertEqual(stable?.contentLength, 14_500_000)
        XCTAssertEqual(
            stable?.downloadURL?.absoluteString,
            "https://github.com/Harzva/EdgeDeck/releases/download/v0.8.0/EdgeDeck-0.8.0.zip"
        )
        XCTAssertEqual(
            stable?.releaseURL?.absoluteString,
            "https://github.com/Harzva/EdgeDeck/releases/tag/v0.8.0"
        )
        XCTAssertTrue(stable?.releaseNotesSummary.contains("1-click Sparkle 2 updates & notarization") == true)
        XCTAssertFalse(stable?.releaseNotesSummary.contains("<li>") == true)
        XCTAssertNotNil(stable?.publishedAt)

        // When prereleases are included, 0.9.0-beta.1 is selected while macOS 99.0 stays filtered.
        let withPrerelease = try EdgeAppcastParser.latestCompatibleRelease(
            from: data,
            currentOSVersion: EdgeAppSemVer(major: 15, minor: 2, patch: 0),
            includePrereleases: true
        )
        XCTAssertEqual(withPrerelease?.version, "0.9.0-beta.1")
    }

    func testAppcastParserRejectsEmptyMalformedAndInsecureItems() {
        XCTAssertThrowsError(try EdgeAppcastParser.parseItems(from: Data())) { error in
            XCTAssertEqual(error as? EdgeAppcastParserError, .emptyData)
        }

        let malformed = Data("<rss><channel><item><title>Unclosed".utf8)
        XCTAssertThrowsError(try EdgeAppcastParser.parseItems(from: malformed)) { error in
            if case .malformedXML = (error as? EdgeAppcastParserError) {
                // Expected
            } else {
                XCTFail("Expected malformedXML, got \(error)")
            }
        }

        // Plain HTTP enclosure without HTTPS link is ignored for transport security.
        let insecureXML = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
          <channel>
            <item>
              <sparkle:shortVersionString>0.8.0</sparkle:shortVersionString>
              <enclosure url="http://insecure.example.com/EdgeDeck.zip" />
            </item>
          </channel>
        </rss>
        """
        let parsed = try? EdgeAppcastParser.parseItems(from: Data(insecureXML.utf8))
        XCTAssertEqual(parsed?.count, 0)
    }

    func testGitHubLatestReleaseFallbackParser() throws {
        let payload = """
        {
          "tag_name": "v0.8.2",
          "name": "EdgeDeck v0.8.2",
          "draft": false,
          "html_url": "https://github.com/Harzva/EdgeDeck/releases/tag/v0.8.2",
          "published_at": "2026-12-07T10:15:30Z",
          "body": "## What's New\\n- Faster startup\\n- Better update arrow",
          "assets": [
            {
              "name": "EdgeDeck-0.8.2.dmg",
              "size": 16000000,
              "browser_download_url": "https://github.com/Harzva/EdgeDeck/releases/download/v0.8.2/EdgeDeck-0.8.2.dmg"
            },
            {
              "name": "EdgeDeck-0.8.2.zip",
              "size": 14000000,
              "browser_download_url": "https://github.com/Harzva/EdgeDeck/releases/download/v0.8.2/EdgeDeck-0.8.2.zip"
            }
          ]
        }
        """
        let info = try XCTUnwrap(EdgeAppcastParser.parseGitHubLatestRelease(from: Data(payload.utf8)))
        XCTAssertEqual(info.version, "0.8.2")
        XCTAssertEqual(info.displayVersion, "v0.8.2")
        XCTAssertEqual(info.contentLength, 14_000_000)
        XCTAssertTrue(info.downloadURL?.lastPathComponent == "EdgeDeck-0.8.2.zip")
        XCTAssertTrue(info.releaseNotesSummary.contains("• Faster startup"))
        XCTAssertNotNil(info.publishedAt)

        // Draft releases must be ignored.
        let draftPayload = #"{"tag_name":"v0.9.0","draft":true}"#
        XCTAssertNil(EdgeAppcastParser.parseGitHubLatestRelease(from: Data(draftPayload.utf8)))
    }

    // MARK: - Environment & Feed URL Guards

    func testEnvironmentGuardsAndFeedValidation() {
        let validKey = Data(1...32).base64EncodedString()
        let zeroKey = Data(repeating: 0, count: 32).base64EncodedString()
        let validAppURL = URL(fileURLWithPath: "/Applications/EdgeDeck.app")
        let validInfo: [String: Any] = [
            "SUFeedURL": EdgeAppUpdateEnvironment.defaultFeedURLString,
            "SUPublicEDKey": validKey,
            "CFBundleShortVersionString": "0.8.0",
            "CFBundleVersion": "42",
        ]

        // 1. Valid signed .app bundle with clean args/env -> eligible.
        let ready = EdgeAppUpdateEnvironment.evaluate(
            bundleURL: validAppURL,
            infoDictionary: validInfo,
            arguments: ["/Applications/EdgeDeck.app/Contents/MacOS/EdgeDeck"],
            environment: [:]
        )
        XCTAssertTrue(ready.canStartSparkle)
        XCTAssertTrue(ready.isAppBundle)
        XCTAssertFalse(ready.isAutomatedOrCLI)
        XCTAssertEqual(ready.publicEDKey, validKey)

        // 2. XCTest environment -> blocked.
        let inTests = EdgeAppUpdateEnvironment.evaluate(
            bundleURL: validAppURL,
            infoDictionary: validInfo,
            arguments: ["/Applications/EdgeDeck.app/Contents/MacOS/EdgeDeck"],
            environment: ["XCTestConfigurationFilePath": "/tmp/test.xctestconfiguration"]
        )
        XCTAssertFalse(inTests.canStartSparkle)
        XCTAssertTrue(inTests.isAutomatedOrCLI)

        // 3. Snapshot / CLI flags -> blocked.
        for flag in ["--cli", "--snapshot-drawer", "--snapshot-market", "--snapshot-output=/tmp/out.png"] {
            let blocked = EdgeAppUpdateEnvironment.evaluate(
                bundleURL: validAppURL,
                infoDictionary: validInfo,
                arguments: ["/Applications/EdgeDeck.app/Contents/MacOS/EdgeDeck", flag],
                environment: [:]
            )
            XCTAssertFalse(blocked.canStartSparkle, "Flag \(flag) must disable Sparkle")
            XCTAssertTrue(blocked.isAutomatedOrCLI)
        }

        // 4. Non-.app binary (swift run / CLI build dir) -> blocked.
        let swiftRun = EdgeAppUpdateEnvironment.evaluate(
            bundleURL: URL(fileURLWithPath: "/tmp/build/debug"),
            infoDictionary: validInfo,
            arguments: ["/tmp/build/debug/EdgeDeck"],
            environment: [:]
        )
        XCTAssertFalse(swiftRun.canStartSparkle)
        XCTAssertFalse(swiftRun.isAppBundle)

        // 5. Missing, placeholder, wrong-length, or all-zero EdDSA public keys -> blocked.
        for badKey in ["", "__SU_PUBLIC_ED_KEY__", "REPLACE_WITH_KEY", "not-base64!", "AAAA", zeroKey] {
            XCTAssertFalse(EdgeAppUpdateEnvironment.isValidPublicEDKey(badKey), "Bad key '\(badKey)' must fail")
            var badInfo = validInfo
            badInfo["SUPublicEDKey"] = badKey
            let report = EdgeAppUpdateEnvironment.evaluate(
                bundleURL: validAppURL,
                infoDictionary: badInfo,
                arguments: ["/Applications/EdgeDeck.app/Contents/MacOS/EdgeDeck"],
                environment: [:]
            )
            XCTAssertFalse(report.canStartSparkle)
        }

        // 6. Feed URL validation requires strict HTTPS without template placeholders.
        XCTAssertNotNil(EdgeAppUpdateEnvironment.validatedFeedURL(EdgeAppUpdateEnvironment.defaultFeedURLString))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL(nil))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL(""))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL("http://github.com/Harzva/EdgeDeck/appcast.xml"))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL("file:///tmp/appcast.xml"))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL("__SU_FEED_URL__"))
        XCTAssertNil(EdgeAppUpdateEnvironment.validatedFeedURL("https://REPLACE_WITH_DOMAIN/appcast.xml"))
    }

    func testUpdateStateHelpers() {
        let info = EdgeAppReleaseInfo(version: "v0.8.0", buildNumber: "42")
        XCTAssertEqual(info.version, "0.8.0")
        XCTAssertEqual(info.displayVersion, "v0.8.0")

        XCTAssertTrue(EdgeAppUpdateState.checking.isChecking)
        XCTAssertFalse(EdgeAppUpdateState.idle.isChecking)
        XCTAssertTrue(EdgeAppUpdateState.installing.isInstalling)
        XCTAssertEqual(EdgeAppUpdateState.available(info).availableRelease, info)
        XCTAssertNil(EdgeAppUpdateState.upToDate(checkedAt: Date()).availableRelease)
    }
}
