import Foundation
import SQLite3
import CryptoKit

/// All database I/O, encoding and search run on a serial background executor.
/// Only row summaries are returned to the picker. Large items are read on demand.
actor ClipboardStore {
    private let file: URL
    private var connection: Connection?
    private var capacity: Int

    init(file: URL, capacity: Int) {
        self.file = file
        self.capacity = capacity
    }

    enum Failure: Error { case database, tooLarge }

    private func database() throws -> Connection {
        if let connection { return connection }
        let db = try Connection(file: file)
        connection = db
        return db
    }

    func setCapacity(_ bytes: Int) throws {
        capacity = bytes
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let db = try database()
        try db.transaction { try db.trim(to: bytes) }
    }

    @discardableResult
    func insert(_ clip: ClipPayload, from source: ClipSource, at date: Date) throws -> Bool {
        guard !clip.items.isEmpty, clip.items.allSatisfy({ !$0.isEmpty }) else { return false }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(clip)
        guard data.count < capacity else { return false }
        let info = clip.describe()
        let search = (source.name + "\n" + info.kind.title + "\n" + info.searchable).lowercased()
        guard data.count + search.utf8.count < capacity else { return false }
        let digest = Data(SHA256.hash(data: data))
        let db = try database()
        do {
            try db.transaction {
                try db.statement("""
                    INSERT OR REPLACE INTO clips(digest, app, name, copied, kind, title, searchable, payload)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    """) { stmt in
                    try stmt.blob(1, digest)
                    try stmt.text(2, source.bundle)
                    try stmt.text(3, source.name)
                    sqlite3_bind_double(stmt, 4, date.timeIntervalSince1970)
                    sqlite3_bind_int(stmt, 5, Int32(info.kind.rawValue))
                    try stmt.text(6, info.title)
                    try stmt.text(7, search)
                    try stmt.blob(8, data)
                    try stmt.done()
                }
                try db.trim(to: capacity, keeping: sqlite3_last_insert_rowid(db.handle))
            }
            return true
        } catch Failure.tooLarge {
            // Rollback also recovers the older rows if this single entry cannot fit.
            return false
        }
    }

    func rows(matching query: String = "") throws -> [ClipRow] {
        guard FileManager.default.fileExists(atPath: file.path) else { return [] }
        let db = try database()
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let filter = term.isEmpty ? "" : "WHERE instr(searchable, ?) > 0"
        return try db.statement("""
            SELECT id, app, name, copied, kind, title, length(payload) FROM clips \(filter) ORDER BY id DESC
            """) { stmt in
            if !term.isEmpty { try stmt.text(1, term) }
            var results = [ClipRow]()
            while try stmt.next() {
                if results.count % 100 == 0 { try Task.checkCancellation() }
                results.append(ClipRow(id: sqlite3_column_int64(stmt, 0),
                                       source: ClipSource(bundle: stmt.string(1), name: stmt.string(2)),
                                       copied: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
                                       kind: ClipKind(rawValue: Int(sqlite3_column_int(stmt, 4))) ?? .other,
                                       title: stmt.string(5), bytes: Int(sqlite3_column_int64(stmt, 6))))
            }
            return results
        }
    }

    func payload(_ id: Int64) throws -> ClipPayload? {
        try database().statement("SELECT payload FROM clips WHERE id = ?") { stmt in
            sqlite3_bind_int64(stmt, 1, id)
            guard try stmt.next(), let bytes = sqlite3_column_blob(stmt, 0) else { return nil }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 0)))
            return try PropertyListDecoder().decode(ClipPayload.self, from: data)
        }
    }

    func hasEntries() throws -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        return try database().statement("SELECT 1 FROM clips LIMIT 1") { try $0.next() }
    }

    func delete(_ id: Int64) throws {
        try database().statement("DELETE FROM clips WHERE id = ?") { stmt in
            sqlite3_bind_int64(stmt, 1, id)
            try stmt.done()
        }
    }

    func clear() throws {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        try database().run("DELETE FROM clips")
    }
}

private final class Connection {
    typealias Failure = ClipboardStore.Failure
    let handle: OpaquePointer
    private var pageSize = 4096

    init(file: URL) throws {
        let fm = FileManager.default
        var folder = file.deletingLastPathComponent()
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try? folder.setResourceValues(resources)
        var pointer: OpaquePointer?
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK,
              let pointer else {
            sqlite3_close(pointer)
            throw Failure.database
        }
        handle = pointer
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try run("""
            PRAGMA auto_vacuum=FULL;
            PRAGMA journal_mode=DELETE;
            PRAGMA secure_delete=ON;
            PRAGMA temp_store=MEMORY;
            PRAGMA cache_size=-512;
            CREATE TABLE IF NOT EXISTS clips (
                id INTEGER PRIMARY KEY AUTOINCREMENT, digest BLOB UNIQUE NOT NULL,
                app TEXT NOT NULL, name TEXT NOT NULL, copied REAL NOT NULL,
                kind INTEGER NOT NULL, title TEXT NOT NULL, searchable TEXT NOT NULL, payload BLOB NOT NULL
            );
            """)
        pageSize = try scalar("PRAGMA page_size")
    }

    deinit { sqlite3_close(handle) }

    func run(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Failure.database }
    }

    func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw Failure.database }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }

    private func scalar(_ sql: String) throws -> Int {
        try statement(sql) { stmt in
            guard try stmt.next() else { throw Failure.database }
            return Int(sqlite3_column_int64(stmt, 0))
        }
    }

    func transaction(_ work: () throws -> Void) throws {
        try run("BEGIN IMMEDIATE")
        do {
            try work()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    func trim(to bytes: Int, keeping newest: Int64? = nil) throws {
        // Count actual database pages, including the index and schema. FULL
        // auto-vacuum returns the free pages to the filesystem on commit.
        try run("DELETE FROM clips WHERE id < (SELECT id FROM clips ORDER BY id DESC LIMIT 1 OFFSET 4999)")
        let pages = try scalar("PRAGMA page_count")
        let allowed = bytes / pageSize
        while try pages - scalar("PRAGMA freelist_count") > allowed {
            let oldest = try scalar("SELECT coalesce(min(id), 0) FROM clips")
            guard oldest != 0, Int64(oldest) != newest else { throw Failure.tooLarge }
            try run("DELETE FROM clips WHERE id = \(oldest)")
        }
    }
}

private extension OpaquePointer {
    var transientCopy: sqlite3_destructor_type { unsafeBitCast(-1, to: sqlite3_destructor_type.self) }
    func text(_ column: Int32, _ value: String) throws {
        guard sqlite3_bind_text(self, column, value, Int32(value.utf8.count), transientCopy) == SQLITE_OK
        else { throw ClipboardStore.Failure.database }
    }
    func blob(_ column: Int32, _ value: Data) throws {
        let code = value.withUnsafeBytes { sqlite3_bind_blob(self, column, $0.baseAddress, Int32($0.count), transientCopy) }
        guard code == SQLITE_OK else { throw ClipboardStore.Failure.database }
    }
    func string(_ column: Int32) -> String {
        guard let text = sqlite3_column_text(self, column) else { return "" }
        return String(cString: text)
    }
    func next() throws -> Bool {
        let status = sqlite3_step(self)
        guard status == SQLITE_DONE || status == SQLITE_ROW else { throw ClipboardStore.Failure.database }
        return status == SQLITE_ROW
    }
    func done() throws {
        guard sqlite3_step(self) == SQLITE_DONE else { throw ClipboardStore.Failure.database }
    }
}
