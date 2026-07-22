import Foundation
import SwiftTreeSitter
import TestTreeSitterSwift
import XCTest

final class QueryMaterializationBenchmarkTests: XCTestCase {
    func testFixedSwiftQueryMaterialization() throws {
        guard ProcessInfo.processInfo.environment["SWIFT_TREESITTER_RUN_QUERY_BENCHMARKS"] == "1" else {
            throw XCTSkip("Set SWIFT_TREESITTER_RUN_QUERY_BENCHMARKS=1 to run the query benchmark")
        }

        let language = Language(language: tree_sitter_swift())
        let parser = Parser()
        try parser.setLanguage(language)

        let source = Self.swiftSource(declarationCount: 1000)
        let tree = try XCTUnwrap(parser.parse(source))
        let root = try XCTUnwrap(tree.rootNode)
        let queryData = try XCTUnwrap(Self.queryText.data(using: .utf8))
        let query = try Query(language: language, data: queryData)

        let referenceCounts = Self.exhaustMatches(query: query, root: root, tree: tree)
        XCTAssertGreaterThan(referenceCounts.matches, 0)
        XCTAssertGreaterThan(referenceCounts.captures, 0)
        let genericReference = Self.genericHighlights(query: query, root: root, tree: tree)
        XCTAssertEqual(genericReference.count, referenceCounts.captures)
        XCTAssertEqual(Self.materializeHighlights(query: query, root: root, tree: tree), genericReference)

        for _ in 0 ..< 5 {
            let counts = Self.exhaustMatches(query: query, root: root, tree: tree)
            XCTAssertEqual(counts.matches, referenceCounts.matches)
            XCTAssertEqual(counts.captures, referenceCounts.captures)
        }
        for _ in 0 ..< 5 {
            let highlights = Self.materializeHighlights(query: query, root: root, tree: tree)
            XCTAssertEqual(highlights, genericReference)
        }

        var rawSamplesMS: [Double] = []
        for _ in 0 ..< 20 {
            let start = ProcessInfo.processInfo.systemUptime
            let counts = Self.exhaustMatches(query: query, root: root, tree: tree)
            rawSamplesMS.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            XCTAssertEqual(counts.matches, referenceCounts.matches)
            XCTAssertEqual(counts.captures, referenceCounts.captures)
        }

        var highlightsSamplesMS: [Double] = []
        for _ in 0 ..< 20 {
            let start = ProcessInfo.processInfo.systemUptime
            let highlights = Self.materializeHighlights(query: query, root: root, tree: tree)
            highlightsSamplesMS.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
            XCTAssertEqual(highlights, genericReference)
        }

        let rawSummary = Self.summary(rawSamplesMS)
        let highlightsSummary = Self.summary(highlightsSamplesMS)
        print(
            [
                "SWIFTTREESITTER_QUERY_BENCHMARK",
                "workload=swift-fixed-1000",
                "raw_samples_ms=\(Self.formatted(rawSamplesMS))",
                "highlights_samples_ms=\(Self.formatted(highlightsSamplesMS))",
                "raw_median_ms=\(Self.milliseconds(rawSummary.median))",
                "raw_p95_ms=\(Self.milliseconds(rawSummary.p95))",
                "raw_max_ms=\(Self.milliseconds(rawSummary.max))",
                "highlights_median_ms=\(Self.milliseconds(highlightsSummary.median))",
                "highlights_p95_ms=\(Self.milliseconds(highlightsSummary.p95))",
                "highlights_max_ms=\(Self.milliseconds(highlightsSummary.max))",
                "matches=\(referenceCounts.matches)",
                "captures=\(referenceCounts.captures)",
                "exact_parity=true",
            ].joined(separator: " ")
        )
    }

    private static let queryText = """
    ("func" @keyword.function
      (#set! scope "declaration")
      (#set! @keyword.function role "function"))

    ("let" @keyword.binding.immutable
      (#set! scope "declaration")
      (#set! @keyword.binding.immutable role "immutable"))

    ("var" @keyword.binding.mutable
      (#set! scope "declaration")
      (#set! @keyword.binding.mutable role "mutable"))
    """

    private static func swiftSource(declarationCount: Int) -> String {
        (0 ..< declarationCount).map { index in
            """
            struct Benchmark\(index) {
                let immutable\(index): Int = \(index)
                var mutable\(index): Int = \(index)

                func transform\(index)(_ input: Int) -> Int {
                    input + immutable\(index) + mutable\(index)
                }
            }
            """
        }.joined(separator: "\n")
    }

    private static func exhaustMatches(query: Query, root: Node, tree: MutableTree) -> (matches: Int, captures: Int) {
        let cursor = query.execute(node: root, in: tree)
        var matchCount = 0
        var captureCount = 0

        while let match = cursor.next() {
            matchCount += 1
            captureCount += match.captures.count
        }

        return (matchCount, captureCount)
    }

    private static func materializeHighlights(query: Query, root: Node, tree: MutableTree) -> [NamedRange] {
        query.execute(node: root, in: tree).highlights()
    }

    private static func genericHighlights(query: Query, root: Node, tree: MutableTree) -> [NamedRange] {
        genericHighlights(query.execute(node: root, in: tree))
    }

    private static func genericHighlights(_ sequence: some Sequence<QueryMatch>) -> [NamedRange] {
        sequence.highlights()
    }

    private static func summary(_ samples: [Double]) -> (median: Double, p95: Double, max: Double) {
        precondition(samples.isEmpty == false)
        let sorted = samples.sorted()
        let midpoint = sorted.count / 2
        let median: Double = if sorted.count.isMultiple(of: 2) {
            (sorted[midpoint - 1] + sorted[midpoint]) / 2
        } else {
            sorted[midpoint]
        }
        let p95Index = max(0, Int(ceil(0.95 * Double(sorted.count))) - 1)
        return (median, sorted[p95Index], sorted[sorted.count - 1])
    }

    private static func formatted(_ samples: [Double]) -> String {
        "[\(samples.map(milliseconds).joined(separator: ","))]"
    }

    private static func milliseconds(_ value: Double) -> String {
        String(format: "%.3f", value)
    }
}
