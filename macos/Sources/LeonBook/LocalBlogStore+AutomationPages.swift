import CryptoKit
import Foundation
import LeonBookTodoModule

extension LocalBlogStore {
    struct PageCursor {
        let snapshot: String
        let total: Int
        let nextOffset: Int
        let timestamp: String
        let id: String
    }

    func collectionVersion(_ table: String) throws -> String {
        guard let version = try db().text("SELECT token FROM collection_versions WHERE name = ?", values: [.text(table)]) else {
            throw NativeStoreError.fileSystem("SQLite: missing collection version")
        }
        return version
    }

    func automationPage(_ method: String, _ params: AutomationParameters) throws -> AutomationValue {
        let offset = try params.integer("offset", default: 0)
        let limit = try params.integer("limit", default: 100)
        let expected: String? = try params.optional("snapshot")
        guard offset >= 0, (1...1000).contains(limit) else {
            throw AutomationFailure("invalid_params", "offset must be >= 0 and limit must be 1...1000")
        }
        try prepare()
        let database = try db()
        let visibility = contentVisibility()
        // Version, count and page must be from the same SQLite read snapshot.
        func read<T: Encodable>(_ table: String, select: String, filter: String,
                                date: String, key: String, ascendingID: Bool = false,
                                decode: (SQLiteRow) throws -> T, position: (T) -> (String, String)) throws -> AutomationValue {
            let scope = table + ":" + filter
            // Keep the existing opaque snapshot shape without hashing all records.
            let token = try collectionVersion(table) + ":" + scope
            let snapshot = SHA256.hash(data: Data(token.utf8)).map { String(format: "%02x", $0) }.joined()
            guard expected == nil || expected == "" || expected == snapshot else {
                throw AutomationFailure("snapshot_changed", "The collection changed while reading pages.")
            }
            let cursor = automationCursors[scope].flatMap { $0.snapshot == snapshot ? $0 : nil }
            let predicate = " WHERE deleted_at IS NULL AND " + filter
            let total = try cursor?.total ?? database.integer("SELECT count(*) FROM " + table + predicate) ?? 0
            var sql = select + predicate
            var values: [SQLiteValue] = []
            // A random offset or a restarted service still supports legacy callers.
            let seek = cursor?.nextOffset == offset && offset > 0
            if seek, let cursor {
                if ascendingID {
                    sql += " AND (\(date) <= ? AND (\(date) < ? OR \(key) > ?))"
                    values = [.text(cursor.timestamp), .text(cursor.timestamp), .text(cursor.id)]
                } else {
                    sql += " AND (\(date), \(key)) < (?, ?)"
                    values = [.text(cursor.timestamp), .text(cursor.id)]
                }
            }
            sql += " ORDER BY \(date) DESC, \(key) \(ascendingID ? "ASC" : "DESC") LIMIT ? OFFSET ?"
            values += [.integer(limit), .integer(seek ? 0 : offset)]
            var items: [T] = []
            try database.query(sql, values: values) { items.append(try decode($0)) }
            if let last = items.last {
                let (timestamp, id) = position(last)
                automationCursors[scope] = PageCursor(snapshot: snapshot, total: total, nextOffset: offset + items.count,
                                                       timestamp: timestamp, id: id)
            }
            var result: [String: AutomationValue] = [
                "items": try .encoded(items), "total": .number(Double(total)), "offset": .number(Double(offset)),
                "hasMore": .bool(offset < total && items.count < total - offset)
            ]
            if expected != nil { result["snapshot"] = .string(snapshot) }
            return .object(result)
        }

        try database.execute("BEGIN DEFERRED")
        do {
            let result: AutomationValue
            switch method {
            case "articles.list":
                let drafts = try params.flag("includeDrafts", default: true)
                result = try read("articles", select: articleSummarySelect,
                                  filter: visibility + (drafts ? "" : " AND status = 'published'"),
                                  date: "updated_at", key: "slug", decode: decodeArticleSummary) { ($0.updatedAt, $0.slug) }
            case "moments.list":
                result = try read("moments", select: momentSelect, filter: visibility,
                                  date: "created_at", key: "id", decode: decodeMoment) { ($0.createdAt, $0.id) }
            case "todos.list":
                result = try read("todos", select: todoSelect, filter: "1", date: "created_at", key: "id",
                                  ascendingID: true, decode: decodeTodo) { ($0.createdAt, $0.id) }
            default: throw AutomationFailure("method_not_found", "Unsupported collection")
            }
            try database.execute("COMMIT")
            return result
        } catch {
            try? database.execute("ROLLBACK")
            throw error
        }
    }
}
