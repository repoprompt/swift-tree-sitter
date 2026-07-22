import XCTest

import SwiftTreeSitter
import TestTreeSitterSwift
import TreeSitter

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

	func testDirectHighlightsExactlyMatchGenericHighlights() throws {
		let language = Language(language: tree_sitter_swift())
		let queryText = """
(function_declaration
	"func" @keyword.function @keyword.function
	(simple_identifier) @function.name
	(#eq? @keyword.function "func")
	(#set! category "function")
	(#set! @function.name role "name"))

("func" @keyword)

("func" @keyword.function.detail)

("func" @keyword.function)

("let" @keyword.binding)

(simple_identifier) @identifier
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let text = """
func café() {
	let 名 = 1
}
"""
		let parser = Parser()
		try parser.setLanguage(language)
		let mutableTree = try XCTUnwrap(parser.parse(text))
		let tree = try XCTUnwrap(mutableTree.copy())
		let root = try XCTUnwrap(tree.rootNode)

		let directCursor = query.execute(node: root, in: tree, depth: 2)
		let genericCursor = query.execute(node: root, in: tree, depth: 2)
		let direct = directCursor.highlights()
		let generic = Self.genericHighlights(genericCursor)

		XCTAssertEqual(direct, generic)
		XCTAssertEqual(Array(direct.prefix(5)).map(\.name), [
			"keyword",
			"keyword.function",
			"keyword.function",
			"keyword.function",
			"keyword.function.detail",
		])
		XCTAssertEqual(direct.filter { $0.name == "keyword.function" }.count, 3)

		let functionName = try XCTUnwrap(direct.first { $0.name == "function.name" })
		let sourceData = try XCTUnwrap(text.data(using: .utf16LittleEndian))
		let nameData = try XCTUnwrap("café".data(using: .utf16LittleEndian))
		let nameBytes = try XCTUnwrap(sourceData.range(of: nameData))
		XCTAssertEqual(functionName.tsRange.bytes, UInt32(nameBytes.lowerBound)..<UInt32(nameBytes.upperBound))
		XCTAssertEqual(functionName.tsRange.points, Point(row: 0, column: 10)..<Point(row: 0, column: 18))
		XCTAssertNil(directCursor.next())
		XCTAssertNil(directCursor.nextCapture())
	}

	func testUTF8DirectHighlightsExactlyMatchGenericConvertedStartOrdering() throws {
		let language = Language(language: tree_sitter_swift())
		let queryText = """
(simple_identifier) @child
(tuple_expression) @parent
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let tree = try Self.parseUTF8("(café)", language: language)
		let root = try XCTUnwrap(tree.rootNode)

		let direct = query.execute(node: root, in: tree).highlights()
		let generic = Self.genericHighlights(query.execute(node: root, in: tree))

		XCTAssertEqual(direct, generic)
		XCTAssertEqual(direct.map(\.name), ["child", "parent"])
		XCTAssertEqual(direct.map(\.nameComponents.count), [1, 1])
		XCTAssertEqual(direct.map(\.tsRange.bytes.lowerBound), [1, 0])
		XCTAssertEqual(direct.map(\.range.lowerBound), [0, 0])
	}

	func testDirectHighlightsPreserveStableOrderForComparatorEquivalentCaptures() throws {
		let language = Language(language: tree_sitter_swift())
		let queryText = """
(tuple_expression
	(simple_identifier) @child) @parent
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let tree = try Self.parseUTF8("(café)", language: language)
		let root = try XCTUnwrap(tree.rootNode)

		let direct = query.execute(node: root, in: tree).highlights()
		let generic = Self.genericHighlights(query.execute(node: root, in: tree))

		XCTAssertEqual(direct, generic)
		XCTAssertEqual(direct.map(\.name), ["parent", "child"])
		XCTAssertEqual(direct.map(\.nameComponents.count), [1, 1])
		XCTAssertEqual(direct.map(\.tsRange.bytes.lowerBound), [0, 1])
		XCTAssertEqual(direct.map(\.range.lowerBound), [0, 0])
	}

	func testDirectHighlightsPreserveCursorRangesAndMatchLimit() throws {
		let language = Language(language: tree_sitter_swift())
		let queryData = try XCTUnwrap(Self.rangeQueryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let text = """
func café() {}
let 名 = 1
var résumé = 名
"""
		let parser = Parser()
		try parser.setLanguage(language)
		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)
		let sourceData = try XCTUnwrap(text.data(using: .utf16LittleEndian))
		let letData = try XCTUnwrap("let".data(using: .utf16LittleEndian))
		let letBytes = try XCTUnwrap(sourceData.range(of: letData))

		let directByteCursor = query.execute(node: root, in: tree)
		directByteCursor.matchLimit = 64
		directByteCursor.setByteRange(range: UInt32(letBytes.lowerBound)..<UInt32(letBytes.upperBound))
		let genericByteCursor = query.execute(node: root, in: tree)
		genericByteCursor.matchLimit = 64
		genericByteCursor.setByteRange(range: UInt32(letBytes.lowerBound)..<UInt32(letBytes.upperBound))
		let directByte = directByteCursor.highlights()
		let genericByte = Self.genericHighlights(genericByteCursor)

		XCTAssertEqual(directByte, genericByte)
		XCTAssertEqual(directByte.map(\.name), ["keyword.binding"])
		XCTAssertEqual(directByte.first?.tsRange.bytes, UInt32(letBytes.lowerBound)..<UInt32(letBytes.upperBound))

		let directPointCursor = query.execute(node: root, in: tree)
		directPointCursor.setPointRange(range: Point(row: 2, column: 0)..<Point(row: 2, column: 18))
		let genericPointCursor = query.execute(node: root, in: tree)
		genericPointCursor.setPointRange(range: Point(row: 2, column: 0)..<Point(row: 2, column: 18))
		let directPoint = directPointCursor.highlights()
		let genericPoint = Self.genericHighlights(genericPointCursor)

		XCTAssertEqual(directPoint, genericPoint)
		XCTAssertEqual(directPoint.first?.name, "keyword.binding")
		XCTAssertEqual(directPoint.first?.tsRange.points.lowerBound, Point(row: 2, column: 0))
	}

	func testDirectHighlightsMatchGenericWhenLowMatchLimitDropsResults() throws {
		let language = Language(language: tree_sitter_swift())
		let queryText = """
(source_file
	(_)* @prefix
	(function_declaration) @last)
"""
		let queryData = try XCTUnwrap(queryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let text = (0 ..< 32).map { "func value\($0)() {}" }.joined(separator: "\n")
		let parser = Parser()
		try parser.setLanguage(language)
		let tree = try XCTUnwrap(parser.parse(text))
		let root = try XCTUnwrap(tree.rootNode)

		let fullDirect = query.execute(node: root, in: tree).highlights()
		let fullGeneric = Self.genericHighlights(query.execute(node: root, in: tree))
		let limitedDirectCursor = query.execute(node: root, in: tree)
		limitedDirectCursor.matchLimit = 1
		let limitedGenericCursor = query.execute(node: root, in: tree)
		limitedGenericCursor.matchLimit = 1
		let limitedDirect = limitedDirectCursor.highlights()
		let limitedGeneric = Self.genericHighlights(limitedGenericCursor)

		XCTAssertEqual(fullDirect, fullGeneric)
		XCTAssertEqual(limitedDirect, limitedGeneric)
		XCTAssertLessThan(limitedDirect.count, fullDirect.count)
	}

	func testDirectHighlightsPreserveRemainingResultsAfterMixedConsumption() throws {
		let language = Language(language: tree_sitter_swift())
		let queryData = try XCTUnwrap(Self.rangeQueryText.data(using: .utf8))
		let query = try Query(language: language, data: queryData)
		let parser = Parser()
		try parser.setLanguage(language)
		let tree = try XCTUnwrap(parser.parse("func café() {}\nlet 名 = 1\nvar résumé = 名"))
		let root = try XCTUnwrap(tree.rootNode)

		let directMatchCursor = query.execute(node: root, in: tree)
		let genericMatchCursor = query.execute(node: root, in: tree)
		XCTAssertEqual(directMatchCursor.next()?.patternIndex, genericMatchCursor.next()?.patternIndex)
		XCTAssertEqual(directMatchCursor.highlights(), Self.genericHighlights(genericMatchCursor))

		let directCaptureCursor = query.execute(node: root, in: tree)
		let genericCaptureCursor = query.execute(node: root, in: tree)
		let directCapture = try XCTUnwrap(directCaptureCursor.nextCapture())
		let genericCapture = try XCTUnwrap(genericCaptureCursor.nextCapture())
		XCTAssertEqual(directCapture.name, genericCapture.name)
		XCTAssertEqual(directCapture.patternIndex, genericCapture.patternIndex)
		XCTAssertEqual(directCapture.node.tsRange, genericCapture.node.tsRange)
		XCTAssertEqual(directCaptureCursor.highlights(), Self.genericHighlights(genericCaptureCursor))
	}

	private static let rangeQueryText = """
("func" @keyword.function)
("let" @keyword.binding)
("var" @keyword.binding)
(simple_identifier) @identifier
"""

	private static func parseUTF8(_ text: String, language: Language) throws -> MutableTree {
		let textData = Data(text.utf8)
		let parser = Parser()
		try parser.setLanguage(language)

		return try XCTUnwrap(
			parser.parse(tree: nil as Tree?, encoding: TSInputEncodingUTF8) { offset, _ in
				guard offset < textData.count else {
					return nil
				}

				return textData.subdata(in: offset ..< textData.count)
			}
		)
	}

	private static func genericHighlights(_ sequence: some Sequence<QueryMatch>) -> [NamedRange] {
		sequence.highlights()
	}
#endif
}
