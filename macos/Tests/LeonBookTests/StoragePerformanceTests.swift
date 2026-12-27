import Foundation
@testable import LeonBook

private struct StorageCheckFailure: Error {
    let message: String
}

private actor ChangeLog {
    private(set) var changes: [AutomationChange] = []
    func append(_ change: AutomationChange) { changes.append(change) }
}

struct StoragePerformanceTests {
    private func check(_ valid: Bool, _ message: String) throws {
        if !valid { throw StorageCheckFailure(message: message) }
    }

    @MainActor
    func testIncrementalStorage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("storage-check-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalBlogStore(rootURL: root)
        let other = LocalBlogStore(rootURL: root)
        try await store.prepare()
        let folder = root.appendingPathComponent("articles")
        let a = folder.appendingPathComponent("a.md")
        let b = folder.appendingPathComponent("b.md")
        try "---\nslug: a\ntitle: Alpha\n---\n[[b]]".write(to: a, atomically: true, encoding: .utf8)
        try "---\nslug: b\ntitle: Beta\n---\nSecond".write(to: b, atomically: true, encoding: .utf8)
        try check(try await store.verifyMarkdownSources().insertedCount == 2, "initial scan")
        try check(try await store.verifyMarkdownSources().unchangedCount == 2, "warm scan")
        let database = try SQLiteDatabase(url: root.appendingPathComponent("leon-book.sqlite"))
        defer { database.close() }
        try check(try database.integer("SELECT count(*) FROM source_verifications") == 2, "file stamps")
        try database.execute("UPDATE articles SET updated_at = '2026-01-01T00:00:00.000Z'")
        func page(_ kind: String, _ offset: Int, _ snapshot: AutomationValue = .string("")) async throws -> [String: AutomationValue] {
            let params = AutomationParameters(values: ["offset": .number(Double(offset)), "limit": .number(1), "snapshot": snapshot])
            guard case .object(let result) = try await store.automationPage(kind + ".list", params) else {
                throw StorageCheckFailure(message: "page type")
            }
            return result
        }
        let first = try await page("articles", 0)
        do {
            _ = try await NativeContentPrivacy.$includesPrivateForSync.withValue(true) {
                try await page("articles", 1, first["snapshot"]!)
            }
            throw StorageCheckFailure(message: "snapshot reused across privacy scopes")
        } catch let error as AutomationFailure where error.code == "snapshot_changed" {}
        let version = try await store.collectionVersion("articles")
        try check(try await store.articleRelations(for: "a").outgoing.first?.slug == "b", "outgoing link")
        let count = try await other.incrementArticlePageViewCount(slug: "b")
        try check(try await store.collectionVersion("articles") == version, "page views must reuse link index")
        try check(try await store.articleRelations(for: "a").outgoing.first?.pageViews == count, "fresh counters")
        let second = try await page("articles", 1, first["snapshot"]!)
        let firstItems: [NativeArticleSummary] = try first["items"]!.decoded()
        let secondItems: [NativeArticleSummary] = try second["items"]!.decoded()
        try check(firstItems.map(\.slug) == ["b"] && secondItems.map(\.slug) == ["a"] && second["hasMore"] == .bool(false), "tie order")
        try check(try await page("articles", 10)["items"] == .array([]), "random offset beyond end")
        try "---\nslug: b\ntitle: Zeta\n---\nEdited".write(to: b, atomically: true, encoding: .utf8)
        let changed = try await other.verifyMarkdownSources()
        try check(changed.updatedCount == 1 && changed.unchangedCount == 1, "same-size edit")
        try check(try await store.articleRelations(for: "a").outgoing.first?.title == "Zeta", "external edit")
        do {
            _ = try await page("articles", 1, first["snapshot"]!)
            throw StorageCheckFailure(message: "stale snapshot accepted")
        } catch let error as AutomationFailure where error.code == "snapshot_changed" {}
        try FileManager.default.moveItem(at: b, to: folder.appendingPathComponent("moved.md"))
        try check(try await store.verifyMarkdownSources().movedCount == 1, "move")
        try FileManager.default.removeItem(at: a)
        try check(try await store.verifyMarkdownSources().deletedCount == 1, "missing file")

        for title in ["one", "two"] { _ = try await store.saveTodo(.init(title: title)) }
        try database.execute("UPDATE todos SET created_at = '2026-01-01T00:00:00.000Z'")
        let todos = try await store.listTodos()
        let todoFirst = try await page("todos", 0)
        let todoSecond = try await page("todos", 1, todoFirst["snapshot"]!)
        try check(todoSecond["items"] == .array([try .encoded(todos[1])]), "ascending tie order")

        let post = try await store.saveMoment(text: "first", textRuns: [], images: [])
        let before = try await page("moments", 0)
        let since = Date().addingTimeInterval(-3600)
        let previous = try await store.listActivity(since: since)
        try await other.recordActivityEvent(type: "image_published", at: Date())
        let after = try await store.listActivity(since: since)
        try check(after.reduce(0) { $0 + $1.count } == previous.reduce(0) { $0 + $1.count } + 1, "incremental event")
        try check(try await store.listActivity(since: since) == after, "idempotent event refresh")
        try database.execute("DELETE FROM activity_events")
        try check(try await store.listActivity(since: since).isEmpty, "retention invalidates cache")
        _ = try await other.setMomentFavorite(id: post.id, isFavorite: true)
        try check(try await page("moments", 0)["snapshot"] != before["snapshot"], "favorite invalidation")

        var doc = InfiniteCanvasDocument()
        doc.nodes = [.init(id: "n", type: "text", x: 0, y: 0, width: 320, height: 200, text: "")]
        let initial = try await store.saveCanvas(id: UUID().uuidString, document: doc, expectedRevision: nil)
        let writer = InfiniteCanvasWriter(store: store, snapshot: initial)
        for i in 0..<30 { try writer.edit(field: "text", itemID: "n", value: String(i)) }
        try writer.edit(field: "title", itemID: "", value: "Test")
        try check(writer.task == nil && writer.hasPendingEdits, "coalesce typing")
        try await writer.flush()
        let saved = try await store.loadCanvas(id: initial.id)
        try check(saved.document.nodes.first?.text == "29" && saved.document.leonbook.title == "Test", "flush before navigation")
        let suite = "leon.storage.tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let service = AutomationService(rootURL: root.appendingPathComponent("automation"), defaults: defaults)
        let changes = ChangeLog()
        await service.setMutationHandler { _, change in await changes.append(change) }
        let task = await service.handle(.init(method: "mobile.mutate", params: [
            "generation": .string("initial"), "method": .string("todos.create"),
            "params": .object(["title": .string("phone")])
        ]))
        try check(task.error == nil, "mobile todo")
        let article = await service.handle(.init(method: "mobile.mutate", params: [
            "generation": .string("initial"), "method": .string("articles.create"), "compact": .bool(true),
            "params": .object(["slug": .string("test"), "title": .string("Test"), "body": .string("Body")])
        ]))
        try check(article.error == nil, "mobile article")
        try check(await changes.changes == [.todos, .article("test")], "route compact mobile writes by domain")
        await service.close()
        await other.closeForRestore()
        await store.closeForRestore()
    }
}
