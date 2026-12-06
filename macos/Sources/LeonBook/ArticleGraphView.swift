import SwiftUI

struct ArticleGraphView: View {
    @Environment(\.nativeAppPalette) private var appPalette

    @ObservedObject var model: NativeAppModel
    @ObservedObject var pageState: NativeArticleGraphPageState

    private var presentation: NativeArticleGraphPresentation {
        model.articleGraphPresentation(
            query: NativeArticleGraphQuery(
                searchText: pageState.searchText,
                status: pageState.statusFilter,
                includesOrphans: pageState.includesOrphans,
                nodeLimit: pageState.nodeLimit
            )
        )
    }

    private func highlightedPath(in presentation: NativeArticleGraphPresentation) -> NativeArticleGraphPath? {
        guard let sourceSlug = pageState.pathStartSlug,
              let destinationSlug = pageState.pathDestinationSlug else {
            return nil
        }
        return presentation.shortestPath(from: sourceSlug, to: destinationSlug)
    }

    var body: some View {
        let presentation = presentation
        let projection = presentation.projection
        let graph = projection.graph
        let highlightedPath = highlightedPath(in: presentation)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("文章关系图", nativeIcon: "point.3.connected.trianglepath.dotted", iconSize: 24)
                            .font(.title2.weight(.semibold))
                        Text("箭头从引用文章指向被引用文章；筛选和节点裁剪在绘制前完成。")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    graphSummary(projection)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button {
                        model.bookmarkGraph()
                    } label: {
                        Label(
                            LocalizedStringKey(model.isBookmarked(.graph) ? "取消收藏" : "收藏图谱"),
                            nativeIcon: "bookmark"
                        )
                        .foregroundStyle(model.isBookmarked(.graph) ? appPalette.accent : appPalette.textPrimary)
                    }
                }

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { graphFilters; Spacer(minLength: 8); zoomControls }
                    VStack(alignment: .leading, spacing: 10) { graphFilters; zoomControls }
                }
                .controlSize(.small)

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Label("最短路径", nativeIcon: "point.topleft.down.to.point.bottomright.curvepath", iconSize: 14)
                            .font(.callout.weight(.medium))

                        TextField("起始节点（标题、slug 或别名）", text: pathStartText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 180, idealWidth: 230, maxWidth: 280)

                        NativeIcon.image("arrow.right")
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)

                        TextField("目的节点（标题、slug 或别名）", text: pathDestinationText)
                            .textFieldStyle(.roundedBorder)
                            .frame(minWidth: 180, idealWidth: 230, maxWidth: 280)

                        Button("查找路径", action: findShortestPath)
                            .nativePrimaryButton()
                            .disabled(
                                pageState.pathStartText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                    || pageState.pathDestinationText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            )
                            .keyboardShortcut(.return, modifiers: [])

                        if pageState.pathFeedback != nil {
                            Button("清除", action: clearPathSearch)
                                .buttonStyle(.borderless)
                        }

                        Spacer(minLength: 8)
                    }
                    .controlSize(.small)

                    if let feedback = pageState.pathFeedback {
                        Text(feedback)
                            .font(.caption)
                            .foregroundStyle(highlightedPath == nil ? appPalette.accent : appPalette.textSecondary)
                            .lineLimit(2)
                            .accessibilityLabel(feedback)
                    } else {
                        Text("在当前可见图谱中沿箭头方向查找，支持唯一的部分匹配。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(22)

            Divider()

            if model.articleGraph.nodes.isEmpty && (model.isLoading || model.loadingOperations.contains(.graph)) {
                NativeLoadingPlaceholder(title: NativeLoadingOperations.Kind.graph.title)
            } else if model.articleGraph.nodes.isEmpty {
                EmptyState(
                    title: "还没有文章可显示",
                    message: model.isMarkdownSourceReadOnly ? "添加文章到源文件夹后，它们会显示在这里。" : "创建文章并使用 [[文章标题]] 建立引用后，关系图会自动更新。",
                    actionTitle: model.isMarkdownSourceReadOnly ? "刷新" : "新文章"
                ) {
                    if model.isMarkdownSourceReadOnly { model.executeCommand(.reload) }
                    else { model.newArticle() }
                }
            } else if graph.nodes.isEmpty {
                EmptyState(
                    title: "没有匹配的图谱节点",
                    message: "请放宽关键词或状态筛选，或重新显示孤立节点。",
                    actionTitle: "重置筛选",
                    action: pageState.resetFilters
                )
            } else {
                ScrollView([.horizontal, .vertical]) {
                    let canvasSize = ArticleGraphLayout.canvasSize(for: graph.nodes.count)
                    ArticleGraphCanvas(
                        graph: graph,
                        manualPositions: $pageState.nodePositions,
                        highlightedPath: highlightedPath,
                        onOpenArticle: model.openArticleLink
                    )
                        .frame(
                            width: canvasSize.width,
                            height: canvasSize.height
                        )
                        .scaleEffect(pageState.zoom, anchor: .topLeading)
                        .frame(
                            width: canvasSize.width * pageState.zoom,
                            height: canvasSize.height * pageState.zoom,
                            alignment: .topLeading
                        )
                        .padding(36)
                }
                .background(appPalette.canvas)
            }
        }
        .onChange(of: graph) { _ in
            pageState.clearPathResult()
        }
    }

    private var graphFilters: some View {
        HStack(spacing: 10) {
            TextField("筛选标题、slug、标签或别名", text: $pageState.searchText)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 210, idealWidth: 280, maxWidth: 360)

            Picker("状态", selection: $pageState.statusFilter) {
                ForEach(NativeArticleGraphStatusFilter.allCases) { status in
                    Text(LocalizedStringKey(status.title)).tag(status)
                }
            }
            .pickerStyle(.menu)
            .fixedSize()

            Toggle("显示孤立节点", isOn: $pageState.includesOrphans)
                .toggleStyle(.checkbox)
                .fixedSize()

            Picker("节点上限", selection: $pageState.nodeLimit) {
                Text("50 节点").tag(50)
                Text("100 节点").tag(100)
                Text("200 节点").tag(200)
                Text("500 节点").tag(500)
            }
            .pickerStyle(.menu)
            .fixedSize()
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 10) {
            Button(action: pageState.zoomOut) {
                NativeIcon.image("minus.magnifyingglass")
            }
            .accessibilityLabel("缩小")
            .disabled(pageState.zoom <= 0.5)
            Slider(value: $pageState.zoom, in: 0.5...1.8, step: 0.1)
                .accessibilityLabel("缩放")
                .frame(width: 110)
            Text("\(Int((pageState.zoom * 100).rounded()))%")
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 42, alignment: .trailing)
            Button(action: pageState.zoomIn) {
                NativeIcon.image("plus.magnifyingglass")
            }
            .accessibilityLabel("放大")
            .disabled(pageState.zoom >= 1.8)
            Button("重置", action: pageState.resetView)
                .buttonStyle(.borderless)
        }
    }

    private func graphSummary(_ projection: NativeArticleGraphProjection) -> Text {
        let graph = projection.graph
        var value = Text(NativeLocalization.text("\(graph.nodes.count) / \(projection.matchingNodeCount) 篇 · \(graph.edges.count) 条引用"))
        if projection.isClipped {
            value = value + Text(NativeLocalization.text(" · 已裁剪 \(projection.clippedNodeCount) 篇"))
        }
        return value
    }

    private var pathStartText: Binding<String> {
        Binding(
            get: { pageState.pathStartText },
            set: {
                pageState.pathStartText = $0
                pageState.clearPathResult()
            }
        )
    }

    private var pathDestinationText: Binding<String> {
        Binding(
            get: { pageState.pathDestinationText },
            set: {
                pageState.pathDestinationText = $0
                pageState.clearPathResult()
            }
        )
    }

    private func findShortestPath() {
        let presentation = presentation
        let graph = presentation.projection.graph
        let sourceMatches = matchingArticles(for: pageState.pathStartText, in: graph)
        guard let source = uniqueArticle(
            from: sourceMatches,
            role: "起始",
            query: pageState.pathStartText
        ) else { return }

        let destinationMatches = matchingArticles(for: pageState.pathDestinationText, in: graph)
        guard let destination = uniqueArticle(
            from: destinationMatches,
            role: "目的",
            query: pageState.pathDestinationText
        ) else { return }

        guard let path = presentation.shortestPath(from: source.slug, to: destination.slug) else {
            pageState.showPathError(NativeLocalization.text("当前可见图谱中不存在从“\(source.title)”到“\(destination.title)”的有向路径。"))
            return
        }

        let route = compactPathDescription(path.nodes.map(\.title))
        pageState.showPath(
            from: source.slug,
            to: destination.slug,
            feedback: NativeLocalization.text("最短路径：\(route) · \(path.hopCount) 跳")
        )
    }

    private func matchingArticles(for query: String, in graph: NativeArticleGraph) -> [NativeArticleSummary] {
        let normalizedQuery = normalizedNodeQuery(query)
        guard !normalizedQuery.isEmpty else { return [] }

        if let slugMatch = graph.nodes.first(where: {
            normalizedNodeQuery($0.slug) == normalizedQuery
        }) {
            return [slugMatch]
        }

        let exactNameMatches = graph.nodes.filter { article in
            normalizedNodeQuery(article.title) == normalizedQuery
                || article.aliases.contains { normalizedNodeQuery($0) == normalizedQuery }
        }
        if !exactNameMatches.isEmpty { return exactNameMatches }

        return graph.nodes.filter { article in
            ([article.title, article.slug] + article.aliases)
                .map(normalizedNodeQuery)
                .contains { $0.contains(normalizedQuery) }
        }
        .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private func uniqueArticle(
        from matches: [NativeArticleSummary],
        role: String,
        query: String
    ) -> NativeArticleSummary? {
        guard !matches.isEmpty else {
            pageState.showPathError(NativeLocalization.text("当前可见图谱中找不到\(NativeLocalization.string(role, language: NativeLocalization.currentLanguage))节点“\(query.trimmingCharacters(in: .whitespacesAndNewlines))”。"))
            return nil
        }
        guard matches.count == 1 else {
            let examples = matches.prefix(3).map { "\($0.title)（\($0.slug)）" }.joined(separator: "、")
            pageState.showPathError(NativeLocalization.text("\(NativeLocalization.string(role, language: NativeLocalization.currentLanguage))节点匹配到多个结果：\(examples)。请改用准确的 slug。"))
            return nil
        }
        return matches[0]
    }

    private func normalizedNodeQuery(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines)
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .lowercased(with: .current)
    }

    private func compactPathDescription(_ titles: [String]) -> String {
        guard titles.count > 7 else { return titles.joined(separator: " → ") }
        return (Array(titles.prefix(4)) + ["…"] + Array(titles.suffix(2))).joined(separator: " → ")
    }

    private func clearPathSearch() {
        pageState.pathStartText = ""
        pageState.pathDestinationText = ""
        pageState.clearPathResult()
    }
}

private struct ArticleGraphCanvas: View {
    let graph: NativeArticleGraph
    @Binding var manualPositions: [String: CGPoint]
    let highlightedPath: NativeArticleGraphPath?
    let onOpenArticle: (String) -> Void
    @State private var dragOrigins: [String: CGPoint] = [:]
    @State private var activeDragPositions: [String: CGPoint] = [:]
    @State private var suppressOpenSlugs: Set<String> = []

    private static let coordinateSpaceName = "article-graph-canvas"

    var body: some View {
        GeometryReader { proxy in
            let effectiveManualPositions = activeDragPositions.isEmpty
                ? manualPositions
                : manualPositions.merging(activeDragPositions) { _, active in active }
            let positions = ArticleGraphLayout.resolvedPositions(
                for: graph.nodes,
                in: proxy.size,
                manualPositions: effectiveManualPositions
            )
            let highlightedEdges = Set(highlightedPath?.edges ?? [])
            let highlightedNodeSlugs = Set(highlightedPath?.nodes.map(\.slug) ?? [])
            let hasHighlightedPath = highlightedPath != nil

            ZStack {
                Canvas { context, _ in
                    var baseLines = Path()
                    var baseArrows = Path()
                    var highlightedLines = Path()
                    var highlightedArrows = Path()

                    for edge in graph.edges {
                        guard let source = positions[edge.sourceSlug],
                              let target = positions[edge.targetSlug] else {
                            continue
                        }
                        if highlightedEdges.contains(edge) {
                            append(edge: edge, from: source, to: target, lines: &highlightedLines, arrows: &highlightedArrows)
                        } else {
                            append(edge: edge, from: source, to: target, lines: &baseLines, arrows: &baseArrows)
                        }
                    }

                    let baseStyle: ArticleGraphEdgeStyle = hasHighlightedPath ? .dimmed : .standard
                    drawBatch(lines: baseLines, arrows: baseArrows, style: baseStyle, in: &context)
                    drawBatch(lines: highlightedLines, arrows: highlightedArrows, style: .highlighted, in: &context)
                }

                ForEach(graph.nodes) { article in
                    if let position = positions[article.slug] {
                        ArticleGraphNode(
                            article: article,
                            pathRole: pathRole(for: article.slug, highlightedNodeSlugs: highlightedNodeSlugs),
                            isDimmed: hasHighlightedPath && !highlightedNodeSlugs.contains(article.slug)
                        ) {
                            guard !suppressOpenSlugs.contains(article.slug) else { return }
                            onOpenArticle(article.slug)
                        }
                        .position(position)
                        .highPriorityGesture(
                            nodeDragGesture(
                                slug: article.slug,
                                position: position,
                                canvasSize: proxy.size
                            )
                        )
                    }
                }
            }
            .coordinateSpace(name: Self.coordinateSpaceName)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(NativeLocalization.text("文章关系图，共 \(graph.nodes.count) 个文章节点和 \(graph.edges.count) 条引用连线"))
        }
    }

    private func nodeDragGesture(
        slug: String,
        position: CGPoint,
        canvasSize: CGSize
    ) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named(Self.coordinateSpaceName))
            .onChanged { value in
                let origin = dragOrigins[slug] ?? position
                if dragOrigins[slug] == nil {
                    dragOrigins[slug] = origin
                    suppressOpenSlugs.insert(slug)
                }
                activeDragPositions[slug] = ArticleGraphLayout.clampedPosition(
                    CGPoint(
                        x: origin.x + value.translation.width,
                        y: origin.y + value.translation.height
                    ),
                    in: canvasSize
                )
            }
            .onEnded { _ in
                if let finalPosition = activeDragPositions.removeValue(forKey: slug) {
                    manualPositions[slug] = finalPosition
                }
                dragOrigins.removeValue(forKey: slug)
                DispatchQueue.main.async {
                    suppressOpenSlugs.remove(slug)
                }
            }
    }

    private func drawBatch(
        lines: Path,
        arrows: Path,
        style: ArticleGraphEdgeStyle,
        in context: inout GraphicsContext
    ) {
        guard !lines.isEmpty || !arrows.isEmpty else { return }
        let lineColor: Color
        let lineWidth: CGFloat
        switch style {
        case .standard:
            lineColor = Color.secondary.opacity(0.56)
            lineWidth = 1.3
        case .dimmed:
            lineColor = Color.secondary.opacity(0.16)
            lineWidth = 1
        case .highlighted:
            lineColor = Color.accentColor.opacity(0.95)
            lineWidth = 3
        }
        if !lines.isEmpty {
            context.stroke(lines, with: .color(lineColor), lineWidth: lineWidth)
        }
        if !arrows.isEmpty {
            context.fill(arrows, with: .color(lineColor))
        }
    }

    private func append(
        edge: NativeArticleGraphEdge,
        from source: CGPoint,
        to target: CGPoint,
        lines: inout Path,
        arrows: inout Path
    ) {
        guard edge.sourceSlug != edge.targetSlug else {
            let loopCenter = CGPoint(
                x: source.x + ArticleGraphLayout.nodeSize.width * 0.33,
                y: source.y - ArticleGraphLayout.nodeSize.height * 0.42
            )
            let loopRect = CGRect(x: loopCenter.x - 17, y: loopCenter.y - 17, width: 34, height: 34)
            lines.addEllipse(in: loopRect)
            return
        }

        let delta = CGPoint(x: target.x - source.x, y: target.y - source.y)
        let distance = max(1, hypot(delta.x, delta.y))
        let direction = CGPoint(x: delta.x / distance, y: delta.y / distance)
        let nodeOffset = max(
            abs(direction.x) * ArticleGraphLayout.nodeSize.width / 2,
            abs(direction.y) * ArticleGraphLayout.nodeSize.height / 2
        ) + 6
        let start = CGPoint(x: source.x + direction.x * nodeOffset, y: source.y + direction.y * nodeOffset)
        let end = CGPoint(x: target.x - direction.x * nodeOffset, y: target.y - direction.y * nodeOffset)

        lines.move(to: start)
        lines.addLine(to: end)

        let arrowLength: CGFloat = 8
        let arrowHalfWidth: CGFloat = 4
        let arrowBase = CGPoint(x: end.x - direction.x * arrowLength, y: end.y - direction.y * arrowLength)
        let perpendicular = CGPoint(x: -direction.y, y: direction.x)
        arrows.move(to: end)
        arrows.addLine(to: CGPoint(
            x: arrowBase.x + perpendicular.x * arrowHalfWidth,
            y: arrowBase.y + perpendicular.y * arrowHalfWidth
        ))
        arrows.addLine(to: CGPoint(
            x: arrowBase.x - perpendicular.x * arrowHalfWidth,
            y: arrowBase.y - perpendicular.y * arrowHalfWidth
        ))
        arrows.closeSubpath()
    }

    private func pathRole(for slug: String, highlightedNodeSlugs: Set<String>) -> ArticleGraphPathNodeRole? {
        guard let path = highlightedPath,
              let first = path.nodes.first?.slug,
              let last = path.nodes.last?.slug,
              highlightedNodeSlugs.contains(slug) else {
            return nil
        }
        if slug == first && slug == last { return .startAndDestination }
        if slug == first { return .start }
        if slug == last { return .destination }
        return .waypoint
    }
}

private enum ArticleGraphEdgeStyle {
    case standard
    case dimmed
    case highlighted
}

private enum ArticleGraphPathNodeRole {
    case start
    case waypoint
    case destination
    case startAndDestination

    var label: String {
        switch self {
        case .start: return "起点"
        case .waypoint: return "路径节点"
        case .destination: return "终点"
        case .startAndDestination: return "起点与终点"
        }
    }

    func color(in palette: NativeAppPalette) -> Color {
        switch self {
        case .start: return palette.accent
        case .waypoint: return palette.textSecondary
        case .destination: return palette.blue
        case .startAndDestination: return palette.deepBlue
        }
    }
}

private struct ArticleGraphNode: View {
    @Environment(\.nativeAppPalette) private var appPalette

    let article: NativeArticleSummary
    let pathRole: ArticleGraphPathNodeRole?
    let isDimmed: Bool
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 4) {
                Text(article.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(LocalizedStringKey(pathRole?.label ?? article.status.label))
                    .font(.caption)
                    .foregroundStyle(pathRole?.color(in: appPalette) ?? Color.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .frame(width: ArticleGraphLayout.nodeSize.width, height: ArticleGraphLayout.nodeSize.height, alignment: .leading)
            .background(nodeBackground, in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(nodeBorder, lineWidth: pathRole == nil ? 1 : 2.5)
            }
        }
        .buttonStyle(.plain)
        .opacity(isDimmed ? 0.42 : 1)
        .help(NativeLocalization.text("拖动调整位置；单击打开：\(article.title)"))
        .accessibilityLabel(NativeLocalization.text("打开文章：\(article.title)，\(NativeLocalization.string(article.status.label, language: NativeLocalization.currentLanguage))"))
    }

    private var nodeBackground: Color {
        if let pathRole { return pathRole.color(in: appPalette).opacity(0.18) }
        return article.status == .published ? appPalette.lightBlue : appPalette.surfaceSecondary
    }

    private var nodeBorder: Color {
        if let pathRole { return pathRole.color(in: appPalette).opacity(0.9) }
        return article.status == .published ? appPalette.blue.opacity(0.5) : appPalette.border
    }
}

enum ArticleGraphLayout {
    static let nodeSize = CGSize(width: 148, height: 66)
    private static let initialRadius: CGFloat = 130
    private static let ringSpacing: CGFloat = 142
    private static let nodeSpacing: CGFloat = 158

    static func canvasSize(for nodeCount: Int) -> CGSize {
        guard nodeCount > 1 else { return CGSize(width: 560, height: 460) }
        let radius = outerRadius(for: nodeCount)
        let side = max(640, radius * 2 + nodeSize.width + 120)
        return CGSize(width: side, height: side)
    }

    static func positions(for nodes: [NativeArticleSummary], in size: CGSize) -> [String: CGPoint] {
        guard nodes.count > 1 else {
            guard let article = nodes.first else { return [:] }
            return [article.slug: CGPoint(x: size.width / 2, y: size.height / 2)]
        }

        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        var positions: [String: CGPoint] = [:]
        var nodeIndex = 0
        var radius = initialRadius
        var ringIndex = 0

        while nodeIndex < nodes.count {
            let capacity = ringCapacity(at: radius)
            let count = min(capacity, nodes.count - nodeIndex)
            let phase = -Double.pi / 2 + (ringIndex.isMultiple(of: 2) ? 0 : Double.pi / Double(count))

            for offset in 0..<count {
                let angle = phase + Double(offset) * 2 * Double.pi / Double(count)
                let article = nodes[nodeIndex + offset]
                positions[article.slug] = CGPoint(
                    x: center.x + radius * CGFloat(cos(angle)),
                    y: center.y + radius * CGFloat(sin(angle))
                )
            }

            nodeIndex += count
            radius += ringSpacing
            ringIndex += 1
        }

        return positions
    }

    static func resolvedPositions(
        for nodes: [NativeArticleSummary],
        in size: CGSize,
        manualPositions: [String: CGPoint]
    ) -> [String: CGPoint] {
        var resolved = positions(for: nodes, in: size)
        for article in nodes {
            guard let manualPosition = manualPositions[article.slug] else { continue }
            resolved[article.slug] = clampedPosition(manualPosition, in: size)
        }
        return resolved
    }

    static func clampedPosition(_ position: CGPoint, in size: CGSize) -> CGPoint {
        let halfWidth = nodeSize.width / 2
        let halfHeight = nodeSize.height / 2
        return CGPoint(
            x: min(max(position.x, halfWidth), max(halfWidth, size.width - halfWidth)),
            y: min(max(position.y, halfHeight), max(halfHeight, size.height - halfHeight))
        )
    }

    private static func outerRadius(for nodeCount: Int) -> CGFloat {
        var remaining = nodeCount
        var radius = initialRadius
        while remaining > 0 {
            let capacity = ringCapacity(at: radius)
            remaining -= capacity
            if remaining <= 0 { return radius }
            radius += ringSpacing
        }
        return radius
    }

    private static func ringCapacity(at radius: CGFloat) -> Int {
        max(6, Int((2 * Double.pi * Double(radius)) / Double(nodeSpacing)))
    }
}
