import Foundation

extension LocalBlogStore {
    private static let unlinkedMentionMarkerExpression = try! NSRegularExpression(
        pattern: #"\[\[__leon_unlinked_mention__\|([^\]]+)\]\]"#
    )
    public func search(
        _ rawQuery: String,
        restrictingTo forcedTypes: Set<NativeSearchDocumentType> = [],
        limit: Int = 60
    ) throws -> [NativeGlobalSearchResult] {
        // A superseded search may have been waiting behind another store call.
        try Task.checkCancellation()
        try prepare()
        let query = NativeGlobalSearchQuery(rawQuery)
        let effectiveTypes: Set<NativeSearchDocumentType>
        if forcedTypes.isEmpty {
            effectiveTypes = query.types
        } else if query.types.isEmpty {
            effectiveTypes = forcedTypes
        } else {
            effectiveTypes = forcedTypes.intersection(query.types)
        }
        if !forcedTypes.isEmpty, !query.types.isEmpty, effectiveTypes.isEmpty { return [] }

        var predicates: [String] = []
        var values: [SQLiteValue] = []
        if !showsPrivateContent {
            predicates.append("""
            NOT (
                (document_type = 'article' AND EXISTS (
                    SELECT 1 FROM articles WHERE slug = content_search.document_id AND is_private = 1
                ))
                OR (document_type = 'moment' AND EXISTS (
                    SELECT 1 FROM moments WHERE id = content_search.document_id AND is_private = 1
                ))
            )
            """)
        }
        let indexedTerms = query.textTerms.filter { $0.count >= 3 }
        let shortTerms = query.textTerms.filter { $0.count < 3 }
        let clampedLimit = min(max(limit, 1), 200)

        // When there are no >= 3-char FTS terms and every short term maps to a
        // content_short_search token, query the indexed base tables directly
        // instead of scanning the entire content_search FTS5 virtual table.
        if indexedTerms.isEmpty,
           shortTerms.allSatisfy({ shortSearchToken(for: $0) != nil }) {
            return try searchBaseTables(
                query: query,
                shortTokens: shortTerms.compactMap(shortSearchToken(for:)),
                effectiveTypes: effectiveTypes,
                limit: clampedLimit
            )
        }

        if !indexedTerms.isEmpty {
            let expression = indexedTerms
                .map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" }
                .joined(separator: " AND ")
            predicates.append("content_search MATCH ?")
            values.append(.text(expression))
        }

        for term in shortTerms {
            if let token = shortSearchToken(for: term) {
                predicates.append("""
                (document_type, document_id) IN (
                    SELECT document_type, document_id
                    FROM content_short_search
                    WHERE content_short_search MATCH ?
                )
                """)
                values.append(.text("\"\(token.replacingOccurrences(of: "\"", with: "\"\""))\""))
            } else {
                predicates.append("""
                (instr(lower(title), lower(?)) > 0
                 OR instr(lower(aliases), lower(?)) > 0
                 OR instr(lower(body), lower(?)) > 0
                 OR instr(lower(excerpt), lower(?)) > 0
                 OR instr(lower(tags), lower(?)) > 0
                 OR instr(lower(category), lower(?)) > 0
                 OR instr(lower(properties), lower(?)) > 0)
                """)
                values.append(contentsOf: Array(repeating: .text(term), count: 7))
            }
        }

        for tag in query.tags {
            predicates.append("""
            ((document_type = 'article' AND EXISTS (
                SELECT 1 FROM article_tags AS tag_filter
                WHERE tag_filter.article_slug = document_id
                  AND tag_filter.normalized_tag = ?
            )) OR (document_type = 'moment' AND EXISTS (
                SELECT 1 FROM moment_tags AS tag_filter
                WHERE tag_filter.moment_id = document_id
                  AND tag_filter.normalized_tag = ?
            )))
            """)
            let normalizedTag = normalizedSearchIdentity(tag)
            values.append(.text(normalizedTag))
            values.append(.text(normalizedTag))
        }

        if !effectiveTypes.isEmpty {
            let orderedTypes = effectiveTypes.sorted { $0.rawValue < $1.rawValue }
            predicates.append("document_type IN (\(orderedTypes.map { _ in "?" }.joined(separator: ", ")))")
            values.append(contentsOf: orderedTypes.map { .text($0.rawValue) })
        }

        if let status = query.status {
            predicates.append("status = ?")
            values.append(.text(status.rawValue))
        }
        if let after = query.after {
            predicates.append("created_at >= ?")
            values.append(.text(NativeTimestamp.string(from: after)))
        }
        if let before = query.before {
            predicates.append("created_at < ?")
            values.append(.text(NativeTimestamp.string(from: before)))
        }
        for property in query.propertyFilters {
            predicates.append("""
            (document_type = 'article' AND EXISTS (
                SELECT 1
                FROM article_properties AS property_filter
                WHERE property_filter.article_slug = document_id
                  AND property_filter.normalized_key = ?
                  AND property_filter.normalized_value = ?
            ))
            """)
            values.append(.text(normalizedSearchIdentity(property.key)))
            values.append(.text(normalizedSearchIdentity(property.value)))
        }

        let whereClause = predicates.isEmpty ? "" : "WHERE \(predicates.joined(separator: " AND "))"
        let ordering = indexedTerms.isEmpty
            ? "updated_at DESC"
            : "bm25(content_search, 0.0, 0.0, 8.0, 7.0, 3.0, 4.0, 2.0, 2.0, 5.0, 0.0, 0.0, 0.0) ASC, updated_at DESC"
        values.append(.integer(clampedLimit))

        var results: [NativeGlobalSearchResult] = []
        try db().query(
            """
            SELECT document_type, document_id, title,
                   snippet(content_search, -1, '⟦', '⟧', ' … ', 28),
                   substr(body, 1, 320), excerpt, tags, category, status, created_at, updated_at
            FROM content_search
            \(whereClause)
            ORDER BY \(ordering)
            LIMIT ?
            """,
            values: values,
            checkingCancellation: true
        ) { row in
            guard let typeValue = row.text(at: 0),
                  let documentType = NativeSearchDocumentType(rawValue: typeValue),
                  let documentID = row.text(at: 1),
                  let storedTitle = row.text(at: 2),
                  let body = row.text(at: 4),
                  let excerpt = row.text(at: 5),
                  let tagsJSON = row.text(at: 6),
                  let updatedAt = row.text(at: 10) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：全文搜索结果不完整"))
            }

            let highlighted = row.text(at: 3) ?? ""
            let fallback = excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? body : excerpt
            let snippet = compactSearchSnippet(
                highlighted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : highlighted
            )
            results.append(NativeGlobalSearchResult(
                documentType: documentType,
                documentID: documentID,
                title: storedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (documentType == .moment ? "媒体微博" : "未命名文章")
                    : storedTitle,
                snippet: snippet,
                tags: (try? decode(tagsJSON)) ?? [],
                category: row.text(at: 7).flatMap { $0.isEmpty ? nil : $0 },
                status: row.text(at: 8).flatMap(NativeArticleStatus.init(rawValue:)),
                timestamp: row.text(at: 9) ?? updatedAt
            ))
        }
        return results
    }

    private func searchBaseTables(
        query: NativeGlobalSearchQuery,
        shortTokens: [String],
        effectiveTypes: Set<NativeSearchDocumentType>,
        limit: Int
    ) throws -> [NativeGlobalSearchResult] {
        let includeArticles = effectiveTypes.isEmpty || effectiveTypes.contains(.article)
        let includeMoments = (effectiveTypes.isEmpty || effectiveTypes.contains(.moment))
            && query.status == nil
            && query.propertyFilters.isEmpty

        var unionBranches: [String] = []
        var values: [SQLiteValue] = []

        if includeArticles {
            var predicates = ["deleted_at IS NULL"]
            if !showsPrivateContent { predicates.append("is_private = 0") }
            for token in shortTokens {
                predicates.append("""
                slug IN (
                    SELECT document_id FROM content_short_search
                    WHERE document_type = 'article' AND content_short_search MATCH ?
                )
                """)
                values.append(.text("\"\(token.replacingOccurrences(of: "\"", with: "\"\""))\""))
            }
            for tag in query.tags {
                predicates.append("""
                EXISTS (
                    SELECT 1 FROM article_tags AS tag_filter
                    WHERE tag_filter.article_slug = articles.slug
                      AND tag_filter.normalized_tag = ?
                )
                """)
                values.append(.text(normalizedSearchIdentity(tag)))
            }
            if let status = query.status {
                predicates.append("status = ?")
                values.append(.text(status.rawValue))
            }
            if let after = query.after {
                predicates.append("COALESCE(published_at, updated_at) >= ?")
                values.append(.text(NativeTimestamp.string(from: after)))
            }
            if let before = query.before {
                predicates.append("COALESCE(published_at, updated_at) < ?")
                values.append(.text(NativeTimestamp.string(from: before)))
            }
            for property in query.propertyFilters {
                predicates.append("""
                EXISTS (
                    SELECT 1 FROM article_properties AS property_filter
                    WHERE property_filter.article_slug = articles.slug
                      AND property_filter.normalized_key = ?
                      AND property_filter.normalized_value = ?
                )
                """)
                values.append(.text(normalizedSearchIdentity(property.key)))
                values.append(.text(normalizedSearchIdentity(property.value)))
            }
            unionBranches.append("""
            SELECT 'article' AS document_type, slug AS document_id, title,
                   substr(body, 1, 320) AS body_preview, excerpt, tags_json AS tags,
                   category, status, COALESCE(published_at, updated_at) AS created_at, updated_at
            FROM articles
            WHERE \(predicates.joined(separator: " AND "))
            """)
        }

        if includeMoments {
            var predicates = ["deleted_at IS NULL"]
            if !showsPrivateContent { predicates.append("is_private = 0") }
            for token in shortTokens {
                predicates.append("""
                id IN (
                    SELECT document_id FROM content_short_search
                    WHERE document_type = 'moment' AND content_short_search MATCH ?
                )
                """)
                values.append(.text("\"\(token.replacingOccurrences(of: "\"", with: "\"\""))\""))
            }
            for tag in query.tags {
                predicates.append("""
                EXISTS (
                    SELECT 1 FROM moment_tags AS tag_filter
                    WHERE tag_filter.moment_id = moments.id
                      AND tag_filter.normalized_tag = ?
                )
                """)
                values.append(.text(normalizedSearchIdentity(tag)))
            }
            if let after = query.after {
                predicates.append("created_at >= ?")
                values.append(.text(NativeTimestamp.string(from: after)))
            }
            if let before = query.before {
                predicates.append("created_at < ?")
                values.append(.text(NativeTimestamp.string(from: before)))
            }
            unionBranches.append("""
            SELECT 'moment' AS document_type, id AS document_id,
                   CASE WHEN trim(text) = '' THEN '媒体微博'
                        ELSE substr(replace(replace(text, char(10), ' '), char(13), ' '), 1, 80) END AS title,
                   substr(text, 1, 320) AS body_preview, '' AS excerpt,
                   COALESCE(tags_json, '[]') AS tags, '' AS category, '' AS status,
                   created_at, updated_at
            FROM moments
            WHERE \(predicates.joined(separator: " AND "))
            """)
        }

        guard !unionBranches.isEmpty else { return [] }
        values.append(.integer(limit))

        let sql = unionBranches.count == 1
            ? "\(unionBranches[0]) ORDER BY updated_at DESC LIMIT ?"
            : "SELECT * FROM (\(unionBranches.joined(separator: " UNION ALL "))) ORDER BY updated_at DESC LIMIT ?"

        var results: [NativeGlobalSearchResult] = []
        try db().query(sql, values: values, checkingCancellation: true) { row in
            guard let typeValue = row.text(at: 0),
                  let documentType = NativeSearchDocumentType(rawValue: typeValue),
                  let documentID = row.text(at: 1),
                  let storedTitle = row.text(at: 2),
                  let body = row.text(at: 3),
                  let excerpt = row.text(at: 4),
                  let tagsJSON = row.text(at: 5),
                  let updatedAt = row.text(at: 9) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("SQLite：全文搜索结果不完整"))
            }
            let fallback = excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? body : excerpt
            results.append(NativeGlobalSearchResult(
                documentType: documentType,
                documentID: documentID,
                title: storedTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? (documentType == .moment ? "媒体微博" : "未命名文章")
                    : storedTitle,
                snippet: compactSearchSnippet(fallback),
                tags: (try? decode(tagsJSON)) ?? [],
                category: row.text(at: 6).flatMap { $0.isEmpty ? nil : $0 },
                status: row.text(at: 7).flatMap(NativeArticleStatus.init(rawValue:)),
                timestamp: row.text(at: 8) ?? updatedAt
            ))
        }
        return results
    }

    /// Reads incrementally maintained raw wiki-link references and resolves them
    /// against current titles, slugs, paths, and aliases without loading bodies.
    public func articleRelations(for slug: String) throws -> NativeArticleRelations {
        try prepare()
        try Task.checkCancellation()
        let safeSlug = try requireSafeSegment(slug, label: "文章 slug")
        let version = try collectionVersion("articles")
        let currentPrivacy = showsPrivateContent

        let summariesBySlug: [String: NativeArticleSummary]
        let resolver: NativeArticleLinkIdentityIndex
        if let cached = cachedArticleRelationIndex,
           cached.version == version,
           cached.showsPrivate == currentPrivacy {
            summariesBySlug = cached.summariesBySlug
            resolver = cached.resolver
        } else {
            let summaries = try allArticleSummaries(checkingCancellation: true)
            try Task.checkCancellation()
            summariesBySlug = Dictionary(uniqueKeysWithValues: summaries.map { ($0.slug, $0) })
            resolver = NativeArticleLinkIdentityIndex(summaries)
            cachedArticleRelationIndex = (
                version: version,
                showsPrivate: currentPrivacy,
                summariesBySlug: summariesBySlug,
                resolver: resolver
            )
        }
        guard let article = summariesBySlug[safeSlug] else {
            throw NativeStoreError.notFound
        }
        let outgoing = try indexedOutgoingArticles(
            from: article.slug,
            summariesBySlug: summariesBySlug,
            resolver: resolver
        )
        let incoming = try indexedIncomingArticles(
            to: article,
            summariesBySlug: summariesBySlug,
            resolver: resolver
        )

        let unlinkedMentions = try mentionCandidates(
            containing: article.title,
            excluding: article.slug
        ).compactMap { candidate -> NativeArticleMention? in
            guard !Task.isCancelled else { return nil }
            guard let mention = unlinkedMention(of: article.title, in: candidate.body),
                  let summary = summariesBySlug[candidate.slug] else { return nil }
            return NativeArticleMention(article: summary, count: mention.count, snippet: mention.snippet)
        }
        .sorted {
            if $0.count != $1.count { return $0.count > $1.count }
            return $0.article.updatedAt > $1.article.updatedAt
        }
        try Task.checkCancellation()

        // Hydrate volatile counters only for the links that are actually returned.
        let slugs = Array(Set(outgoing.map(\.slug) + incoming.map(\.slug) + unlinkedMentions.map(\.id)))
        var counts: [String: Int] = [:]
        for start in stride(from: 0, to: slugs.count, by: 200) {
            let chunk = slugs[start..<min(start + 200, slugs.count)]
            let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
            try db().query("SELECT slug, page_views FROM articles WHERE slug IN (\(placeholders))",
                           values: chunk.map(SQLiteValue.text), checkingCancellation: true) { row in
                if let slug = row.text(at: 0) { counts[slug] = row.integer(at: 1) }
            }
        }
        func refreshed(_ article: NativeArticleSummary) -> NativeArticleSummary {
            var result = article
            result.pageViews = counts[article.slug] ?? article.pageViews
            return result
        }
        return NativeArticleRelations(
            outgoing: outgoing.map(refreshed),
            incoming: incoming.map(refreshed),
            unlinkedMentions: unlinkedMentions.map {
                NativeArticleMention(article: refreshed($0.article), count: $0.count, snippet: $0.snippet)
            }
        )
    }

    private func unlinkedMention(of title: String, in body: String) -> (count: Int, snippet: String)? {
        let target = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard target.count >= 2 else { return nil }

        let markerSlug = "__leon_unlinked_mention__"
        let analysis = NativeArticleLink.linkingUnlinkedMentions(of: target, to: markerSlug, in: body)
        let markerPrefix = "[[\(markerSlug)|"
        guard analysis.count > 0,
              let prefixRange = analysis.body.range(of: markerPrefix),
              let closingRange = analysis.body.range(of: "]]", range: prefixRange.upperBound..<analysis.body.endIndex)
        else { return nil }
        let lower = analysis.body.index(
            prefixRange.lowerBound,
            offsetBy: -72,
            limitedBy: analysis.body.startIndex
        ) ?? analysis.body.startIndex
        let upper = analysis.body.index(
            closingRange.upperBound,
            offsetBy: 120,
            limitedBy: analysis.body.endIndex
        ) ?? analysis.body.endIndex
        let markedSnippet = String(analysis.body[lower..<upper])
        let cleanedSnippet = Self.unlinkedMentionMarkerExpression.stringByReplacingMatches(
            in: markedSnippet,
            range: NSRange(markedSnippet.startIndex..., in: markedSnippet),
            withTemplate: "$1"
        )
        let compact = cleanedSnippet.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        let prefix = lower == analysis.body.startIndex ? "" : "…"
        let suffix = upper == analysis.body.endIndex ? "" : "…"
        return (analysis.count, prefix + compact + suffix)
    }

    @discardableResult
    public func convertUnlinkedMention(
        sourceSlug: String,
        targetSlug: String,
        expectedUpdatedAt: String
    ) throws -> NativeArticle {
        try prepare()
        let safeSourceSlug = try requireSafeSegment(sourceSlug, label: "来源文章 slug")
        let safeTargetSlug = try requireSafeSegment(targetSlug, label: "目标文章 slug")
        let source = try getArticle(slug: safeSourceSlug)
        let target = try getArticle(slug: safeTargetSlug)
        guard source.updatedAt == expectedUpdatedAt else { throw NativeStoreError.conflict }
        let replacement = NativeArticleLink.linkingUnlinkedMentions(
            of: target.title,
            to: target.slug,
            in: source.body
        )
        guard replacement.count > 0 else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("未找到可转换的未链接提及"))
        }
        return try saveArticle(NativeSaveArticle(
            banner: source.banner,
            body: replacement.body,
            category: source.category,
            excerpt: source.excerpt,
            media: source.media,
            slug: source.slug,
            status: source.status,
            tags: source.tags,
            title: source.title,
            expectedUpdatedAt: source.updatedAt,
            properties: source.properties
        ))
    }

    public func articleGraph() throws -> NativeArticleGraph {
        try prepare()
        return try indexedArticleGraph(nodes: allArticleSummaries())
    }
}
