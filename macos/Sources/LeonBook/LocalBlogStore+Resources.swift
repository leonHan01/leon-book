import Foundation

extension LocalBlogStore {
    func listWorkspaceArticleFolders() throws -> [String] {
        try prepare()
        try FileManager.default.createDirectory(at: articlesURL, withIntermediateDirectories: true)
        let folders = try Self.workspaceResourceRecords(
            at: articlesURL,
            storage: .markdownSource,
            includesFiles: false,
            placementFolder: { _ in "" }
        )
        return Set(folders.map { NativeArticleDirectoryPolicy.displayFolderPath($0.relativePath) }).sorted()
    }

    func listWorkspaceResources() async throws -> [NativeWorkspaceResourceNode] {
        try Task.checkCancellation()
        try prepare()
        let database = try db()
        let sourceURL = articlesURL
        let managedMediaURL = mediaURL
        let includesPrivate = showsPrivateContent
        let articles = try allArticleSummaries()
        var hiddenPaths = Set<String>()
        if !includesPrivate {
            try database.query("SELECT source_relative_path FROM articles WHERE is_private = 1") { row in
                if let path = row.text(at: 0) { hiddenPaths.insert(path) }
            }
        }
        let excludedPaths = hiddenPaths
        let foldersBySlug = Dictionary(uniqueKeysWithValues: articles.map { ($0.slug, $0.sourceFolderPath) })
        let mediaDisplayNames = try workspaceMediaDisplayNames(articles: articles)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: managedMediaURL, withIntermediateDirectories: true)

        // Release the store actor during the read-only filesystem traversal so
        // article and dashboard queries can keep using SQLite.
        let scan = Task.detached {
            let sourceRecords = try Self.workspaceResourceRecords(
                at: sourceURL,
                storage: .markdownSource,
                placementFolder: { relativePath in
                    relativePath.split(separator: "/").dropLast().joined(separator: "/")
                }
            ).filter { !excludedPaths.contains($0.relativePath) }
            let mediaRecords = try Self.workspaceResourceRecords(
                at: managedMediaURL,
                storage: .managedMedia,
                includesDirectories: false,
                allowedTopLevelDirectories: Set(foldersBySlug.keys),
                placementFolder: { relativePath in
                    let ownerSlug = relativePath.split(separator: "/").first.map(String.init)
                    return ownerSlug.flatMap { foldersBySlug[$0] } ?? ""
                },
                ownerArticleSlug: { relativePath in
                    let ownerSlug = relativePath.split(separator: "/").first.map(String.init)
                    guard let ownerSlug, foldersBySlug[ownerSlug] != nil else { return nil }
                    return ownerSlug
                },
                displayName: { mediaDisplayNames[$0] }
            ).filter { $0.ownerArticleSlug != nil }
            return sourceRecords + mediaRecords
        }
        let records = try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
        try Task.checkCancellation()
        try WorkspaceStorageLifecycle.requireAvailable(rootURL)
        guard try db() === database, articlesURL == sourceURL, showsPrivateContent == includesPrivate else {
            throw CancellationError()
        }
        return NativeWorkspaceResourceTree.build(articles: articles, records: records)
    }

    func createWorkspaceFolder(relativePath: String) throws {
        try prepare()
        try requireWritableArticleSource()
        let safePath = try NativeArticleDirectoryPolicy.validatedFolderPath(relativePath)
        guard !safePath.isEmpty else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("不能新建资料库根目录"))
        }
        let root = articlesURL.standardizedFileURL.resolvingSymlinksInPath()
        let destination = root.appendingPathComponent(safePath, isDirectory: true).standardizedFileURL
        let resolvedParent = destination.deletingLastPathComponent().resolvingSymlinksInPath()
        guard Self.workspaceURL(destination, isInside: root),
              Self.workspaceURL(resolvedParent, isInside: root) else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("文件夹路径超出资料库"))
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("同名文件或文件夹已存在"))
        }
        do {
            try FileManager.default.createDirectory(
                at: destination,
                withIntermediateDirectories: true
            )
        } catch {
            throw NativeStoreError.fileSystem(NativeLocalization.text("无法新建文件夹：\(error.localizedDescription)"))
        }
    }

    @discardableResult
    func moveWorkspaceSourceItems(
        _ requestedMoves: [NativeWorkspaceResourceMove]
    ) throws -> NativeMarkdownSyncResult {
        try prepare()
        try requireWritableArticleSource()
        let root = articlesURL.standardizedFileURL.resolvingSymlinksInPath()
        let moves = try normalizedWorkspaceMoves(requestedMoves, root: root)
        guard !moves.isEmpty else { return NativeMarkdownSyncResult() }

        var completed: [(source: URL, destination: URL)] = []
        do {
            for move in moves {
                try FileManager.default.createDirectory(
                    at: move.destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try FileManager.default.moveItem(at: move.source, to: move.destination)
                completed.append((move.source, move.destination))
            }
            let result = try refreshMarkdownSources()
            for move in completed {
                removeEmptyWorkspaceParents(
                    startingAt: move.source.deletingLastPathComponent(),
                    root: root
                )
            }
            return result
        } catch {
            for move in completed.reversed() where FileManager.default.fileExists(atPath: move.destination.path) {
                try? FileManager.default.createDirectory(
                    at: move.source.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                try? FileManager.default.moveItem(at: move.destination, to: move.source)
            }
            _ = try? refreshMarkdownSources()
            if let storeError = error as? NativeStoreError { throw storeError }
            throw NativeStoreError.fileSystem(NativeLocalization.text("无法移动资源：\(error.localizedDescription)"))
        }
    }

    @discardableResult
    func trashWorkspaceSourceItems(
        relativePaths requestedPaths: [String]
    ) throws -> NativeMarkdownSyncResult {
        try prepare()
        try requireWritableArticleSource()
        let root = articlesURL.standardizedFileURL.resolvingSymlinksInPath()
        let paths = try normalizedTopLevelWorkspacePaths(requestedPaths)
        guard !paths.isEmpty else { return NativeMarkdownSyncResult() }

        // A folder can look empty while private articles are hidden. Check the
        // actual subtree before moving any member of this batch to the Trash.
        let hiddenSources = try hiddenWorkspaceSources()
        let caseSensitive = (try? root.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey]))?.volumeSupportsCaseSensitiveNames == true
        let hiddenPaths = hiddenSources.map { caseSensitive ? $0.path : $0.path.lowercased() }
        for path in paths {
            let url = root.appendingPathComponent(path).standardizedFileURL
            let target = caseSensitive ? url.path : url.path.lowercased()
            guard !hiddenPaths.contains(where: { $0 == target || $0.hasPrefix(target + "/") }) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("所选项目包含隐藏的文章，请先显示私密内容并核对后再删除。"))
            }
            let resolved = url.resolvingSymlinksInPath()
            guard Self.workspaceURL(url, isInside: root),
                  Self.workspaceURL(resolved, isInside: root),
                  url.path != root.path else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("不能删除资料库根目录"))
            }
            let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey])
            guard FileManager.default.fileExists(atPath: url.path), values?.isSymbolicLink != true else {
                throw NativeStoreError.notFound
            }
        }

        do {
            for path in paths {
                let url = root.appendingPathComponent(path).standardizedFileURL
                _ = try FileManager.default.trashItem(at: url, resultingItemURL: nil)
            }
            return try refreshMarkdownSources()
        } catch {
            _ = try? refreshMarkdownSources()
            if let storeError = error as? NativeStoreError { throw storeError }
            throw NativeStoreError.fileSystem(NativeLocalization.text("无法移入 macOS 废纸篓：\(error.localizedDescription)"))
        }
    }

    private func hiddenWorkspaceSources() throws -> [URL] {
        guard !showsPrivateContent else { return [] }
        let root = articlesURL.standardizedFileURL.resolvingSymlinksInPath()
        var hidden: [URL] = []
        try db().query("SELECT source_relative_path FROM articles WHERE is_private = 1 AND deleted_at IS NULL") { row in
            if let path = row.text(at: 0) {
                hidden.append(root.appendingPathComponent(path).standardizedFileURL)
            }
        }
        return hidden
    }

    private static func workspaceResourceRecords(
        at rootURL: URL,
        storage: NativeWorkspaceResourceStorage,
        includesDirectories: Bool = true,
        includesFiles: Bool = true,
        allowedTopLevelDirectories: Set<String>? = nil,
        placementFolder: (String) -> String,
        ownerArticleSlug: (String) -> String? = { _ in nil },
        displayName: (String) -> String? = { _ in nil }
    ) throws -> [NativeWorkspaceResourceRecord] {
        let root = rootURL.standardizedFileURL.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles, .skipsPackageDescendants],
            errorHandler: { _, _ in true }
        ) else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("无法扫描文件资源"))
        }

        var records: [NativeWorkspaceResourceRecord] = []
        for case let url as URL in enumerator {
            try Task.checkCancellation()
            let values = try? url.resourceValues(forKeys: keys)
            if values?.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            if let allowedTopLevelDirectories, enumerator.level == 1 {
                if values?.isDirectory == true {
                    let topName = url.lastPathComponent.precomposedStringWithCanonicalMapping
                    if !allowedTopLevelDirectories.contains(topName) {
                        enumerator.skipDescendants()
                        continue
                    }
                } else {
                    continue
                }
            }
            guard values?.isDirectory == true || values?.isRegularFile == true else { continue }
            let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
            guard workspaceURL(resolved, isInside: root), resolved.path != root.path else { continue }
            let relativePath = String(resolved.path.dropFirst(root.path.count + 1))
                .precomposedStringWithCanonicalMapping
            if values?.isDirectory == true {
                if includesDirectories {
                    records.append(NativeWorkspaceResourceRecord(
                        kind: .folder,
                        storage: storage,
                        relativePath: relativePath,
                        placementFolderPath: relativePath,
                        absolutePath: resolved.path
                    ))
                }
            } else if includesFiles {
                records.append(NativeWorkspaceResourceRecord(
                    kind: .file,
                    storage: storage,
                    relativePath: relativePath,
                    placementFolderPath: placementFolder(relativePath),
                    absolutePath: resolved.path,
                    ownerArticleSlug: ownerArticleSlug(relativePath),
                    displayName: displayName(relativePath)
                ))
            }
        }
        return records
    }

    private func workspaceMediaDisplayNames(
        articles: [NativeArticleSummary]
    ) throws -> [String: String] {
        var names: [String: String] = [:]
        for article in articles {
            if let banner = article.banner,
               let path = workspaceManagedMediaRelativePath(banner.url) {
                names[path] = banner.name
            }
        }
        try db().query("SELECT media_json FROM articles WHERE deleted_at IS NULL AND media_json <> '[]' AND \(contentVisibility())") { row in
            guard let raw = row.text(at: 0) else { return }
            let media: [NativeMedia] = try decode(raw)
            for item in media {
                if let path = workspaceManagedMediaRelativePath(item.url) {
                    names[path] = item.name
                }
            }
        }
        return names
    }

    private func workspaceManagedMediaRelativePath(_ storedPath: String) -> String? {
        let normalized = storedPath.replacingOccurrences(of: "\\", with: "/")
        guard let range = normalized.range(of: "/media/") else { return nil }
        let components = normalized[range.upperBound...]
            .split(separator: "/", omittingEmptySubsequences: true)
        guard components.count == 2 else { return nil }
        return components.map(String.init).joined(separator: "/")
    }

    private func normalizedWorkspaceMoves(
        _ requestedMoves: [NativeWorkspaceResourceMove],
        root: URL
    ) throws -> [(sourcePath: String, destinationPath: String, source: URL, destination: URL)] {
        let topLevelSources = try normalizedTopLevelWorkspacePaths(
            requestedMoves.map(\.sourceRelativePath)
        )
        let requestedBySource = requestedMoves.reduce(into: [String: String]()) { result, move in
            result[normalizedWorkspacePath(move.sourceRelativePath)] = move.destinationRelativePath
        }
        var results: [(String, String, URL, URL)] = []
        var destinations = Set<String>()

        for sourcePath in topLevelSources {
            guard let requestedDestination = requestedBySource[sourcePath] else { continue }
            let destinationPath = try validatedWorkspacePath(requestedDestination)
            guard sourcePath != destinationPath else { continue }
            let source = root.appendingPathComponent(sourcePath).standardizedFileURL
            let destination = root.appendingPathComponent(destinationPath).standardizedFileURL
            let resolvedSource = source.resolvingSymlinksInPath()
            let resolvedDestinationParent = destination.deletingLastPathComponent()
                .resolvingSymlinksInPath()
            guard Self.workspaceURL(source, isInside: root),
                  Self.workspaceURL(destination, isInside: root),
                  Self.workspaceURL(resolvedSource, isInside: root),
                  Self.workspaceURL(resolvedDestinationParent, isInside: root) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("资源路径超出资料库"))
            }
            let values = try? source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink != true,
                  values?.isDirectory == true || values?.isRegularFile == true else {
                throw NativeStoreError.notFound
            }
            if values?.isDirectory == true,
               destinationPath.hasPrefix(sourcePath + "/") {
                throw NativeStoreError.fileSystem(NativeLocalization.text("不能把文件夹移动到其自身内部"))
            }
            if values?.isDirectory == true {
                try validateWorkspaceDirectoryMove(source: source, destinationPath: destinationPath)
            } else {
                _ = try NativeArticleDirectoryPolicy.validatedFolderPath(
                    destinationPath.split(separator: "/").dropLast().joined(separator: "/"),
                    allowsRoot: true
                )
                if ["md", "html"].contains(source.pathExtension.lowercased()) {
                    try NativeArticleDirectoryPolicy.validateArticlePath(destinationPath)
                    guard source.pathExtension.caseInsensitiveCompare(destination.pathExtension) == .orderedSame else {
                        throw NativeStoreError.fileSystem(NativeLocalization.text("文章文件必须保留原扩展名。"))
                    }
                }
            }
            guard destinations.insert(destinationPath).inserted else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("多个资源将产生同一个目标路径"))
            }
            guard !FileManager.default.fileExists(atPath: destination.path) else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("目标位置已存在“\(destination.lastPathComponent)”"))
            }
            results.append((sourcePath, destinationPath, source, destination))
        }
        return results
    }

    /// Validate the entire subtree before any move in the batch changes disk.
    private func validateWorkspaceDirectoryMove(source: URL, destinationPath: String) throws {
        _ = try NativeArticleDirectoryPolicy.validatedFolderPath(destinationPath)
        var enumerationError: Error?
        guard let enumerator = FileManager.default.enumerator(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
            options: [.skipsHiddenFiles],
            errorHandler: { _, error in
                enumerationError = error
                return false
            }
        ) else { throw NativeStoreError.fileSystem(NativeLocalization.text("无法读取待移动目录。")) }
        for case let child as URL in enumerator {
            let values = try child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if values.isSymbolicLink == true {
                enumerator.skipDescendants()
                continue
            }
            guard values.isDirectory == true else { continue }
            // Enumerator URLs may use a different /var vs /private/var alias.
            // Its relative level avoids deriving depth from absolute strings.
            guard NativeArticleDirectoryPolicy.depth(of: destinationPath) + enumerator.level
                    <= NativeArticleDirectoryPolicy.maximumDepth else {
                throw NativeStoreError.fileSystem(NativeLocalization.text("移动后子目录“\(child.lastPathComponent)”将超过 5 级。"))
            }
        }
        if let enumerationError { throw enumerationError }
    }

    private func normalizedTopLevelWorkspacePaths(_ requestedPaths: [String]) throws -> [String] {
        let paths = try Set(requestedPaths.map(validatedWorkspacePath)).sorted {
            let leftDepth = $0.split(separator: "/").count
            let rightDepth = $1.split(separator: "/").count
            if leftDepth != rightDepth { return leftDepth < rightDepth }
            return $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
        }
        var selected: [String] = []
        for path in paths where !selected.contains(where: { path.hasPrefix($0 + "/") }) {
            selected.append(path)
        }
        return selected
    }

    private func validatedWorkspacePath(_ rawPath: String) throws -> String {
        var value = rawPath.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasPrefix("/") { value.removeFirst() }
        while value.hasSuffix("/") { value.removeLast() }
        let segments = value.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !segments.isEmpty,
              segments.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && !$0.hasPrefix(".") }) else {
            throw NativeStoreError.fileSystem(NativeLocalization.text("资源相对路径无效"))
        }
        return segments.joined(separator: "/").precomposedStringWithCanonicalMapping
    }

    private func normalizedWorkspacePath(_ rawPath: String) -> String {
        rawPath.replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            .precomposedStringWithCanonicalMapping
    }

    private static func workspaceURL(_ url: URL, isInside root: URL) -> Bool {
        let rootPath = root.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return path == rootPath || path.hasPrefix(rootPath + "/")
    }

    private func removeEmptyWorkspaceParents(startingAt start: URL, root: URL) {
        var directory = start.standardizedFileURL
        while directory.path != root.path, Self.workspaceURL(directory, isInside: root) {
            guard let contents = try? FileManager.default.contentsOfDirectory(atPath: directory.path),
                  contents.isEmpty else { return }
            try? FileManager.default.removeItem(at: directory)
            directory.deleteLastPathComponent()
        }
    }
}
