# swift-saved-file

Keeps one `Codable` value in one JSON file. A save replaces the file whole or leaves it as it was, the value before the last change stays as a backup, and a damaged file is copied aside before anything replaces it.

Version 1.2.0. MIT licence.

It is for an app's own state: a playlist, followed items, a history.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.2.0"),
// in the target:
.product(name: "SavedFiles", package: "swift-kits"),
```

The module is `SavedFiles`. It uses Foundation only.

## Use

```swift
import Foundation
import SavedFiles

struct Library: Codable, Sendable {
    var followed: [String] = []
}

let file: SavedFile<Library> = SavedFile(url: .applicationSupportDirectory.appending(path: "Player/library.json"))

switch try file.load() {
case .missing: library = Library()
case .loaded(let saved): library = saved
case .restored(let earlier, damaged: let copy): library = earlier; tell("Your last change was lost. \(copy.lastPathComponent) has it.")
case .unreadable(damaged: let copy): library = Library(); tell("Your library could not be read. It is kept in \(copy.lastPathComponent).")
}

library.followed.append("Song")
try file.save(library)
```

`library.json` then holds:

```json
{
  "savedFileVersion" : 1,
  "value" : {
    "followed" : [
      "Song"
    ]
  }
}
```

| Name | What it does |
| --- | --- |
| `SavedFile(url:version:upgrade:)` | The file. The version starts at 1 |
| `load()` | Gives `missing`, `loaded`, `restored` or `unreadable`. `.value` is the value of any of them, or `nil` |
| `save(value)` | Replaces the file. Writes nothing when the value is there already |
| `backupURL` | `library.backup.json`, the value before the last change |
| `NewerFileError` | Thrown by both for a file from a newer version of the app |

### When the value changes shape

Raise the version and read the older files:

```swift
let file: SavedFile<Library> = SavedFile(url: url, version: 2) { (older: OlderFile) throws -> Library in
    switch older.version {
    case 0, 1: Library(followed: try older.decode([String].self))
    default: try older.decode(Library.self)
    }
}
```

Version 0 is a file that this package did not write. An app that saved the plain JSON of its value until now can point at the same file: it is read as version 0, and the first save changes its format.

## Rules it keeps

- `save` looks at what is there before it replaces it. A damaged file is copied to `library.damaged-<id>.json` first, even when the app never loaded it. The same damage is copied once.
- A damaged file never replaces a good backup.
- A file from a newer version is not replaced. `load` and `save` throw.
- A file that is there but can't be opened is an error, not a missing file.
- A value that can't be written as JSON, or a full disk, leaves the old file.

## Limits

- Reading and writing block, and each save reads the old file first. For a large value, call it away from the main actor.
- It is no lock. Of two processes that load, change and save, the last one wins.
- A damaged copy stays until someone deletes it.
- On an Apple TV an app can write only to its caches folder, so use `.cachesDirectory` there. The system can empty it, and the file is then `missing`: keep what must last in iCloud too. The simulator doesn't show this, it lets an app write anywhere.
- A save takes away the mark that keeps a file out of the iCloud backup. Put `isExcludedFromBackup` on a folder of its own instead, which also covers the backup and the damaged copies.
- A symbolic link is replaced by a file. The permissions can go back to the usual ones, so keep secrets in the Keychain.
- An older build of the app that reads the plain JSON itself can't read the new format.
- A deleted file counts as `missing`, even when a backup is there.

## Tests

`swift test` in this folder. One test fills a small disk and is skipped without one. This makes a disk image for it and takes it away again:

```sh
image="$(mktemp -d)/small.dmg"
hdiutil create -size 4m -fs HFS+ -volname SavedFileSmall "$image"
hdiutil attach -nobrowse "$image"
SAVED_FILE_SMALL_DISK=/Volumes/SavedFileSmall swift test
hdiutil detach /Volumes/SavedFileSmall
```
