import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeLocalDiscoveryTests: XCTestCase {
    func testDiscoverDockAppsParsesDecodesDeduplicatesAndVerifiesExistence() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("edgedeck-dock-discovery-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let notesApp = tempRoot.appendingPathComponent("My Notes.app", isDirectory: true)
        let alphaApp = tempRoot.appendingPathComponent("Alpha.app", isDirectory: true)
        let docsFolder = tempRoot.appendingPathComponent("Shared Docs", isDirectory: true)
        let missingApp = tempRoot.appendingPathComponent("Deleted.app", isDirectory: true)

        try FileManager.default.createDirectory(at: notesApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: alphaApp, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: docsFolder, withIntermediateDirectories: true)

        let encodedNotesURL = notesApp.absoluteString // includes %20 and trailing /
        let duplicateNotesURL = String(encodedNotesURL.dropLast())
        let plistDict: [String: Any] = [
            "persistent-apps": [
                [
                    "tile-type": "file-tile",
                    "tile-data": [
                        "file-label": "My Notes",
                        "file-data": ["_CFURLString": encodedNotesURL],
                    ],
                ],
                [
                    "tile-type": "file-tile",
                    "tile-data": [
                        "file-label": "My Notes Duplicate",
                        "file-data": ["_CFURLString": duplicateNotesURL],
                    ],
                ],
                [
                    "tile-type": "spacer-tile",
                    "tile-data": [:],
                ],
                [
                    "tile-type": "file-tile",
                    "tile-data": [
                        "file-label": "Deleted App",
                        "file-data": ["_CFURLString": missingApp.absoluteString],
                    ],
                ],
                [
                    "tile-type": "file-tile",
                    "tile-data": [
                        "file-label": "   ",
                        "file-data": ["_CFURLString": alphaApp.absoluteString],
                    ],
                ],
                [
                    "tile-type": "directory-tile",
                    "tile-data": [
                        "file-label": "Shared Docs",
                        "file-data": ["_CFURLString": docsFolder.absoluteString],
                    ],
                ],
            ],
        ]

        let plistURL = tempRoot.appendingPathComponent("com.apple.dock.plist")
        let plistData = try PropertyListSerialization.data(fromPropertyList: plistDict, format: .binary, options: 0)
        try plistData.write(to: plistURL)

        let discovered = EdgeLocalDiscovery.discoverDockApps(plistURL: plistURL)
        XCTAssertEqual(discovered.count, 3)

        XCTAssertEqual(discovered[0].name, "My Notes")
        XCTAssertEqual(discovered[0].appPath, notesApp.standardizedFileURL.path)
        XCTAssertEqual(discovered[0].id, discovered[0].appPath)
        XCTAssertFalse(discovered[0].appPath.hasSuffix("/"))
        XCTAssertFalse(discovered[0].isFolder)

        XCTAssertEqual(discovered[1].name, "Alpha")
        XCTAssertEqual(discovered[1].appPath, alphaApp.standardizedFileURL.path)
        XCTAssertFalse(discovered[1].isFolder)

        XCTAssertEqual(discovered[2].name, "Shared Docs")
        XCTAssertEqual(discovered[2].appPath, docsFolder.standardizedFileURL.path)
        XCTAssertTrue(discovered[2].isFolder)

        let missingPlist = tempRoot.appendingPathComponent("does-not-exist.plist")
        XCTAssertEqual(EdgeLocalDiscovery.discoverDockApps(plistURL: missingPlist), [])
    }

    func testParseListeningLoopbackPortsFiltersAndDeduplicates() {
        let sample = """
        COMMAND     PID USER   FD   TYPE             DEVICE SIZE/OFF NODE NAME
        sshd         99 root    3u  IPv4 0x1111111111111111      0t0  TCP *:22 (LISTEN)
        nginx       100 root    4u  IPv4 0x1111111111111112      0t0  TCP 127.0.0.1:80 (LISTEN)
        rapportd    434 user   11u  IPv4 0x1111111111111113      0t0  TCP *:49155 (LISTEN)
        node       1001 user   12u  IPv4 0x1111111111111114      0t0  TCP 127.0.0.1:5678 (LISTEN)
        node       1001 user   13u  IPv6 0x1111111111111115      0t0  TCP [::1]:5678 (LISTEN)
        vite       1002 user   14u  IPv6 0x1111111111111116      0t0  TCP [::1]:5173 (LISTEN)
        python3    1003 user   15u  IPv4 0x1111111111111117      0t0  TCP *:8080 (LISTEN)
        python3    1003 user   16u  IPv6 0x1111111111111118      0t0  TCP *:8080 (LISTEN)
        My\\x20App  1004 user   17u  IPv4 0x1111111111111119      0t0  TCP 127.0.0.1:18420 (LISTEN)
        lanapp     1005 user   18u  IPv4 0x111111111111111a      0t0  TCP 198.51.100.25:3000 (LISTEN)
        node       1006 user   19u  IPv4 0x111111111111111b      0t0  TCP 127.0.0.1:3000->127.0.0.1:55555 (ESTABLISHED)
        worker     1007 user   20u  IPv4 0x111111111111111c      0t0  TCP 127.0.0.1:54321 (LISTEN)
        """

        let parsed = EdgeLocalDiscovery.parseListeningLoopbackPorts(from: sample)
        XCTAssertEqual(parsed.map(\.port), [5173, 5678, 8080, 18420])
        XCTAssertEqual(parsed.map(\.processName), ["vite", "node", "python3", "My App"])

        XCTAssertTrue(EdgeLocalDiscovery.isCandidateWebPort(3000))
        XCTAssertTrue(EdgeLocalDiscovery.isCandidateWebPort(5678))
        XCTAssertTrue(EdgeLocalDiscovery.isCandidateWebPort(18420))
        XCTAssertFalse(EdgeLocalDiscovery.isCandidateWebPort(22))
        XCTAssertFalse(EdgeLocalDiscovery.isCandidateWebPort(2500))
        XCTAssertFalse(EdgeLocalDiscovery.isCandidateWebPort(50000))
    }

    func testExtractHTMLTitleHandlesAttributesMultilineEntitiesAndUnicode() {
        XCTAssertEqual(
            EdgeLocalDiscovery.extractHTMLTitle(from: "<html><head><title>Local Studio</title></head></html>"),
            "Local Studio"
        )
        XCTAssertEqual(
            EdgeLocalDiscovery.extractHTMLTitle(
                from: "<HTML><HEAD><TITLE data-rh=\"true\">\n  Flow &amp; Deck &#39;Live&#39; &mdash; &#65;&#x42;\n</TITLE></HEAD></HTML>"
            ),
            "Flow & Deck 'Live' — AB"
        )
        XCTAssertEqual(
            EdgeLocalDiscovery.extractHTMLTitle(
                from: "<div>İ</div><titlebar>Ignored</titlebar><title>Actual Title</title>"
            ),
            "Actual Title"
        )
        XCTAssertNil(EdgeLocalDiscovery.extractHTMLTitle(from: "<title>   \n\t </title>"))
        XCTAssertNil(EdgeLocalDiscovery.extractHTMLTitle(from: "<title>Unclosed"))
        XCTAssertNil(EdgeLocalDiscovery.extractHTMLTitle(from: "{\"status\":\"ok\"}"))
    }

    func testEvaluateProbeResponseClassifiesHTMLAndRejectsNonWeb() {
        let htmlWithTitle = Data("<!DOCTYPE html><html><head><title>Workflow Hub</title></head><body></body></html>".utf8)
        let service = EdgeLocalDiscovery.evaluateProbeResponse(
            port: 5678,
            processName: "node",
            statusCode: 200,
            contentType: "text/html; charset=utf-8",
            bodyData: htmlWithTitle
        )
        XCTAssertEqual(service?.id, "http://127.0.0.1:5678")
        XCTAssertEqual(service?.title, "Workflow Hub")
        XCTAssertEqual(service?.urlString, "http://127.0.0.1:5678")
        XCTAssertEqual(service?.port, 5678)
        XCTAssertEqual(service?.processName, "node")

        let minimalHTML = Data("<!doctype html><html><body><div id='root'></div></body></html>".utf8)
        let fallback = EdgeLocalDiscovery.evaluateProbeResponse(
            port: 3000,
            processName: "node",
            statusCode: 200,
            contentType: "text/html",
            bodyData: minimalHTML
        )
        XCTAssertEqual(fallback?.title, "Node :3000")

        let jsonAPI = Data("{\"healthy\":true}".utf8)
        XCTAssertNil(
            EdgeLocalDiscovery.evaluateProbeResponse(
                port: 8787,
                processName: "node",
                statusCode: 200,
                contentType: "application/json",
                bodyData: jsonAPI
            )
        )
        XCTAssertNil(
            EdgeLocalDiscovery.evaluateProbeResponse(
                port: 7000,
                processName: "daemon",
                statusCode: 403,
                contentType: "text/html",
                bodyData: htmlWithTitle
            )
        )
    }

    func testDiscoverRunningWebServicesReturnsSortedValidResults() async {
        let services = await EdgeLocalDiscovery.discoverRunningWebServices(timeoutPerPort: 0.35)
        let ports = services.map(\.port)
        XCTAssertEqual(ports, ports.sorted())
        for service in services {
            XCTAssertTrue(service.urlString.hasPrefix("http://"))
            XCTAssertFalse(service.title.isEmpty)
            XCTAssertTrue(EdgeLocalDiscovery.isCandidateWebPort(service.port))
        }
    }
}
