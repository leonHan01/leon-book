import Foundation

extension LocalBlogStore {
    // MARK: - Trash

    func listTrash() throws -> [NativeTrashItem] {
        try prepare()
        var items: [NativeTrashItem] = []

        try db().query("""
        SELECT slug, title, excerpt, deleted_at, delete_expires_at
        FROM articles
        WHERE deleted_at IS NOT NULL AND delete_expires_at IS NOT NULL AND \(contentVisibility())
        """) { row in
            guard let slug = row.text(at: 0),
                  let title = row.text(at: 1),
                  let excerpt = row.text(at: 2),
                  let deletedAt = row.text(at: 3),
                  let expiresAt = row.text(at: 4) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：回收站文章记录不完整"))
            }
            items.append(NativeTrashItem(
                kind: .article,
                key: slug,
                title: title,
                preview: excerpt,
                deletedAt: deletedAt,
                expiresAt: expiresAt
            ))
        }

        try db().query("""
        SELECT id, text, images_json, deleted_at, delete_expires_at
        FROM moments
        WHERE deleted_at IS NOT NULL AND delete_expires_at IS NOT NULL AND \(contentVisibility())
        """) { row in
            guard let id = row.text(at: 0),
                  let text = row.text(at: 1),
                  let imagesJSON = row.text(at: 2),
                  let deletedAt = row.text(at: 3),
                  let expiresAt = row.text(at: 4) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：回收站微博记录不完整"))
            }
            let images: [NativeMedia] = try decode(imagesJSON)
            let preview = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "\(images.count) 张图片"
                : text
            items.append(NativeTrashItem(
                kind: .moment,
                key: id,
                title: "微博",
                preview: preview,
                deletedAt: deletedAt,
                expiresAt: expiresAt
            ))
        }

        return items.sorted { $0.deletedAt > $1.deletedAt }
    }

    func restoreTrash(_ item: NativeTrashItem) throws {
        try prepare()
        let safeKey = try requireSafeSegment(item.key, label: item.kind == .article ? "文章 slug" : "微博 ID")
        switch item.kind {
        case .article:
            try requireWritableArticleSource()
            let database = try db()
            var written: (file: MarkdownArticleSource.FileSnapshot, hash: String)?
            do {
                try database.transaction {
                    guard let restoring = try storedArticle(withSlug: safeKey, includingDeleted: true),
                          permitsContent(isPrivate: restoring.isPrivate),
                          try database.text("SELECT deleted_at FROM articles WHERE slug = ?", values: [.text(safeKey)]) == item.deletedAt
                    else { throw NativeStoreError.conflict }

                    let file = try MarkdownArticleSource.snapshot(relativePath: restoring.sourceRelativePath, in: articlesURL)
                    guard file.data == nil else { throw NativeStoreError.conflict }
                    let record = try MarkdownArticleSource.write(
                        restoring, relativePath: restoring.sourceRelativePath, in: articlesURL, requiresMissingFile: true
                    )
                    written = (file, record.contentHash)
                    try insertArticle(applyingSourceRecord(record, to: restoring), into: database)
                }
            } catch {
                if let written { try written.file.restore(replacingContentHash: written.hash) }
                throw error
            }
            do {
                if let restored = try storedArticle(withSlug: safeKey) {
                    try writeArticleJSONSidecars(restored)
                }
                try rebuildIndex()
                try writeTrashBackup()
            } catch {
                markJSONBackupNeedsRebuild()
            }
        case .moment:
            try db().transaction {
                guard let restoring = try moment(withID: safeKey, includingDeleted: true),
                      permitsContent(isPrivate: restoring.isPrivate) else { throw NativeStoreError.notFound }
                try db().execute(
                    "UPDATE moments SET deleted_at = NULL, delete_expires_at = NULL, updated_at = ? WHERE id = ? AND deleted_at = ?",
                    values: [.text(nextTimestamp(after: item.deletedAt)), .text(safeKey), .text(item.deletedAt)]
                )
                guard try db().integer("SELECT changes()") == 1 else { throw NativeStoreError.conflict }
                try replaceShortSearchDocument(
                    type: "moment",
                    id: restoring.id,
                    source: [restoring.text, restoring.tags.joined(separator: " "), restoring.createdAt],
                    isActive: true,
                    in: db()
                )
            }
            if let restored = try moment(withID: safeKey) {
                try writeMomentSidecar(restored)
            }
            try writeTrashBackup()
        }
    }

    func permanentlyDeleteTrash(_ item: NativeTrashItem) throws {
        try prepare()
        let safeKey = try requireSafeSegment(item.key, label: item.kind == .article ? "文章 slug" : "微博 ID")
        switch item.kind {
        case .article:
            try requireWritableArticleSource()
            try db().transaction {
                guard try db().text(
                    "SELECT deleted_at FROM articles WHERE slug = ? AND \(contentVisibility())",
                    values: [.text(safeKey)]
                ) == item.deletedAt else { throw NativeStoreError.notFound }
                try db().execute("DELETE FROM articles WHERE slug = ? AND deleted_at IS NOT NULL", values: [.text(safeKey)])
                try db().execute(
                    "DELETE FROM article_revisions WHERE article_slug = ? OR draft_key = ?",
                    values: [.text(safeKey), .text(safeKey)]
                )
            }
            removeArticleFiles(for: safeKey)
            try rebuildIndex()
            try writeTrashBackup()
        case .moment:
            var images: [NativeMedia] = []
            try db().transaction {
                guard let moment = try moment(withID: safeKey, includingDeleted: true),
                      permitsContent(isPrivate: moment.isPrivate) else { throw NativeStoreError.notFound }
                try db().execute("DELETE FROM moments WHERE id = ? AND deleted_at = ?",
                                 values: [.text(safeKey), .text(item.deletedAt)])
                guard try db().integer("SELECT changes()") == 1 else { throw NativeStoreError.conflict }
                images = moment.images
            }
            try removeUnreferencedMomentImages(images, includingDeleted: true)
            removeMomentSidecar(id: safeKey)
            try writeTrashBackup()
        }
    }

    func emptyTrash() throws {
        try prepare()
        var articlesToDelete: [String] = []
        var momentsToDelete: [(id: String, images: [NativeMedia])] = []
        let visibility = contentVisibility()

        try db().query("SELECT slug FROM articles WHERE deleted_at IS NOT NULL AND \(visibility)") { row in
            if let slug = row.text(at: 0) {
                articlesToDelete.append(slug)
            }
        }
        try db().query("SELECT id, images_json FROM moments WHERE deleted_at IS NOT NULL AND \(visibility)") { row in
            guard let id = row.text(at: 0), let imagesJSON = row.text(at: 1) else { return }
            momentsToDelete.append((id: id, images: try decode(imagesJSON)))
        }

        try db().transaction {
            try db().execute("DELETE FROM articles WHERE deleted_at IS NOT NULL AND \(visibility)")
            try db().execute("DELETE FROM moments WHERE deleted_at IS NOT NULL AND \(visibility)")
            for slug in articlesToDelete {
                try db().execute(
                    "DELETE FROM article_revisions WHERE article_slug = ? OR draft_key = ?",
                    values: [.text(slug), .text(slug)]
                )
            }
        }
        for slug in articlesToDelete {
            removeArticleFiles(for: slug)
        }
        for moment in momentsToDelete {
            try removeUnreferencedMomentImages(moment.images, includingDeleted: true)
            removeMomentSidecar(id: moment.id)
        }
        try rebuildIndex()
        try writeTrashBackup()
    }

    func purgeExpiredTrash() throws {
        let now = timestamp(from: Date())
        var articlesToDelete: [String] = []
        var momentsToDelete: [(id: String, images: [NativeMedia])] = []

        try db().query(
            "SELECT slug FROM articles WHERE deleted_at IS NOT NULL AND delete_expires_at <= ?",
            values: [.text(now)]
        ) { row in
            if let slug = row.text(at: 0) {
                articlesToDelete.append(slug)
            }
        }
        try db().query(
            "SELECT id, images_json FROM moments WHERE deleted_at IS NOT NULL AND delete_expires_at <= ?",
            values: [.text(now)]
        ) { row in
            guard let id = row.text(at: 0), let imagesJSON = row.text(at: 1) else { return }
            momentsToDelete.append((id: id, images: try decode(imagesJSON)))
        }
        guard !articlesToDelete.isEmpty || !momentsToDelete.isEmpty else { return }

        try db().transaction {
            try db().execute(
                "DELETE FROM articles WHERE deleted_at IS NOT NULL AND delete_expires_at <= ?",
                values: [.text(now)]
            )
            try db().execute(
                "DELETE FROM moments WHERE deleted_at IS NOT NULL AND delete_expires_at <= ?",
                values: [.text(now)]
            )
            for slug in articlesToDelete {
                try db().execute(
                    "DELETE FROM article_revisions WHERE article_slug = ? OR draft_key = ?",
                    values: [.text(slug), .text(slug)]
                )
            }
        }
        for slug in articlesToDelete {
            removeArticleFiles(for: slug)
        }
        for moment in momentsToDelete {
            try removeUnreferencedMomentImages(moment.images, includingDeleted: true)
            removeMomentSidecar(id: moment.id)
        }
        try rebuildIndex()
        try writeTrashBackup()
    }
}
