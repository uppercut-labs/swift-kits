import SQLite3

/// One schema change. Its place in the ladder is its version: the first step makes version 1.
public enum SchemaStep: Sendable {
    case sql(String)
    /// For a change that SQL alone cannot make. It must not begin or commit.
    case code(@Sendable (OpaquePointer) throws -> Void)
}

public struct SchemaLadder: Sendable {
    /// Append only. A released step is never edited, moved or taken out.
    public let steps: [SchemaStep]
    /// Marks the file as this app's through `PRAGMA application_id`. Any positive number, the same for ever.
    public let applicationID: Int32?
    /// Asked about a file that has tables and nothing that says whose it is. Gets the connection and the
    /// `user_version`, and answers the version the schema really is at, which can be 0, or nil for another app's file.
    public let recognize: (@Sendable (OpaquePointer, Int) -> Int?)?

    public init(steps: [SchemaStep], applicationID: Int32? = nil, recognize: (@Sendable (OpaquePointer, Int) -> Int?)? = nil) {
        self.steps = steps
        self.applicationID = applicationID
        self.recognize = recognize
    }
}

/// Where a file stands.
public enum SchemaState: Equatable, Sendable {
    /// The file is empty.
    case fresh
    case current(version: Int)
    /// The file has steps to climb.
    case behind(version: Int)
}

/// The version a file was at, and the one it is at now.
public struct SchemaClimb: Equatable, Sendable {
    public let from: Int
    public let to: Int
}

public enum SchemaError: Error, Equatable {
    /// The ladder itself is wrong.
    case badLadder(String)
    /// The file belongs to a newer build. It was not changed.
    case newer(found: Int, known: Int)
    /// The file is another app's, or nothing shows that it is this one's. It was not changed.
    case notOurs(applicationID: Int)
    /// A step failed. The file is as it was.
    case stepFailed(version: Int, message: String)
    /// The steps left rows in this table that point at nothing. The file is as it was.
    case brokenReferences(table: String)
    /// SQLite could not read or lock the file.
    case sqlite(code: Int32, message: String)
}

private func execute(_ sql: String, on database: OpaquePointer) throws(SchemaError) -> Void {
    let code: Int32 = sqlite3_exec(database, sql, nil, nil, nil)
    guard code == SQLITE_OK else {
        throw .sqlite(code: sqlite3_extended_errcode(database), message: String(cString: sqlite3_errmsg(database)))
    }
}

/// The first column of the first row, or nil when there is no row.
private func firstText(_ sql: String, on database: OpaquePointer) throws(SchemaError) -> String? {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    var code: Int32 = sqlite3_prepare_v2(database, sql, -1, &statement, nil)
    if code == SQLITE_OK { code = sqlite3_step(statement) }
    switch code {
    case SQLITE_DONE:
        return nil
    case SQLITE_ROW:
        guard let text: UnsafePointer<UInt8> = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    default:
        throw .sqlite(code: sqlite3_extended_errcode(database), message: String(cString: sqlite3_errmsg(database)))
    }
}

private func readInteger(_ sql: String, on database: OpaquePointer) throws(SchemaError) -> Int {
    guard let text: String = try firstText(sql, on: database), let value: Int = Int(text) else {
        throw .sqlite(code: SQLITE_MISMATCH, message: "\(sql) gave no number")
    }
    return value
}

/// How many rows of each table point at a row that is not there.
private func brokenReferences(on database: OpaquePointer) throws(SchemaError) -> [String: Int] {
    var counts: [String: Int] = [:]
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    var code: Int32 = sqlite3_prepare_v2(database, "PRAGMA foreign_key_check", -1, &statement, nil)
    if code == SQLITE_OK { code = sqlite3_step(statement) }
    while code == SQLITE_ROW {
        if let table: UnsafePointer<UInt8> = sqlite3_column_text(statement, 0) { counts[String(cString: table), default: 0] += 1 }
        code = sqlite3_step(statement)
    }
    guard code == SQLITE_DONE else {
        throw .sqlite(code: sqlite3_extended_errcode(database), message: String(cString: sqlite3_errmsg(database)))
    }
    return counts
}

/// A row that was broken before the climb stays as it is: the steps did not do it, and a refusal would lock its owner
/// out for good.
private func refuseNewBrokenReferences(on database: OpaquePointer, before: [String: Int]) throws(SchemaError) -> Void {
    let after: [String: Int] = try brokenReferences(on: database)
    for (table, count): (String, Int) in after where count > before[table, default: 0] {
        throw .brokenReferences(table: table)
    }
}

/// Says where a file stands and changes nothing. Throws for a file from a newer build and for one that is not this
/// app's. Call it before `climbSchema` to make a backup when the answer is `behind`.
public func inspectSchema(of database: OpaquePointer, ladder: SchemaLadder) throws(SchemaError) -> SchemaState {
    let newest: Int = ladder.steps.count
    guard newest > 0 else { throw .badLadder("The ladder has no steps") }
    if let applicationID: Int32 = ladder.applicationID, applicationID <= 0 {
        throw .badLadder("applicationID must be more than 0")
    }
    let fileID: Int = try readInteger("PRAGMA application_id", on: database)
    let userVersion: Int = try readInteger("PRAGMA user_version", on: database)
    let isEmpty: Bool = try readInteger("SELECT count(*) FROM sqlite_master", on: database) == 0

    if fileID == 0, userVersion == 0, isEmpty { return .fresh }
    if fileID != 0, fileID != ladder.applicationID.map(Int.init) { throw .notOurs(applicationID: fileID) }
    let isMarked: Bool = fileID != 0 || (ladder.applicationID == nil && userVersion != 0)
    let recognized: Int? = isMarked ? userVersion : ladder.recognize?(database, userVersion)
    guard let version: Int = recognized, version >= 0 else { throw .notOurs(applicationID: fileID) }
    guard version <= newest else { throw .newer(found: version, known: newest) }
    return version == newest && isMarked ? .current(version: version) : .behind(version: version)
}

private func run(_ step: SchemaStep, version: Int, on database: OpaquePointer) throws(SchemaError) -> Void {
    do {
        switch step {
        case .sql(let sql): try execute(sql, on: database)
        case .code(let change): try change(database)
        }
    } catch SchemaError.sqlite(_, let message) {
        throw .stepFailed(version: version, message: message)
    } catch {
        throw .stepFailed(version: version, message: String(describing: error))
    }
    // SQLite is in autocommit mode only when no transaction is open.
    guard sqlite3_get_autocommit(database) == 0 else {
        throw .stepFailed(version: version, message: "The step ended the transaction. Leave BEGIN and COMMIT out of the steps")
    }
}

private func climbLocked(_ database: OpaquePointer, ladder: SchemaLadder) throws(SchemaError) -> SchemaClimb {
    let newest: Int = ladder.steps.count
    let start: Int
    // Looked at again under the lock, because another process may have climbed since.
    switch try inspectSchema(of: database, ladder: ladder) {
    case .current: return SchemaClimb(from: newest, to: newest)
    case .fresh: start = 0
    case .behind(let version): start = version
    }
    // A schema that cannot be checked yet may be what a step repairs, so an error here counts as nothing broken.
    let brokenBefore: [String: Int] = (try? brokenReferences(on: database)) ?? [:]
    for index: Int in start..<newest {
        try run(ladder.steps[index], version: index + 1, on: database)
    }
    try refuseNewBrokenReferences(on: database, before: brokenBefore)
    try execute("PRAGMA user_version = \(newest)", on: database)
    if let applicationID: Int32 = ladder.applicationID { try execute("PRAGMA application_id = \(applicationID)", on: database) }
    return SchemaClimb(from: start, to: newest)
}

/// Brings the file to the newest version, or leaves it exactly as it was and throws. Every step runs in one
/// transaction that holds the write lock. Foreign keys are not enforced while the steps run, which is what lets one
/// rebuild a table, and every reference is checked before the commit.
@discardableResult
public func climbSchema(of database: OpaquePointer, ladder: SchemaLadder) throws(SchemaError) -> SchemaClimb {
    let newest: Int = ladder.steps.count
    if case .current = try inspectSchema(of: database, ladder: ladder) { return SchemaClimb(from: newest, to: newest) }
    let hadForeignKeys: Bool = try readInteger("PRAGMA foreign_keys", on: database) == 1
    try execute("PRAGMA foreign_keys = OFF", on: database)
    defer { if hadForeignKeys { sqlite3_exec(database, "PRAGMA foreign_keys = ON", nil, nil, nil) } }
    try execute("BEGIN IMMEDIATE", on: database)
    do {
        let climb: SchemaClimb = try climbLocked(database, ladder: ladder)
        try execute("COMMIT", on: database)
        return climb
    } catch {
        // SQLite may have rolled back by itself, and then there is nothing left to undo.
        if sqlite3_get_autocommit(database) == 0 { sqlite3_exec(database, "ROLLBACK", nil, nil, nil) }
        throw error
    }
}
