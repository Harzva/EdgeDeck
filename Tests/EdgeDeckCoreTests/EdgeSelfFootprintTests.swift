import Darwin
import Foundation
import XCTest
@testable import EdgeDeckCore

final class EdgeSelfFootprintTests: XCTestCase {
    private let bytesPerMB: UInt64 = 1_048_576

    func testHealthClassificationThresholdsAndBoundaries() {
        XCTAssertEqual(EdgeFootprintHealth.elevatedThresholdMB, 80)
        XCTAssertEqual(EdgeFootprintHealth.anomalyThresholdMB, 160)

        XCTAssertEqual(EdgeFootprintHealth.optimal.displayLabel, "极低耗")
        XCTAssertEqual(EdgeFootprintHealth.elevated.displayLabel, "偏高")
        XCTAssertEqual(EdgeFootprintHealth.anomaly.displayLabel, "异常高耗")

        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: -5), .optimal)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 0), .optimal)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 17.4), .optimal)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 80.0), .optimal)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: .nan), .optimal)

        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 80.01), .elevated)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 112.0), .elevated)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 160.0), .elevated)

        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 160.01), .anomaly)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: 320.0), .anomaly)
        XCTAssertEqual(EdgeFootprintHealth.classify(footprintMB: .infinity), .anomaly)
    }

    func testSnapshotFormattingSummaryLinesAndOptimizationHints() {
        let fixedDate = Date(timeIntervalSince1970: 1_780_000_000)

        let zero = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 0,
            residentBytes: 0,
            activeWebViewCount: -3,
            sampledAt: fixedDate
        )
        XCTAssertEqual(zero.activeWebViewCount, 0)
        XCTAssertEqual(zero.health, .optimal)
        XCTAssertEqual(zero.formattedFootprint, "0 MB")
        XCTAssertEqual(zero.summaryLine, "自身 0 MB · 极低耗")
        XCTAssertNil(zero.needsOptimizationHint)

        let small = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: UInt64(5.5 * Double(bytesPerMB)),
            residentBytes: 12 * bytesPerMB,
            sampledAt: fixedDate
        )
        XCTAssertEqual(small.footprintMB, 5.5, accuracy: 0.01)
        XCTAssertEqual(small.residentMB, 12.0, accuracy: 0.01)
        XCTAssertEqual(small.formattedFootprint, "5.5 MB")
        XCTAssertEqual(small.summaryLine, "自身 5.5 MB · 极低耗")
        XCTAssertNil(small.needsOptimizationHint)

        let optimal = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 17 * bytesPerMB,
            residentBytes: 42 * bytesPerMB,
            activeWebViewCount: 0,
            sampledAt: fixedDate
        )
        XCTAssertEqual(optimal.health, .optimal)
        XCTAssertEqual(optimal.formattedFootprint, "17 MB")
        XCTAssertEqual(optimal.summaryLine, "自身 17 MB · 极低耗")
        XCTAssertNil(optimal.needsOptimizationHint)

        let elevatedWithWeb = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 112 * bytesPerMB,
            residentBytes: 150 * bytesPerMB,
            activeWebViewCount: 1,
            sampledAt: fixedDate
        )
        XCTAssertEqual(elevatedWithWeb.health, .elevated)
        XCTAssertEqual(elevatedWithWeb.formattedFootprint, "112 MB")
        XCTAssertEqual(elevatedWithWeb.summaryLine, "自身 112 MB · 偏高 · 1 网页")
        let elevatedWebHint = elevatedWithWeb.needsOptimizationHint
        XCTAssertNotNil(elevatedWebHint)
        XCTAssertTrue(elevatedWebHint?.contains("1") == true)
        XCTAssertTrue(elevatedWebHint?.contains("释放") == true)

        let elevatedNoWeb = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 95 * bytesPerMB,
            activeWebViewCount: 0,
            sampledAt: fixedDate
        )
        XCTAssertEqual(elevatedNoWeb.health, .elevated)
        XCTAssertEqual(elevatedNoWeb.summaryLine, "自身 95 MB · 偏高")
        XCTAssertNotNil(elevatedNoWeb.needsOptimizationHint)

        let anomalyWithWeb = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 215 * bytesPerMB,
            residentBytes: 260 * bytesPerMB,
            activeWebViewCount: 2,
            sampledAt: fixedDate
        )
        XCTAssertEqual(anomalyWithWeb.health, .anomaly)
        XCTAssertEqual(anomalyWithWeb.formattedFootprint, "215 MB")
        XCTAssertEqual(anomalyWithWeb.summaryLine, "自身 215 MB · 异常高耗 · 2 网页")
        let anomalyHint = anomalyWithWeb.needsOptimizationHint
        XCTAssertNotNil(anomalyHint)
        XCTAssertTrue(anomalyHint?.contains("异常") == true)
        XCTAssertTrue(anomalyHint?.contains("2") == true)

        let anomalyNoWeb = EdgeSelfFootprintSnapshot(
            physicalFootprintBytes: 240 * bytesPerMB,
            activeWebViewCount: 0,
            sampledAt: fixedDate
        )
        XCTAssertEqual(anomalyNoWeb.health, .anomaly)
        XCTAssertNotNil(anomalyNoWeb.needsOptimizationHint)
    }

    func testLiveMachSampleReturnsPositiveMetricsFast() {
        let fixedDate = Date(timeIntervalSince1970: 1_780_000_123)
        let start = CFAbsoluteTimeGetCurrent()
        let snapshot = EdgeSelfFootprintSampler.sample(activeWebViewCount: 0, now: fixedDate)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        XCTAssertGreaterThan(snapshot.physicalFootprintBytes, 0)
        XCTAssertGreaterThan(snapshot.residentBytes, 0)
        XCTAssertGreaterThan(snapshot.footprintMB, 0)
        XCTAssertGreaterThan(snapshot.residentMB, 0)
        XCTAssertEqual(snapshot.activeWebViewCount, 0)
        XCTAssertEqual(snapshot.sampledAt, fixedDate)
        XCTAssertEqual(snapshot.health, EdgeFootprintHealth.classify(footprintMB: snapshot.footprintMB))
        XCTAssertTrue(snapshot.summaryLine.hasPrefix("自身 "))
        XCTAssertLessThan(elapsed, 0.25)

        let withWebViews = EdgeSelfFootprintSampler.sample(activeWebViewCount: 2, now: fixedDate)
        XCTAssertEqual(withWebViews.activeWebViewCount, 2)
        XCTAssertTrue(withWebViews.summaryLine.hasSuffix("· 2 网页"))
    }

    func testSamplerFallsBackSafelyOnMachFailure() {
        let fixedDate = Date(timeIntervalSince1970: 1_780_000_456)
        let fallback = EdgeSelfFootprintSampler.sample(activeWebViewCount: 1, now: fixedDate) {
            (KERN_FAILURE, 999 * bytesPerMB, 888 * bytesPerMB)
        }
        XCTAssertEqual(fallback.physicalFootprintBytes, 0)
        XCTAssertEqual(fallback.residentBytes, 0)
        XCTAssertEqual(fallback.activeWebViewCount, 1)
        XCTAssertEqual(fallback.health, .optimal)
        XCTAssertEqual(fallback.formattedFootprint, "0 MB")
        XCTAssertEqual(fallback.summaryLine, "自身 0 MB · 极低耗 · 1 网页")
        XCTAssertNil(fallback.needsOptimizationHint)
        XCTAssertEqual(fallback.sampledAt, fixedDate)
    }

    func testReclaimURLCacheRemovesSharedCachedResponses() throws {
        let url = try XCTUnwrap(URL(string: "https://edgedeck.local/self-footprint-cache-test"))
        let request = URLRequest(url: url)
        let response = try XCTUnwrap(
            HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)
        )
        let cached = CachedURLResponse(
            response: response,
            data: Data("edge-cache-payload".utf8),
            userInfo: nil,
            storagePolicy: .allowedInMemoryOnly
        )
        let isolatedCache = URLCache(memoryCapacity: 1_048_576, diskCapacity: 0, directory: nil)
        isolatedCache.storeCachedResponse(cached, for: request)
        XCTAssertNotNil(isolatedCache.cachedResponse(for: request))

        EdgeSelfFootprintSampler.reclaimURLCache(isolatedCache)
        XCTAssertNil(isolatedCache.cachedResponse(for: request))
    }
}
