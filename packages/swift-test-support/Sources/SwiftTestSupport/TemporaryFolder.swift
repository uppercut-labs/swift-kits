import Foundation

/// Makes an empty folder for `body` and deletes it with everything in it afterwards, also when `body` throws.
public func withTemporaryFolder<Value>(
    isolation: isolated (any Actor)? = #isolation,
    _ body: (URL) async throws -> Value
) async throws -> Value {
    let folder: URL = try newFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    return try await body(folder)
}

/// Makes an empty folder for `body` and deletes it with everything in it afterwards, also when `body` throws.
public func withTemporaryFolder<Value>(_ body: (URL) throws -> Value) throws -> Value {
    let folder: URL = try newFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    return try body(folder)
}

private func newFolder() throws -> URL {
    let folder: URL = FileManager.default.temporaryDirectory
        .appending(path: "test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    return folder
}
