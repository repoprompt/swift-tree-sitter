import XCTest

import SwiftTreeSitter
import TestTreeSitterSwift

final class QueryTests: XCTestCase {
#if !os(WASI)
	func testParseQueryWithSetDirectives() throws {
		let language = Language(language: tree_sitter_swift())

		let queryText = """
("func" @keyword.function (#set! abc "def"))
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)

		let text = """
func main() {
}
"""

		let parser = Parser()
		try parser.setLanguage(language)

		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)

		let cursor = query.execute(node: root, in: tree)

		let match = try XCTUnwrap(cursor.next())
		XCTAssertEqual(match.metadata["abc"], "def")
	}

	func testParseQueryWithCaptureSetDirectives() throws {
		let language = Language(language: tree_sitter_swift())

		let queryText = """
("func" @keyword.function (#set! @keyword.function abc "def"))
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)

		let text = """
func main() {
}
"""

		let parser = Parser()
		try parser.setLanguage(language)

		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)

		let cursor = query.execute(node: root, in: tree)

		let match = try XCTUnwrap(cursor.next())
		XCTAssertTrue(match.metadata.isEmpty)

		let capture = try XCTUnwrap(match.captures.first)

		XCTAssertEqual(capture.metadata["abc"], "def")
	}

	func testCachedMaterializationMetadataPreservesPatternAndPredicateSemantics() throws {
		let language = Language(language: tree_sitter_swift())

		let queryText = """
("func" @shared.capture
	(#eq? @shared.capture "func")
	(#set! category "discarded")
	(#set! category "function")
	(#set! @shared.capture role "discarded")
	(#set! @shared.capture role "function"))

("let" @shared.capture
	(#eq? @shared.capture "let")
	(#set! category "binding")
	(#set! @shared.capture role "binding"))
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)

		let text = """
func main() {
	let value = 0
}
"""

		let parser = Parser()
		try parser.setLanguage(language)

		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)
		let matches = Array(query.execute(node: root, in: tree))

		XCTAssertEqual(matches.count, 2)
		XCTAssertEqual(matches.map(\.patternIndex), [0, 1])
		XCTAssertEqual(matches.map(\.predicates.count), [5, 3])
		XCTAssertEqual(matches[0].metadata, ["category": "function"])
		XCTAssertEqual(matches[1].metadata, ["category": "binding"])

		let captures = try matches.map { try XCTUnwrap($0.captures.first) }
		XCTAssertEqual(captures.map(\.name), ["shared.capture", "shared.capture"])
		XCTAssertEqual(captures.map(\.nameComponents), [["shared", "capture"], ["shared", "capture"]])
		XCTAssertEqual(captures[0].metadata, ["role": "function"])
		XCTAssertEqual(captures[1].metadata, ["role": "binding"])

		let resolvedMatches = Array(
			query.execute(node: root, in: tree).resolve(with: Predicate.Context(string: text))
		)
		XCTAssertEqual(resolvedMatches.map(\.patternIndex), [0, 1])

		let captureCursor = query.execute(node: root, in: tree)
		var streamedCaptures: [QueryCapture] = []
		while let capture = captureCursor.nextCapture() {
			streamedCaptures.append(capture)
		}

		XCTAssertEqual(streamedCaptures.map(\.patternIndex), [0, 1])
		XCTAssertEqual(streamedCaptures.map(\.name), captures.map(\.name))
		XCTAssertEqual(streamedCaptures.map(\.nameComponents), captures.map(\.nameComponents))
		XCTAssertEqual(streamedCaptures.map(\.metadata), captures.map(\.metadata))
	}

	func testNextCapturePreservesDistinctMetadataForMultipleCapturesInOneMatch() throws {
		let language = Language(language: tree_sitter_swift())
		let queryText = """
(function_declaration
	"func" @keyword.function
	(simple_identifier) @function.name
	(#set! @keyword.function role "keyword")
	(#set! @function.name role "name"))
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let parser = Parser()
		try parser.setLanguage(language)
		let tree = try XCTUnwrap(parser.parse("func main() {}"))
		let root = try XCTUnwrap(tree.rootNode)

		let match = try XCTUnwrap(query.execute(node: root, in: tree).next())
		XCTAssertEqual(match.captures.map(\.name), ["keyword.function", "function.name"])
		XCTAssertEqual(match.captures.map(\.metadata), [["role": "keyword"], ["role": "name"]])

		let captureCursor = query.execute(node: root, in: tree)
		var streamedCaptures: [QueryCapture] = []
		while let capture = captureCursor.nextCapture() {
			streamedCaptures.append(capture)
		}

		XCTAssertEqual(streamedCaptures.map(\.index), match.captures.map(\.index))
		XCTAssertEqual(streamedCaptures.map(\.name), match.captures.map(\.name))
		XCTAssertEqual(streamedCaptures.map(\.nameComponents), match.captures.map(\.nameComponents))
		XCTAssertEqual(streamedCaptures.map(\.patternIndex), match.captures.map(\.patternIndex))
		XCTAssertEqual(streamedCaptures.map(\.range), match.captures.map(\.range))
		XCTAssertEqual(streamedCaptures.map(\.metadata), match.captures.map(\.metadata))
	}

	func testHighlightsQuerySorting() throws {
		let language = Language(language: tree_sitter_swift())

		let queryText = """
("func" @a)

("func" @a.b.c)

("func" @a.b)
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)

		let text = """
func main() {
}
"""

		let parser = Parser()
		try parser.setLanguage(language)

		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)

		let cursor = query.execute(node: root, in: tree)

		let expectedPoints = Point(row: 0, column: 0)..<Point(row: 0, column: 8)
		let expectedRange = TSRange(points: expectedPoints, bytes: 0..<8)
		let expected = [
			NamedRange(nameComponents: ["a"], tsRange: expectedRange),
			NamedRange(nameComponents: ["a", "b"], tsRange: expectedRange),
			NamedRange(nameComponents: ["a", "b", "c"], tsRange: expectedRange)
		]

		XCTAssertEqual(cursor.highlights(), expected)
	}
#endif
}
