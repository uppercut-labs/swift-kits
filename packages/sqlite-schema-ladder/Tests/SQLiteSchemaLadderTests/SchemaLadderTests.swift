import Foundation
import Testing
import SQLite3
@testable import SQLiteSchemaLadder

enum CheckValue: Decodable, Equatable {
    case text(String)
    case integer(Int)

    init(from decoder: any Decoder) throws {
        let container: any SingleValueDecodingContainer = try decoder.singleValueContainer()
        if let integer: Int = try? container.decode(Int.self) {
            self = .integer(integer)
        } else {
            self = .text(try container.decode(String.self))
        }
    }

    /// As SQLite writes it when it is read as text.
    var asText: String {
        switch self {
        case .text(let text): text
        case .integer(let integer): String(integer)
        }
    }
}

struct Check: Decodable {
    let sql: String
    let `is`: CheckValue
}

struct LadderCase: Decodable {
    let applicationId: Int32?
    let steps: [String]
}

struct StateCase: Decodable {
    let kind: String
    let version: Int
}

struct ClimbCase: Decodable {
    let from: Int
    let to: Int
}

struct AfterCase: Decodable {
    let userVersion: Int
    let applicationId: Int
    let rows: [Check]
}

struct Case: Decodable, CustomTestStringConvertible, Sendable {
    enum Recognize: Sendable {
        case notAsked
        case answers(Int?)
    }

    enum CodingKeys: String, CodingKey {
        case name, ladder, steps, file, recognize, inspect, climb, after, error
    }

    let name: String
    let ladder: String?
    let steps: [String]?
    let file: String
    let recognize: Recognize
    let inspect: StateCase?
    let climb: ClimbCase?
    let after: AfterCase?
    let error: String?

    init(from decoder: any Decoder) throws {
        let container: KeyedDecodingContainer<CodingKeys> = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decode(String.self, forKey: .name)
        ladder = try container.decodeIfPresent(String.self, forKey: .ladder)
        steps = try container.decodeIfPresent([String].self, forKey: .steps)
        file = try container.decode(String.self, forKey: .file)
        // A null is an answer here, and a missing key is no function at all.
        recognize = container.contains(.recognize) ? .answers(try container.decodeIfPresent(Int.self, forKey: .recognize)) : .notAsked
        inspect = try container.decodeIfPresent(StateCase.self, forKey: .inspect)
        climb = try container.decodeIfPresent(ClimbCase.self, forKey: .climb)
        after = try container.decodeIfPresent(AfterCase.self, forKey: .after)
        error = try container.decodeIfPresent(String.self, forKey: .error)
    }

    var testDescription: String { name }
}

struct CaseFile: Decodable {
    let ladders: [String: LadderCase]
    let cases: [Case]

    static func read() throws -> CaseFile {
        let tests: URL = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        return try JSONDecoder().decode(CaseFile.self, from: Data(contentsOf: tests.appending(path: "cases/ladder.json")))
    }

    func ladder(for given: Case) -> SchemaLadder {
        let named: LadderCase? = given.ladder.flatMap { (name: String) -> LadderCase? in ladders[name] }
        let steps: [SchemaStep] = (given.steps ?? named?.steps ?? []).map(SchemaStep.sql)
        guard case .answers(let answer) = given.recognize else { return SchemaLadder(steps: steps, applicationID: named?.applicationId) }
        return SchemaLadder(steps: steps, applicationID: named?.applicationId) { (_: OpaquePointer, _: Int) -> Int? in answer }
    }
}

/// A connection that closes with its owner.
final class TestDatabase {
    let handle: OpaquePointer

    init(_ sql: String = "", path: String = ":memory:") throws {
        var opened: OpaquePointer?
        try #require(sqlite3_open(path, &opened) == SQLITE_OK)
        handle = try #require(opened)
        sqlite3_busy_timeout(handle, 20_000)
        try #require(sqlite3_exec(handle, "PRAGMA foreign_keys = ON; \(sql)", nil, nil, nil) == SQLITE_OK)
    }

    deinit { sqlite3_close_v2(handle) }

    // A handle alone does not keep its owner, so these hold on to it until the call is over.
    func climb(_ ladder: SchemaLadder) throws -> SchemaClimb {
        try withExtendedLifetime(self) { () throws -> SchemaClimb in try climbSchema(of: handle, ladder: ladder) }
    }

    func inspect(_ ladder: SchemaLadder) throws -> SchemaState {
        try withExtendedLifetime(self) { () throws -> SchemaState in try inspectSchema(of: handle, ladder: ladder) }
    }

    func rows(_ sql: String) throws -> [[String?]] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        try #require(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, "\(sql)")
        var rows: [[String?]] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            rows.append((0..<sqlite3_column_count(statement)).map { (column: Int32) -> String? in
                sqlite3_column_text(statement, column).map { (text: UnsafePointer<UInt8>) -> String in String(cString: text) }
            })
        }
        return rows
    }

    /// Everything a refused climb has to leave alone.
    func contents() throws -> [[[String?]]] {
        let tables: [String] = try rows("SELECT name FROM sqlite_master WHERE type = 'table' ORDER BY 1").compactMap { (row: [String?]) -> String? in row[0] }
        let marks: [String] = ["PRAGMA user_version", "PRAGMA application_id", "PRAGMA foreign_keys", "SELECT type, name, sql FROM sqlite_master ORDER BY 1, 2"]
        return try (marks + tables.map { (table: String) -> String in "SELECT * FROM \(table)" }).map(rows)
    }
}

func code(of error: SchemaError) -> String {
    switch error {
    case .badLadder: "bad-ladder"
    case .newer: "newer"
    case .notOurs: "not-ours"
    case .stepFailed: "step-failed"
    case .brokenReferences: "broken-references"
    case .sqlite: "sqlite"
    }
}

func state(_ given: StateCase) throws -> SchemaState {
    switch given.kind {
    case "fresh": .fresh
    case "current": .current(version: given.version)
    default: .behind(version: given.version)
    }
}

@Test func thereAreCases() throws -> Void {
    #expect(try CaseFile.read().cases.count > 15)
}

@Test(arguments: try CaseFile.read().cases)
func sharedCase(given: Case) throws -> Void {
    let ladder: SchemaLadder = try CaseFile.read().ladder(for: given)
    let database: TestDatabase = try TestDatabase(given.file)
    let before: [[[String?]]] = try database.contents()

    if let expected: String = given.error {
        let error: SchemaError? = #expect(throws: SchemaError.self) { try database.climb(ladder) }
        #expect(error.map(code) == expected)
        #expect(try database.contents() == before)
        return
    }
    let newest: Int = ladder.steps.count
    let climb: ClimbCase = try #require(given.climb)
    let after: AfterCase = try #require(given.after)
    #expect(try database.inspect(ladder) == state(#require(given.inspect)))
    #expect(try database.contents() == before)
    #expect(try database.climb(ladder) == SchemaClimb(from: climb.from, to: climb.to))
    #expect(try database.rows("PRAGMA user_version") == [[String(after.userVersion)]])
    #expect(try database.rows("PRAGMA application_id") == [[String(after.applicationId)]])
    #expect(try database.rows("PRAGMA foreign_keys") == [["1"]])
    for check: Check in after.rows { #expect(try database.rows(check.sql) == [[check.is.asText]]) }
    #expect(try database.climb(ladder) == SchemaClimb(from: newest, to: newest))
}

@Test func everyOlderVersionEndsAtOneSchema() throws -> Void {
    let schema: String = "SELECT type, name, sql FROM sqlite_master ORDER BY 1, 2"
    for (_, given): (String, LadderCase) in try CaseFile.read().ladders {
        let steps: [SchemaStep] = given.steps.map(SchemaStep.sql)
        let ladder: SchemaLadder = SchemaLadder(steps: steps, applicationID: given.applicationId)
        let fresh: TestDatabase = try TestDatabase()
        _ = try fresh.climb(ladder)
        for version: Int in 1...steps.count {
            let older: TestDatabase = try TestDatabase()
            _ = try older.climb(SchemaLadder(steps: Array(steps.prefix(version)), applicationID: given.applicationId))
            #expect(try older.climb(ladder) == SchemaClimb(from: version, to: steps.count))
            #expect(try older.rows(schema) == fresh.rows(schema))
        }
    }
}

@Test func oneOfTwoConnectionsClimbs() async throws -> Void {
    let path: String = FileManager.default.temporaryDirectory.appending(path: "ladder-\(UUID().uuidString).sqlite").path()
    defer { try? FileManager.default.removeItem(atPath: path) }
    _ = try TestDatabase("CREATE TABLE notes (id INTEGER PRIMARY KEY); PRAGMA user_version = 1;", path: path)
    let ladder: SchemaLadder = SchemaLadder(steps: [
        .sql("CREATE TABLE notes (id INTEGER PRIMARY KEY)"),
        .code { (database: OpaquePointer) throws -> Void in
            // Long enough for the other connection to have seen the old version and to wait for the lock.
            Thread.sleep(forTimeInterval: 0.3)
            sqlite3_exec(database, "INSERT INTO notes DEFAULT VALUES", nil, nil, nil)
        },
    ])
    let climbs: [SchemaClimb] = try await withThrowingTaskGroup(of: SchemaClimb.self) { (group: inout ThrowingTaskGroup<SchemaClimb, any Error>) -> [SchemaClimb] in
        for _: Int in 0..<2 {
            group.addTask { () throws -> SchemaClimb in try TestDatabase(path: path).climb(ladder) }
        }
        return try await group.reduce(into: []) { (all: inout [SchemaClimb], climb: SchemaClimb) -> Void in all.append(climb) }
    }
    #expect(climbs.map(\.from).sorted() == [1, 2])
    #expect(try TestDatabase(path: path).rows("SELECT count(*) FROM notes") == [["1"]])
}

struct Unreadable: Error {}

@Test func aStepMayNotThrowOrCommit() throws -> Void {
    let database: TestDatabase = try TestDatabase()
    let throwing: SchemaLadder = SchemaLadder(steps: [.sql("CREATE TABLE a (id INTEGER)"), .code { (_: OpaquePointer) throws -> Void in throw Unreadable() }])
    #expect(throws: SchemaError.stepFailed(version: 2, message: "Unreadable()")) { try database.climb(throwing) }
    #expect(try database.inspect(throwing) == .fresh)
    #expect(throws: SchemaError.self) { try database.climb(SchemaLadder(steps: [.sql("CREATE TABLE a (id INTEGER); COMMIT;")])) }
    #expect(throws: SchemaError.badLadder("applicationID must be more than 0")) {
        try database.climb(SchemaLadder(steps: [.sql("SELECT 1")], applicationID: 0))
    }
}
