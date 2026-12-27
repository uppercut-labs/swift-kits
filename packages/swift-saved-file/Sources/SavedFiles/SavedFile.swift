import Foundation

/// One `Codable` value, kept as JSON in one file.
///
/// - A write replaces the file whole or leaves it as it was.
/// - The value before the last change stays beside it as a backup. ``load()`` falls back to it.
/// - A file that cannot be read as the value is copied aside before anything replaces it.
/// - A file from a newer version of the app is never replaced.
///
/// It keeps no state of its own, so it can be made where it is needed. Reading and writing block, and take turns only
/// when the caller does: of two saves at the same moment one wins, and the file is whole either way.
public struct SavedFile<Value: Codable & Sendable>: Sendable {
    public let url: URL
    private let version: Int
    private let upgrade: @Sendable (OlderFile) throws -> Value

    /// - Parameters:
    ///   - url: Where the file is. Missing folders above it are made by the first save.
    ///   - version: The version of `Value`. Raise it when files that were saved before need `upgrade` to be read.
    ///   - upgrade: Makes a value from an older file. The default reads it as it is.
    public init(
        url: URL,
        version: Int = 1,
        upgrade: @escaping @Sendable (OlderFile) throws -> Value = { (older: OlderFile) throws -> Value in
            try older.decode(Value.self)
        }
    ) {
        precondition(version >= 1, "Versions start at 1. Version 0 is a file that this package did not write.")
        self.url = url
        self.version = version
        self.upgrade = upgrade
    }

    /// Where the value before the last change is: `state.backup.json` for `state.json`.
    public var backupURL: URL { sibling("backup") }

    /// Reads the value.
    ///
    /// Throws ``NewerFileError`` for a file from a newer version, and the system's error when the file is there but
    /// cannot be opened. Neither means that nothing was saved, so don't answer them with an empty value and a save.
    public func load() throws -> LoadedFile<Value> {
        guard let data: Data = try contents(of: url) else { return .missing }
        if let value: Value = try value(in: data) { return .loaded(value) }
        let damaged: URL = try setAside(data)
        if let backup: Data = try contents(of: backupURL), let value: Value = try value(in: backup) {
            return .restored(value, damaged: damaged)
        }
        return .unreadable(damaged: damaged)
    }

    /// Replaces the value. Saving the value that is there already writes nothing.
    ///
    /// Throws ``NewerFileError`` instead of replacing a file from a newer version. When it throws, the file is as it was.
    public func save(_ value: Value) throws -> Void {
        let encoder: JSONEncoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data: Data = try encoder.encode(Envelope<Value>(savedFileVersion: version, value: value))
        if let current: Data = try contents(of: url) {
            if current == data { return }
            if try self.value(in: current) == nil {
                _ = try setAside(current)
            } else {
                try current.write(to: backupURL, options: .atomic)
            }
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }

    /// The value in the bytes, or `nil` when they are damaged.
    private func value(in data: Data) throws -> Value? {
        let found: Int = (try? JSONDecoder().decode(Header.self, from: data))?.savedFileVersion ?? 0
        if found > version { throw NewerFileError(url: url, version: found) }
        if found == version { return try? JSONDecoder().decode(Envelope<Value>.self, from: data).value }
        return try? upgrade(OlderFile(version: found, data: data))
    }

    /// Copies damaged bytes to a file beside this one, once, and says where.
    private func setAside(_ data: Data) throws -> URL {
        let prefix: String = url.deletingPathExtension().lastPathComponent + ".damaged-"
        let folder: URL = url.deletingLastPathComponent()
        let beside: [URL] = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        let earlier: URL? = beside.first { (file: URL) -> Bool in
            file.lastPathComponent.hasPrefix(prefix) && (try? Data(contentsOf: file)) == data
        }
        // The same address every time: on Apple's systems a listing says /private/var for a folder given as /var.
        if let earlier: URL { return folder.appending(path: earlier.lastPathComponent) }
        let copy: URL = folder.appending(path: sibling("damaged-\(UUID().uuidString.prefix(8))").lastPathComponent)
        try data.write(to: copy, options: .atomic)
        return copy
    }

    private func sibling(_ mark: String) -> URL {
        let marked: URL = url.deletingPathExtension().appendingPathExtension(mark)
        return url.pathExtension.isEmpty ? marked : marked.appendingPathExtension(url.pathExtension)
    }

    private func contents(of file: URL) throws -> Data? {
        do {
            return try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }
}

/// What ``SavedFile/load()`` found.
public enum LoadedFile<Value: Sendable>: Sendable {
    /// Nothing was saved yet.
    case missing
    case loaded(Value)
    /// The file was damaged, and this is the backup: the value before the last change. The damaged file was copied.
    case restored(Value, damaged: URL)
    /// The file was damaged and there is no backup that can be read. The damaged file was copied.
    case unreadable(damaged: URL)

    /// The value, when there is one.
    public var value: Value? {
        switch self {
        case .loaded(let value), .restored(let value, damaged: _): value
        case .missing, .unreadable(damaged: _): nil
        }
    }
}

extension LoadedFile: Equatable where Value: Equatable {}

/// A file from before the current version, for the upgrade.
public struct OlderFile: Sendable {
    /// The version it was saved with. 0 is a file that this package did not write: the plain JSON of a value.
    public let version: Int
    fileprivate let data: Data

    /// Reads the saved value as the type it had then.
    public func decode<Old: Decodable>(_: Old.Type) throws -> Old {
        version == 0
            ? try JSONDecoder().decode(Old.self, from: data)
            : try JSONDecoder().decode(Envelope<Old>.self, from: data).value
    }
}

/// The file was saved by a newer version of the app, which this one cannot read and must not replace.
public struct NewerFileError: Error, Equatable {
    public let url: URL
    public let version: Int

    public init(url: URL, version: Int) {
        self.url = url
        self.version = version
    }
}

/// The file's own format. The long key keeps a value with a `version` of its own from being taken for it.
private struct Envelope<Value> {
    let savedFileVersion: Int
    let value: Value
}

extension Envelope: Encodable where Value: Encodable {}
extension Envelope: Decodable where Value: Decodable {}

private struct Header: Decodable {
    let savedFileVersion: Int
}
