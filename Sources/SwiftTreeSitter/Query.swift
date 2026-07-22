import Foundation
import TreeSitter

public enum QueryError: Error {
    case none
    case syntax(UInt32)
    case nodeType(UInt32)
    case field(UInt32)
    case capture(UInt32)
    case structure(UInt32)
    case unknown(UInt32)

    init(offset: UInt32, internalError: TSQueryError) {
        switch internalError {
        case TSQueryErrorNone:
            self = .none
        case TSQueryErrorSyntax:
            self = .syntax(offset)
        case TSQueryErrorNodeType:
            self = .nodeType(offset)
        case TSQueryErrorField:
            self = .field(offset)
        case TSQueryErrorCapture:
            self = .capture(offset)
        case TSQueryErrorStructure:
            self = .structure(offset)
        default:
            self = .unknown(offset)
        }
    }
}

public enum QueryPredicateError: Error {
    case valueNotFound
    case unrecognizedStepType
    case queryInvalid
    case textContentUnavailable
}

private struct QueryCaptureMaterialization {
    static let missing = QueryCaptureMaterialization(name: nil, nameComponents: [], metadata: [:])

    let name: String?
    let nameComponents: [String]
    let metadata: [String: String]
}

private struct QueryCaptureDescriptor {
    let name: String?
    let nameComponents: [String]
}

private struct QueryPatternMaterializationMetadata {
    static let empty = QueryPatternMaterializationMetadata(matchMetadata: [:], captureMetadata: [:])

    let matchMetadata: [String: String]
    let captureMetadata: [Int: [String: String]]
}

private struct DirectHighlightRecord {
    let nameComponents: [String]
    let tsRange: TSRange
    let rangeLowerBound: Int
    let depth: Int
    let patternIndex: Int
    let ordinal: Int
}

private struct RawQueryCapture {
    let capture: TSQueryCapture
    let patternIndex: Int
}

/// An object that represents a collection of tree-sitter query statements.
///
/// Typically, query definitions are stored in a `.scm` file.
///
/// Tree-sitter's official documentation: [Pattern Matching with Queries](https://tree-sitter.github.io/tree-sitter/using-parsers#pattern-matching-with-queries)
public final class Query: Sendable {
    let internalQueryPointer: SendableOpaquePointer
    let predicateList: [[Predicate]]
    private let captureDescriptors: [QueryCaptureDescriptor]
    private let patternMaterializationMetadata: [QueryPatternMaterializationMetadata]

    /// Construct a query object from scm data
    ///
    /// This operation has do to a lot of work, especially if any
    /// patterns contain predicates. You should expect it will
    /// be expensive.
    public init(language: Language, data: Data) throws {
        let dataLength = data.count
        var errorOffset: UInt32 = 0
        var queryError: TSQueryError = TSQueryErrorNone

        let result = data.withUnsafeBytes { byteBuffer -> OpaquePointer? in
            guard let ptr = byteBuffer.baseAddress?.bindMemory(to: CChar.self, capacity: dataLength) else {
                return nil
            }

            return ts_query_new(language.tsLanguage,
                                ptr,
								UInt32(dataLength),
                                &errorOffset,
                                &queryError)
        }

        guard let queryPtr = result else {
            throw QueryError(offset: errorOffset, internalError: queryError)
        }

		var shouldDeleteQuery = true
		defer {
			if shouldDeleteQuery {
				ts_query_delete(queryPtr)
			}
		}

        let predicateList = try PredicateParser().predicates(in: queryPtr)
        let captureDescriptors = Self.captureDescriptors(in: queryPtr)

        self.internalQueryPointer = SendableOpaquePointer(queryPtr)
        self.predicateList = predicateList
        self.captureDescriptors = captureDescriptors
        self.patternMaterializationMetadata = Self.patternMaterializationMetadata(
            predicates: predicateList,
            captureDescriptors: captureDescriptors
        )
		shouldDeleteQuery = false
    }

	/// Construct a query object from scm data located at a url
	public convenience init(language: Language, url: URL) throws {
		try self.init(language: language, data: try Data(contentsOf: url))
	}

    deinit {
        ts_query_delete(internalQuery)
    }

	var internalQuery: OpaquePointer {
		internalQueryPointer.pointer
	}

    public var patternCount: Int {
        return Int(ts_query_pattern_count(internalQuery))
    }

    public var captureCount: Int {
        return Int(ts_query_capture_count(internalQuery))
    }

    public var stringCount: Int {
        return Int(ts_query_string_count(internalQuery))
    }

	/// Run a query
	///
	/// - Parameter node: the root node for the query
	/// - Parameter tree: a reference to the tree
	/// - Parameter depth: the language injection depth
	public func execute(node: Node, in tree: Tree, depth: Int = 0) -> QueryCursor {
		let cursor = QueryCursor(internalTree: tree, depth: depth)

        cursor.execute(query: self, node: node)

        return cursor
    }

	public func execute(node: Node, in tree: MutableTree) -> QueryCursor {
		execute(node: node, in: tree.tree)
	}

	/// Run a query against the root node of a tree.
	///
	/// - Parameter tree: a reference to the tree
	/// - Parameter depth: the language injection depth
	public func execute(in tree: Tree, depth: Int = 0) -> QueryCursor {
		let cursor = QueryCursor(internalTree: tree, depth: depth)

		if let node = tree.rootNode {
			cursor.execute(query: self, node: node)
		}

		return cursor
	}

	public func execute(in tree: MutableTree) -> QueryCursor {
		execute(in: tree.tree)
	}

    public func captureName(for id: Int) -> String? {
        var length: UInt32 = 0

        guard let cStr = ts_query_capture_name_for_id(internalQuery, UInt32(id), &length) else {
            return nil
        }

        return String(cString: cStr)
    }

    public func stringName(for id: Int) -> String? {
        var length: UInt32 = 0

        guard let cStr = ts_query_string_value_for_id(internalQuery, UInt32(id), &length) else {
            return nil
        }

        return String(cString: cStr)
    }

    public func predicates(for patternIndex: Int) -> [Predicate] {
        return predicateList[patternIndex]
    }

    public var hasPredicates: Bool {
        for i in 0..<patternCount {
            if predicates(for: i).isEmpty == false {
                return true
            }
        }

        return false
    }

    fileprivate func captureMaterialization(for captureIndex: Int, patternIndex: Int) -> QueryCaptureMaterialization {
        guard captureDescriptors.indices.contains(captureIndex) else {
            return .missing
        }

        let descriptor = captureDescriptors[captureIndex]
        let metadata = patternMaterializationMetadata.indices.contains(patternIndex)
            ? patternMaterializationMetadata[patternIndex].captureMetadata[captureIndex] ?? [:]
            : [:]

        return QueryCaptureMaterialization(
            name: descriptor.name,
            nameComponents: descriptor.nameComponents,
            metadata: metadata
        )
    }

    fileprivate func highlightNameComponents(for captureIndex: Int) -> [String]? {
        guard captureDescriptors.indices.contains(captureIndex) else {
            return nil
        }

        let descriptor = captureDescriptors[captureIndex]
        guard descriptor.name != nil, descriptor.nameComponents.isEmpty == false else {
            return nil
        }

        return descriptor.nameComponents
    }

    fileprivate func materializationMetadata(for patternIndex: Int) -> QueryPatternMaterializationMetadata {
        guard patternMaterializationMetadata.indices.contains(patternIndex) else {
            return .empty
        }

        return patternMaterializationMetadata[patternIndex]
    }

    fileprivate func predicatesIfPresent(for patternIndex: Int) -> [Predicate] {
        guard predicateList.indices.contains(patternIndex) else {
            return []
        }

        return predicateList[patternIndex]
    }

    private static func captureDescriptors(in query: OpaquePointer) -> [QueryCaptureDescriptor] {
        (0..<Int(ts_query_capture_count(query))).map { captureIndex in
            var length: UInt32 = 0
            let name = ts_query_capture_name_for_id(query, UInt32(captureIndex), &length).map(String.init(cString:))

            return QueryCaptureDescriptor(
                name: name,
                nameComponents: name?.components(separatedBy: ".") ?? []
            )
        }
    }

    private static func patternMaterializationMetadata(
        predicates predicateList: [[Predicate]],
        captureDescriptors: [QueryCaptureDescriptor]
    ) -> [QueryPatternMaterializationMetadata] {
        let captureIndicesByName = Dictionary(
            uniqueKeysWithValues: captureDescriptors.enumerated().compactMap { captureIndex, descriptor in
                descriptor.name.map { ($0, captureIndex) }
            }
        )

        return predicateList.map { predicates in
            var matchMetadata: [String: String] = [:]
            var captureMetadata: [Int: [String: String]] = [:]

            for predicate in predicates {
                guard case let .set(captureName, key, value) = predicate else {
                    continue
                }

                guard let captureName else {
                    matchMetadata[key] = value
                    continue
                }

                guard let captureIndex = captureIndicesByName[captureName] else {
                    continue
                }

                captureMetadata[captureIndex, default: [:]][key] = value
            }

            return QueryPatternMaterializationMetadata(
                matchMetadata: matchMetadata,
                captureMetadata: captureMetadata
            )
        }
    }
}

public struct QueryCapture {
    public let node: Node
    public let index: Int
    public let nameComponents: [String]
    public let patternIndex: Int
	public let metadata: [String: String]
	private let captureName: String?

	/// The language injection depth.
	public let depth: Int

	fileprivate init?(
		tsCapture: TSQueryCapture,
		internalTree: Tree,
		materialization: QueryCaptureMaterialization,
		patternIndex: Int,
		depth: Int
	) {
		guard let node = Node(internalNode: tsCapture.node, internalTree: internalTree) else {
            return nil
        }

        self.node = node
        self.index = Int(tsCapture.index)
        self.nameComponents = materialization.nameComponents
        self.patternIndex = patternIndex
		self.metadata = materialization.metadata
		self.captureName = materialization.name
		self.depth = depth
    }

    public var range: NSRange {
        return node.range
    }

    public var name: String? {
        return captureName
    }
}

extension QueryCapture: CustomDebugStringConvertible {
    public var debugDescription: String {
        let name = name ?? ""

        return "<capture \(index) \"\(name)\": \(node.debugDescription)>"
    }
}

extension QueryCapture: Comparable {
    public static func < (lhs: QueryCapture, rhs: QueryCapture) -> Bool {
		if lhs.depth != rhs.depth {
			return lhs.depth < rhs.depth
		}

        if lhs.range.lowerBound != rhs.range.lowerBound {
            return lhs.range.lowerBound < rhs.range.lowerBound
        }

        if lhs.nameComponents.count != rhs.nameComponents.count {
            return lhs.nameComponents.count < rhs.nameComponents.count
        }

        return lhs.patternIndex < rhs.patternIndex
    }
}

public struct QueryMatch {
    public var id: Int
    public var patternIndex: Int
    public var captures: [QueryCapture]
    public let predicates: [Predicate]
	public let metadata: [String: String]

    public func captures(named name: String) -> [QueryCapture] {
        return captures.filter({ $0.name == name })
    }

	/// Returns all nodes that correspond to the captures.
	public var nodes: [Node] {
		captures.map { $0.node }
	}

	/// Returns a range that spans all captures.
	public var range: NSRange? {
		guard let first = captures.first else {
			return nil
		}

		return captures.dropFirst().reduce(first.range, { $0.union($1.range) })
	}

	/// Determines if this match is actually allowed given the context.
	public func allowed(in context: Predicate.Context) -> Bool {
		predicates.allSatisfy { $0.allowsMatch(self, context: context) }
	}
}

/// A tree-sitter TSQueryCursor wrapper
///
/// This class is pretty faithful to to C API. However, it does evaluate `#set!` directives.
public final class QueryCursor {
    let internalCursor: OpaquePointer
	let internalTree: Tree
	let depth: Int
	private var hasAdvanced = false

    public private(set) var activeQuery: Query?

	init(internalTree: Tree, depth: Int) {
        self.internalCursor = ts_query_cursor_new()
		self.internalTree = internalTree
		self.depth = depth
    }

    deinit {
        ts_query_cursor_delete(internalCursor)
    }

    /// Run a query
    ///
    /// Note that the node **and** the Tree is is part of
    /// must remain valid as long as the query is being used.
    ///
    /// - Parameter query: the query object to execute
    /// - Parameter node: the root node for the query
    public func execute(query: Query, node: Node) {
        self.activeQuery = query
		hasAdvanced = false

        ts_query_cursor_exec(internalCursor, query.internalQuery, node.internalNode)
    }

    public var matchLimit: Int {
        get {
            Int(ts_query_cursor_match_limit(internalCursor))
        }
        set {
            ts_query_cursor_set_match_limit(internalCursor, UInt32(newValue))
        }
    }

    public func setByteRange(range: Range<UInt32>) {
        ts_query_cursor_set_byte_range(internalCursor, range.lowerBound, range.upperBound)
    }

    public func setRange(_ range: NSRange) {
        setByteRange(range: range.byteRange)
    }

    public func setPointRange(range: Range<Point>) {
        let start = range.lowerBound.internalPoint
        let end = range.upperBound.internalPoint

        ts_query_cursor_set_point_range(internalCursor, start, end)
    }

    @available(*, deprecated, renamed: "next")
    public func nextMatch() -> QueryMatch? {
        return next()
    }

    public func nextCapture() -> QueryCapture? {
        guard let rawCapture = nextRawCapture() else {
            return nil
        }

        let capture = rawCapture.capture
        let patternIndex = rawCapture.patternIndex
        let materialization = activeQuery?.captureMaterialization(
            for: Int(capture.index),
            patternIndex: patternIndex
        ) ?? .missing

		return QueryCapture(
			tsCapture: capture,
			internalTree: internalTree,
			materialization: materialization,
			patternIndex: patternIndex,
			depth: depth
		)
    }

    func directHighlights() -> [NamedRange] {
        guard hasAdvanced == false else {
            return AnySequence<QueryMatch>(self).highlights()
        }
        guard let activeQuery else {
            return []
        }

        var records: [DirectHighlightRecord] = []
        var ordinal = 0
        var previousDepth: Int?
        var previousRangeLowerBound: Int?
        var requiresGlobalSort = false

        while let rawCapture = nextRawCapture() {
            defer { ordinal += 1 }

            let capture = rawCapture.capture
            guard let nameComponents = activeQuery.highlightNameComponents(for: Int(capture.index)),
                  let tsRange = Self.tsRange(for: capture.node)
            else {
                continue
            }

            let rangeLowerBound = tsRange.bytes.range.lowerBound
            if let previousDepth, let previousRangeLowerBound,
               depth < previousDepth || (depth == previousDepth && rangeLowerBound < previousRangeLowerBound)
            {
                requiresGlobalSort = true
            }

            records.append(
                DirectHighlightRecord(
                    nameComponents: nameComponents,
                    tsRange: tsRange,
                    rangeLowerBound: rangeLowerBound,
                    depth: depth,
                    patternIndex: rawCapture.patternIndex,
                    ordinal: ordinal
                )
            )
            previousDepth = depth
            previousRangeLowerBound = rangeLowerBound
        }

        if requiresGlobalSort {
            records.sort(by: Self.directHighlightLessThan)
        } else {
            Self.sortEqualStartGroups(in: &records)
        }

        return records.map {
            NamedRange(nameComponents: $0.nameComponents, tsRange: $0.tsRange)
        }
    }

    private func nextRawCapture() -> RawQueryCapture? {
        hasAdvanced = true
        var match = TSQueryMatch(id: 0, pattern_index: 0, capture_count: 0, captures: nil)
        var index: UInt32 = 0

        if ts_query_cursor_next_capture(internalCursor, &match, &index) == false {
            return nil
        }

        let captureBuffer = UnsafeBufferPointer<TSQueryCapture>(start: match.captures,
                                                                count: Int(match.capture_count))
        let bufferIndex = Int(index)
        guard captureBuffer.indices.contains(bufferIndex) else {
            return nil
        }

        return RawQueryCapture(
            capture: captureBuffer[bufferIndex],
            patternIndex: Int(match.pattern_index)
        )
    }

    private static func tsRange(for node: TSNode) -> TSRange? {
        guard ts_node_is_null(node) == false else {
            return nil
        }

        let points = Point(internalPoint: ts_node_start_point(node))..<Point(internalPoint: ts_node_end_point(node))
        let bytes = ts_node_start_byte(node)..<ts_node_end_byte(node)

        return TSRange(points: points, bytes: bytes)
    }

    private static func directHighlightLessThan(_ lhs: DirectHighlightRecord, _ rhs: DirectHighlightRecord) -> Bool {
        if lhs.depth != rhs.depth {
            return lhs.depth < rhs.depth
        }
        if lhs.rangeLowerBound != rhs.rangeLowerBound {
            return lhs.rangeLowerBound < rhs.rangeLowerBound
        }

        return equalStartHighlightLessThan(lhs, rhs)
    }

    private static func equalStartHighlightLessThan(_ lhs: DirectHighlightRecord, _ rhs: DirectHighlightRecord) -> Bool {
        if lhs.nameComponents.count != rhs.nameComponents.count {
            return lhs.nameComponents.count < rhs.nameComponents.count
        }
        if lhs.patternIndex != rhs.patternIndex {
            return lhs.patternIndex < rhs.patternIndex
        }

        return lhs.ordinal < rhs.ordinal
    }

    private static func sortEqualStartGroups(in records: inout [DirectHighlightRecord]) {
        var groupStart = records.startIndex

        while groupStart < records.endIndex {
            var groupEnd = records.index(after: groupStart)
            let groupDepth = records[groupStart].depth
            let groupRangeLowerBound = records[groupStart].rangeLowerBound

            while groupEnd < records.endIndex,
                  records[groupEnd].depth == groupDepth,
                  records[groupEnd].rangeLowerBound == groupRangeLowerBound
            {
                groupEnd = records.index(after: groupEnd)
            }

            if records.distance(from: groupStart, to: groupEnd) > 1 {
                let sortedGroup = records[groupStart..<groupEnd].sorted(by: equalStartHighlightLessThan)
                records.replaceSubrange(groupStart..<groupEnd, with: sortedGroup)
            }

            groupStart = groupEnd
        }
    }
}

extension QueryCursor: Sequence, IteratorProtocol {
    public func next() -> QueryMatch? {
		hasAdvanced = true
        var match = TSQueryMatch(id: 0, pattern_index: 0, capture_count: 0, captures: nil)

        if ts_query_cursor_next_match(internalCursor, &match) == false {
            return nil
        }

        let captureBuffer = UnsafeBufferPointer<TSQueryCapture>(start: match.captures,
                                                                count: Int(match.capture_count))

        let patternIndex = Int(match.pattern_index)
        let predicates = activeQuery?.predicatesIfPresent(for: patternIndex) ?? []
        let patternMetadata = activeQuery?.materializationMetadata(for: patternIndex) ?? .empty

		let captures = captureBuffer.compactMap {
			let materialization = activeQuery?.captureMaterialization(
				for: Int($0.index),
				patternIndex: patternIndex
			) ?? .missing

			return QueryCapture(
				tsCapture: $0,
				internalTree: internalTree,
				materialization: materialization,
				patternIndex: patternIndex,
				depth: depth
			)
		}

        return QueryMatch(id: Int(match.id),
                          patternIndex: Int(match.pattern_index),
                          captures: captures,
                          predicates: predicates,
						  metadata: patternMetadata.matchMetadata)
    }
}
