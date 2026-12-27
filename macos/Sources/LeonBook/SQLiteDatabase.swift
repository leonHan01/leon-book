import CSQLite
import Darwin
import Foundation

enum SQLiteValue {
    case integer(Int)
    case text(String)
    case null
}

struct SQLiteRow {
    private let statement: OpaquePointer

    fileprivate init(statement: OpaquePointer) {
        self.statement = statement
    }

    func text(at index: Int32) -> String? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL,
              let pointer = sqlite3_column_text(statement, index) else {
            return nil
        }
        let length = Int(sqlite3_column_bytes(statement, index))
        let bytes = UnsafeBufferPointer(start: pointer, count: length)
        return String(decoding: bytes, as: UTF8.self)
    }

    func byteCount(at index: Int32) -> Int {
        Int(sqlite3_column_bytes(statement, index))
    }

    func integer(at index: Int32) -> Int? {
        guard sqlite3_column_type(statement, index) != SQLITE_NULL else { return nil }
        return Int(sqlite3_column_int64(statement, index))
    }
}

final class SQLiteDatabase {
    private var handle: OpaquePointer?
    private var statementCache: [String: OpaquePointer] = [:]
    private var statementLRU: [String] = []
    private let maximumCachedStatementCount = 96
    private var cancellableQueryDepth = 0

    init(url: URL) throws {
        var openedHandle: OpaquePointer?
        // Both owning stores are actors, so a connection is never used
        // concurrently. Avoid SQLite's redundant per-connection mutex here.
        let flags = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_NOMUTEX
        let result = sqlite3_open_v2(url.path, &openedHandle, flags, nil)
        guard result == SQLITE_OK, let openedHandle else {
            let message = openedHandle.map { String(cString: sqlite3_errmsg($0)) } ?? "无法打开数据库"
            if let openedHandle { sqlite3_close(openedHandle) }
            throw NativeStoreError.fileSystem("SQLite：\(message)")
        }
        handle = openedHandle
        sqlite3_busy_timeout(openedHandle, 5_000)
        do {
            let prefersDurable = Self.prefersDurableJournal(for: url)
            let journalMode = prefersDurable ? "DELETE" : "WAL"
            try execute("PRAGMA journal_mode = \(journalMode)")
            if !prefersDurable {
                try execute("PRAGMA synchronous = NORMAL")
                try execute("PRAGMA mmap_size = 134217728")
            }
            try execute("PRAGMA temp_store = MEMORY")
            try execute("PRAGMA cache_size = -32768")
            try execute("PRAGMA foreign_keys = ON")
        } catch {
            sqlite3_close_v2(openedHandle)
            handle = nil
            throw error
        }
    }

    deinit {
        close()
    }

    var totalChanges: Int {
        guard let handle else { return 0 }
        return Int(sqlite3_total_changes(handle))
    }

    func close() {
        guard let handle else { return }
        for statement in statementCache.values { sqlite3_finalize(statement) }
        statementCache.removeAll(keepingCapacity: false)
        statementLRU.removeAll(keepingCapacity: false)
        _ = sqlite3_exec(handle, "PRAGMA wal_checkpoint(TRUNCATE)", nil, nil, nil)
        sqlite3_close_v2(handle)
        self.handle = nil
    }

    private static func prefersDurableJournal(for url: URL) -> Bool {
        let volumeURL = url.deletingLastPathComponent()
        let values = try? volumeURL.resourceValues(forKeys: [
            .volumeIsLocalKey,
            .volumeIsEjectableKey,
            .volumeIsRemovableKey,
        ])
        if values?.volumeIsEjectable == true || values?.volumeIsRemovable == true {
            return true
        }
        if values?.volumeIsLocal == false {
            return true
        }
        return false
    }

    func execute(_ sql: String, values: [SQLiteValue] = []) throws {
        if values.isEmpty {
            guard let handle else { throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：数据库连接已关闭")) }
            var errorMessage: UnsafeMutablePointer<CChar>?
            let result = sqlite3_exec(handle, sql, nil, nil, &errorMessage)
            guard result == SQLITE_OK else {
                let message = errorMessage.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(handle))
                if let errorMessage { sqlite3_free(errorMessage) }
                throw NativeStoreError.fileSystem("SQLite：\(message)")
            }
            if let errorMessage { sqlite3_free(errorMessage) }
            return
        }

        let statement = try takeStatement(sql)
        defer { returnStatement(statement, for: sql) }
        try bind(values, to: statement)
        let result = sqlite3_step(statement)
        guard result == SQLITE_DONE else { throw databaseError() }
    }

    func query(_ sql: String, values: [SQLiteValue] = [], checkingCancellation: Bool = false, row: (SQLiteRow) throws -> Void) throws {
        if checkingCancellation { try Task.checkCancellation() }
        let statement = try takeStatement(sql)
        defer { returnStatement(statement, for: sql) }
        try bind(values, to: statement)

        if checkingCancellation {
            guard sqlite3_stmt_readonly(statement) != 0 else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：只有只读查询支持取消"))
            }
            // The owning actor runs this synchronous query without suspension.
            // SQLite calls back on the same task, including inside a long step
            // that sorts/ranks results before returning its first row.
            if cancellableQueryDepth == 0 {
                sqlite3_progress_handler(handle, 1_000, { _ in Task.isCancelled ? 1 : 0 }, nil)
            }
            cancellableQueryDepth += 1
        }
        defer {
            if checkingCancellation {
                cancellableQueryDepth -= 1
                if cancellableQueryDepth == 0 { sqlite3_progress_handler(handle, 0, nil, nil) }
            }
        }
        while true {
            if checkingCancellation { try Task.checkCancellation() }
            let result = sqlite3_step(statement)
            if checkingCancellation { try Task.checkCancellation() }
            switch result {
            case SQLITE_ROW:
                try row(SQLiteRow(statement: statement))
            case SQLITE_DONE:
                return
            default:
                throw databaseError()
            }
        }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func integer(_ sql: String, values: [SQLiteValue] = []) throws -> Int? {
        var result: Int?
        try query(sql, values: values) { row in
            result = row.integer(at: 0)
        }
        return result
    }

    func text(_ sql: String, values: [SQLiteValue] = []) throws -> String? {
        var result: String?
        try query(sql, values: values) { row in
            result = row.text(at: 0)
        }
        return result
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        guard let handle else { throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：数据库连接已关闭")) }
        var statement: OpaquePointer?
        let result = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
        guard result == SQLITE_OK, let statement else { throw databaseError() }
        return statement
    }

    private func takeStatement(_ sql: String) throws -> OpaquePointer {
        if let statement = statementCache.removeValue(forKey: sql) {
            statementLRU.removeAll { $0 == sql }
            return statement
        }
        return try prepare(sql)
    }

    private func returnStatement(_ statement: OpaquePointer, for sql: String) {
        guard handle != nil,
              sqlite3_reset(statement) == SQLITE_OK,
              sqlite3_clear_bindings(statement) == SQLITE_OK else {
            sqlite3_finalize(statement)
            return
        }
        if let replaced = statementCache.updateValue(statement, forKey: sql) {
            sqlite3_finalize(replaced)
            statementLRU.removeAll { $0 == sql }
        }
        statementLRU.append(sql)
        while statementLRU.count > maximumCachedStatementCount {
            let evictedSQL = statementLRU.removeFirst()
            if let evicted = statementCache.removeValue(forKey: evictedSQL) {
                sqlite3_finalize(evicted)
            }
        }
    }

    private func bind(_ values: [SQLiteValue], to statement: OpaquePointer) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let result: Int32
            switch value {
            case .integer(let number):
                result = sqlite3_bind_int64(statement, index, sqlite3_int64(number))
            case .text(let string):
                result = string.withCString { pointer in
                    sqlite3_bind_text(statement, index, pointer, -1, SQLITE_TRANSIENT)
                }
            case .null:
                result = sqlite3_bind_null(statement, index)
            }
            guard result == SQLITE_OK else { throw databaseError() }
        }
    }

    private func databaseError() -> NativeStoreError {
        let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "未知数据库错误"
        return .fileSystem("SQLite：\(message)")
    }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class ExclusiveDirectoryLock {
    private final class Lease {
        let handle: FileHandle

        init(handle: FileHandle) {
            self.handle = handle
        }

        func close() {
            flock(handle.fileDescriptor, LOCK_UN)
            try? handle.close()
        }
    }

    private struct RegisteredLease {
        let lease: Lease
        var referenceCount: Int
    }

    private static let registryLock = NSLock()
    private static var processLeases: [String: RegisteredLease] = [:]

    private let lockPath: String
    private let lease: Lease

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Resolve the existing directory before appending the lock filename.
        // Standardizing a missing file can yield a different path after creation.
        let url = directory.resolvingSymlinksInPath().standardizedFileURL.appendingPathComponent(".leon-book.lock")
        let lockPath = url.path

        Self.registryLock.lock()
        if var registered = Self.processLeases[lockPath] {
            registered.referenceCount += 1
            Self.processLeases[lockPath] = registered
            Self.registryLock.unlock()
            self.lockPath = lockPath
            lease = registered.lease
            return
        }

        if !FileManager.default.fileExists(atPath: url.path) {
            FileManager.default.createFile(atPath: url.path, contents: Data())
        }
        let handle: FileHandle
        do {
            handle = try FileHandle(forWritingTo: url)
        } catch {
            Self.registryLock.unlock()
            throw error
        }
        if flock(handle.fileDescriptor, LOCK_EX | LOCK_NB) != 0 {
            try? handle.close()
            Self.registryLock.unlock()
            throw NativeStoreError.fileSystem(NativeLocalization.text("leon-book 已在其他窗口中打开同一资料库。"))
        }
        let lease = Lease(handle: handle)
        Self.processLeases[lockPath] = RegisteredLease(lease: lease, referenceCount: 1)
        Self.registryLock.unlock()
        self.lockPath = lockPath
        self.lease = lease
    }

    deinit {
        Self.registryLock.lock()
        guard var registered = Self.processLeases[lockPath], registered.lease === lease else {
            Self.registryLock.unlock()
            return
        }
        registered.referenceCount -= 1
        if registered.referenceCount == 0 {
            Self.processLeases.removeValue(forKey: lockPath)
            Self.registryLock.unlock()
            lease.close()
        } else {
            Self.processLeases[lockPath] = registered
            Self.registryLock.unlock()
        }
    }
}
