import Foundation
import Testing
import SavedFiles

private struct Settings: Codable, Equatable, Sendable {
    var theme: String
    var followed: [String] = []
}

/// Each test gets a folder of its own, which goes away with the suite's instance.
@Suite final class SavedFileTests {
    private let folder: URL = FileManager.default.temporaryDirectory
        .appending(path: "saved-file-\(UUID().uuidString)", directoryHint: .isDirectory)
    private var url: URL { folder.appending(path: "App/state.json") }

    deinit { try? FileManager.default.removeItem(at: folder) }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path(percentEncoded: false)).sorted()
    }

    private func put(_ text: String, at place: URL? = nil) throws -> Void {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: place ?? url)
    }

    @Test func savesAndLoads() throws -> Void {
        let file: SavedFile<Settings> = SavedFile(url: url)
        #expect(try file.load() == .missing)
        try file.save(Settings(theme: "dark", followed: ["a/b", "Pokémon"]))
        #expect(try file.load() == .loaded(Settings(theme: "dark", followed: ["a/b", "Pokémon"])))
        #expect(try file.load().value?.theme == "dark")
        #expect(try names() == ["state.json"])
    }

    @Test func keepsTheValueBeforeTheLastChange() throws -> Void {
        let file: SavedFile<Settings> = SavedFile(url: url)
        for theme: String in ["one", "two", "three", "three"] { try file.save(Settings(theme: theme)) }
        #expect(try names() == ["state.backup.json", "state.json"])
        #expect(try SavedFile<Settings>(url: file.backupURL).load() == .loaded(Settings(theme: "two")))
    }

    @Test(arguments: ["", "{\"savedFileVersion\": 1, \"val", "\0\0\0\0", "{\"savedFileVersion\": 1, \"value\": {}}"])
    func fallsBackToTheBackupAndKeepsTheDamagedFile(damage: String) throws -> Void {
        let file: SavedFile<Settings> = SavedFile(url: url)
        try file.save(Settings(theme: "one"))
        try file.save(Settings(theme: "two"))
        try put(damage)
        guard case .restored(let value, damaged: let damaged) = try file.load() else {
            Issue.record("the backup was not used")
            return
        }
        #expect(value == Settings(theme: "one"))
        #expect(try Data(contentsOf: damaged) == Data(damage.utf8))
        // Loading again finds the same copy, and a save neither loses it nor replaces the good backup.
        #expect(try file.load() == .restored(value, damaged: damaged))
        try file.save(Settings(theme: "three"))
        #expect(try names() == [damaged.lastPathComponent, "state.backup.json", "state.json"].sorted())
        #expect(try SavedFile<Settings>(url: file.backupURL).load().value == value)
    }

    @Test func saysTheSamePlaceForADamagedFileEachTime() throws -> Void {
        // A listing spells the folder of such an address differently, as it does for the temporary folder of a Mac.
        try put("{")
        let relative: URL = URL(filePath: "App/state.json", relativeTo: folder)
        let file: SavedFile<Settings> = SavedFile(url: relative)
        let first: LoadedFile<Settings> = try file.load()
        guard case .unreadable(damaged: let damaged) = first else {
            Issue.record("a damaged file gave a value")
            return
        }
        #expect(try file.load() == first)
        #expect(try Data(contentsOf: damaged) == Data("{".utf8))
    }

    @Test func aDamagedFileSurvivesASaveThatNeverLoadedIt() throws -> Void {
        // The app that started fresh after a failed load, and then saved over everything the person had.
        try put("{\"followed\": [\"a\", \"b\"")
        let file: SavedFile<Settings> = SavedFile(url: url)
        try file.save(Settings(theme: "fresh"))
        #expect(try file.load() == .loaded(Settings(theme: "fresh")))
        let copy: String = try #require(try names().first { (name: String) -> Bool in name.hasPrefix("state.damaged-") })
        #expect(try String(contentsOf: url.deletingLastPathComponent().appending(path: copy), encoding: .utf8)
            == "{\"followed\": [\"a\", \"b\"")
    }

    @Test func saysWhenNothingCanBeRead() throws -> Void {
        try put("{")
        let file: SavedFile<Settings> = SavedFile(url: url)
        try put("}", at: file.backupURL)
        guard case .unreadable(damaged: let damaged) = try file.load() else {
            Issue.record("a damaged file and a damaged backup gave a value")
            return
        }
        #expect(try Data(contentsOf: damaged) == Data("{".utf8))
    }

    @Test func leavesAFileFromANewerVersionAlone() throws -> Void {
        try SavedFile<Settings>(url: url, version: 3).save(Settings(theme: "later"))
        let before: Data = try Data(contentsOf: url)
        let file: SavedFile<Settings> = SavedFile(url: url, version: 2)
        #expect(throws: NewerFileError(url: url, version: 3)) { try file.load() }
        #expect(throws: NewerFileError(url: url, version: 3)) { try file.save(Settings(theme: "older")) }
        #expect(try Data(contentsOf: url) == before)
        #expect(try names() == ["state.json"])
    }

    @Test func readsTheFileThatWasThereBeforeThisPackage() throws -> Void {
        try put(#"{"theme":"dark","followed":["x"]}"#)
        let file: SavedFile<Settings> = SavedFile(url: url)
        #expect(try file.load() == .loaded(Settings(theme: "dark", followed: ["x"])))
        try file.save(Settings(theme: "light"))
        // The backup is still the old file, byte for byte.
        #expect(try String(contentsOf: file.backupURL, encoding: .utf8) == #"{"theme":"dark","followed":["x"]}"#)
    }

    @Test func upgradesOlderFiles() throws -> Void {
        let current: SavedFile<Settings> = SavedFile(url: url, version: 3) { (older: OlderFile) throws -> Settings in
            switch older.version {
            case 0: Settings(theme: "from 0", followed: try older.decode([String].self))
            case 1: Settings(theme: try older.decode(String.self))
            default: try older.decode(Settings.self)
            }
        }
        try put(#"["a","b"]"#)
        #expect(try current.load() == .loaded(Settings(theme: "from 0", followed: ["a", "b"])))
        try FileManager.default.removeItem(at: url)
        try SavedFile<String>(url: url, version: 1).save("dark")
        #expect(try current.load() == .loaded(Settings(theme: "dark")))
        try current.save(Settings(theme: "new"))
        #expect(try SavedFile<Settings>(url: url, version: 3).load() == .loaded(Settings(theme: "new")))
        // The backup is of version 1 and can still be read when the file is damaged.
        try put("x")
        #expect(try current.load().value == Settings(theme: "dark"))
    }

    @Test func aFileThatCannotBeOpenedIsNotTakenForAMissingOne() throws -> Void {
        // A folder where the file should be cannot be read as a file by anyone, root included.
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let file: SavedFile<Settings> = SavedFile(url: url)
        #expect(throws: CocoaError.self) { try file.load() }
        #expect(throws: CocoaError.self) { try file.save(Settings(theme: "x")) }
    }

    @Test func aValueThatCannotBeWrittenChangesNothing() throws -> Void {
        let file: SavedFile<[Double]> = SavedFile(url: url)
        try file.save([1.5])
        #expect(throws: EncodingError.self) { try file.save([.nan]) }
        #expect(try file.load() == .loaded([1.5]))
        #expect(try names() == ["state.json"])
    }

    @Test func worksForANameWithoutAnExtension() throws -> Void {
        let plain: URL = folder.appending(path: "state")
        let file: SavedFile<Int> = SavedFile(url: plain)
        try file.save(1)
        try file.save(2)
        try Data("x".utf8).write(to: plain)
        guard case .restored(1, damaged: let damaged) = try file.load() else {
            Issue.record("the backup was not used")
            return
        }
        #expect(file.backupURL.lastPathComponent == "state.backup")
        #expect(damaged.lastPathComponent.hasPrefix("state.damaged-"))
        #expect(try Data(contentsOf: damaged) == Data("x".utf8))
    }

    @Test func aReaderNeverSeesHalfAFile() async throws -> Void {
        let file: SavedFile<[Int]> = SavedFile(url: url)
        let values: [[Int]] = [Array(repeating: 1, count: 20_000), Array(repeating: 2, count: 30_000)]
        let whole: [Data] = try values.map { (value: [Int]) throws -> Data in
            try file.save(value)
            return try Data(contentsOf: url)
        }
        let place: URL = url
        let reading: Task<(reads: Int, torn: Int), any Error> = Task { () throws -> (reads: Int, torn: Int) in
            var reads: Int = 0
            var torn: Int = 0
            while !Task.isCancelled {
                if !whole.contains(try Data(contentsOf: place)) { torn += 1 }
                reads += 1
            }
            return (reads, torn)
        }
        for turn: Int in 0..<30 { try file.save(values[turn % 2]) }
        reading.cancel()
        let (reads, torn): (Int, Int) = try await reading.value
        #expect(reads > 30)
        #expect(torn == 0)
        #expect(try names() == ["state.backup.json", "state.json"])
    }

    /// The path of a disk with room for less than 5 MB. The README says how to make one.
    private static let smallDisk: String? = ProcessInfo.processInfo.environment["SAVED_FILE_SMALL_DISK"]

    @Test(.enabled(if: smallDisk != nil, "SAVED_FILE_SMALL_DISK names no small disk"))
    func aFullDiskLeavesTheOldValue() throws -> Void {
        let disk: URL = URL(filePath: try #require(Self.smallDisk), directoryHint: .isDirectory)
        // A folder of its own, because macOS keeps files of the system at the top of a disk.
        let place: URL = disk.appending(path: "App", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: place) }
        let file: SavedFile<[Int]> = SavedFile(url: place.appending(path: "state.json"))
        try file.save([1])
        #expect(throws: CocoaError.self) { try file.save(Array(repeating: 123_456_789, count: 400_000)) }
        #expect(try file.load() == .loaded([1]))
        let left: [String] = try FileManager.default.contentsOfDirectory(atPath: place.path(percentEncoded: false)).sorted()
        #expect(left == ["state.backup.json", "state.json"])
    }
}
