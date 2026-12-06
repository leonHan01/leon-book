import SwiftUI

private struct MomentMediaScrollingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var momentMediaIsScrolling: Bool {
        get { self[MomentMediaScrollingKey.self] }
        set { self[MomentMediaScrollingKey.self] = newValue }
    }
}

/// One spacer and viewport observer per column, not one per historical post.
/// Only the visible slice participates in SwiftUI layout and media loading.
struct MomentVirtualColumn<Content: View>: View {
    let moments: [NativeMoment]
    @ViewBuilder let content: (NativeMoment, CGFloat) -> Content
    @StateObject private var viewport = MomentColumnViewport()

    var body: some View {
        let ids = moments.map(\.id)
        let layout = viewport.layout
        let visible = moments[min(layout.range.lowerBound, moments.count)..<min(layout.range.upperBound, moments.count)]
        Color.clear
            .frame(height: layout.totalHeight)
            .overlay(alignment: .topLeading) {
                VStack(spacing: MomentColumnViewport.spacing) {
                    ForEach(visible) { moment in
                        content(moment, layout.width)
                            .environment(\.momentMediaIsScrolling, viewport.isScrolling)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(NativeMediaSize { size in viewport.recordHeight(size.height, for: moment.id) })
                    }
                }
                .padding(.top, layout.topOffset)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .background(NativeMediaVisibility(onViewportChange: { rect in
                viewport.update(ids: ids, viewport: rect) {
                    moments.map { Self.estimatedHeight($0, width: rect.width) }
                }
            }, onScrollingChange: { viewport.setScrolling($0) }) { _ in })
    }

    private static func estimatedHeight(_ moment: NativeMoment, width: CGFloat) -> CGFloat {
        let contentWidth = max(1, width - 28)
        let imageCount = moment.imageAttachments.count
        let imageHeight = MomentMediaSizing.imageHeight(count: imageCount, width: width)
        let videoCount = moment.videoAttachments.count
        let audioCount = moment.audioAttachments.count
        let videoHeight = MomentMediaSizing.videoHeight(count: videoCount, width: contentWidth)
        let textLines = ceil(CGFloat(moment.text.count) / max(1, contentWidth / 14))
        let hasBody = !moment.text.isEmpty || !moment.tags.isEmpty || audioCount > 0 || videoCount > 0
        return 36 + (hasBody ? 28 : 0) + textLines * 21 + imageHeight + videoHeight
            + (moment.tags.isEmpty ? 0 : 32) + CGFloat(audioCount) * 100
    }
}

@MainActor
final class MomentColumnViewport: ObservableObject {
    static let spacing: CGFloat = 16

    struct Layout: Equatable {
        var range = 0..<0
        var topOffset: CGFloat = 0
        // A nonzero initial canvas lets the native observer report its width.
        var totalHeight: CGFloat = 1
        var width: CGFloat = 0
    }

    @Published private(set) var layout = Layout()
    @Published private(set) var isScrolling = false
    private var ids: [String] = []
    private var estimates: [CGFloat] = []
    private var measured: [String: CGFloat] = [:]
    private var offsets: [CGFloat] = [0]
    private var viewport = CGRect.zero
    private var measuredWidth: CGFloat = 0

    func setScrolling(_ scrolling: Bool) {
        if isScrolling != scrolling { isScrolling = scrolling }
    }

    func update(ids: [String], viewport: CGRect, estimates: () -> [CGFloat]) {
        guard viewport.width > 0 else { return }
        let widthChanged = abs(viewport.width - measuredWidth) > 0.5
        if widthChanged || ids != self.ids {
            if widthChanged {
                measured.removeAll()
                measuredWidth = viewport.width
            }
            else { measured = measured.filter { ids.contains($0.key) } }
            self.ids = ids
            self.estimates = estimates()
            rebuildOffsets()
        }
        self.viewport = viewport
        publishLayout()
    }

    func recordHeight(_ height: CGFloat, for id: String) {
        guard height > 0, ids.contains(id), abs(height - (measured[id] ?? 0)) > 0.5 else { return }
        measured[id] = height
        rebuildOffsets()
        publishLayout()
    }

    private func rebuildOffsets() {
        offsets = [0]
        for (index, id) in ids.enumerated() {
            offsets.append(offsets.last! + (measured[id] ?? estimates[index]) + Self.spacing)
        }
    }

    private func publishLayout() {
        let total = max(1, (offsets.last ?? 0) - Self.spacing)
        let range: Range<Int>
        if viewport.maxY <= 0 || viewport.minY >= total || ids.isEmpty {
            range = 0..<0
        } else {
            let first = max(0, upperBound(viewport.minY) - 1)
            let end = min(ids.count, upperBound(viewport.maxY))
            range = min(first, end)..<end
        }
        let next = Layout(range: range, topOffset: offsets[range.lowerBound], totalHeight: total, width: viewport.width)
        if next != layout { layout = next }
    }

    private func upperBound(_ y: CGFloat) -> Int {
        var lower = 0, upper = offsets.count
        while lower < upper {
            let middle = (lower + upper) / 2
            if offsets[middle] <= y { lower = middle + 1 }
            else { upper = middle }
        }
        return lower
    }
}

enum MomentMediaSizing {
    static let imageGap: CGFloat = 3
    static let singleImageRatio: CGFloat = 4.0 / 3.0
    static let singleImageMaxHeight: CGFloat = 400

    static func imageColumns(count: Int) -> Int {
        count == 4 ? 2 : min(max(count, 1), 3)
    }

    static func imageHeight(count: Int, width: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        if count == 1 { return min(width / singleImageRatio, singleImageMaxHeight) }
        let columns = imageColumns(count: count)
        let tile = max(1, (width - CGFloat(columns - 1) * imageGap) / CGFloat(columns))
        let rows = CGFloat((count + columns - 1) / columns)
        return rows * tile + (rows - 1) * imageGap
    }

    static func videoHeight(count: Int, width: CGFloat) -> CGFloat {
        guard count > 0 else { return 0 }
        return CGFloat(count) * (min(width, 840) * 9 / 16 + 22) + CGFloat(count - 1) * 10
    }
}
