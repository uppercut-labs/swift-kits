# sqlite-schema-ladder

Brings an app's own SQLite file up to the newest schema when the app opens it. The version is SQLite's `PRAGMA user_version`. All pending steps run in one transaction, so the file ends up at the newest version or exactly as it was. A file from a newer build, or from another app, is refused and not changed.

Version 1.2.0. MIT licence.

[`@uppercut-labs/sqlite-schema-ladder`](https://www.npmjs.com/package/@uppercut-labs/sqlite-schema-ladder) for TypeScript keeps the same rule and is tested against the same cases.

## Install

```swift
.package(url: "https://github.com/uppercut-labs/swift-kits.git", from: "1.2.0"),
// in the target:
.product(name: "SQLiteSchemaLadder", package: "swift-kits"),
```

It uses the system's SQLite and takes the connection as an `OpaquePointer`, so it works beside any wrapper that gives you one.

## Use

```swift
import SQLiteSchemaLadder

let ladder = SchemaLadder(
    steps: [
        .sql("create table notes (id integer primary key, title text not null)"),
        .sql("alter table notes add column body text not null default ''"),
    ],
    applicationID: 1_195_724_359
)
let climb = try climbSchema(of: handle, ladder: ladder) // from 0 to 2
```

To make a backup before a file changes, ask first with `inspectSchema(of:ladder:)`: it answers `fresh`, `current` or `behind` and changes nothing.

A `SchemaLadder` has:

| Field | What it is |
| --- | --- |
| `steps` | The changes in order. Each is SQL, or a function that gets the connection. A step's place is its version. Only add at the end: a released step is never edited, moved or taken out |
| `applicationID` | Optional. A number that marks the file as this app's, kept in `PRAGMA application_id` |
| `recognize` | Optional. A function for files from before this package. It is asked about a file that has tables and no mark, and answers the version its schema really is at, or `nil` when it is not this app's file |

| `SchemaError` | When | The file |
| --- | --- | --- |
| `.newer(found:known:)` | Its version is higher than the ladder | Not touched |
| `.notOurs(applicationID:)` | It has another app's mark, or tables that nothing accounts for | Not touched |
| `.stepFailed(version:message:)` | A step gave an error, or ended the transaction | As it was, unless the step itself committed |
| `.brokenReferences(table:)` | The steps left a table with more rows that point at nothing than it had | As it was |
| `.badLadder(_:)` | The ladder has no steps or a mark SQLite cannot keep | Not touched |
| `.sqlite(code:message:)` | SQLite could not read or lock the file | As it was |

## Rules it keeps

- The version is read again after the write lock is taken. When two processes open the same old file, one climbs and the other finds it done.
- Foreign keys are off while the steps run, because `drop table` would otherwise fail, or delete the rows that point at the table with `on delete cascade`. All references are checked before the commit, and the connection gets its setting back. A row that already pointed at nothing before the climb does not stop it and is not repaired. 1.1.0 refused such a file.
- A file with an `application_id` of its own is never taken over, whatever `recognize` answers.
- An app with no `applicationID` trusts any version above 0 that it knows. Set one in a new app.
- An app that adds an `applicationID` later needs `recognize` for its older files, or it will refuse them.

## Limits

- It cannot see that a released step was edited. Keep released steps as they are.
- It does not wait for a lock by itself. Set a busy timeout on the connection when two processes may open the file.
- Set `journal_mode` after climbing, so that a refused file keeps its own.
- It does not go down again. An older build refuses the file.
- A `delete` in a step does not cascade, because foreign keys are off. The step deletes the rows that point there itself.
- The connection must have no transaction open.
