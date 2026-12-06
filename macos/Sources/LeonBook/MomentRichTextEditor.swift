import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class MomentRichTextController: ObservableObject {
    private weak var textView: NSTextView?
    @Published private(set) var activeTagQuery: String?
    @Published private(set) var highlightColor: NativeMomentHighlightColor = .yellow

    func attach(to textView: NSTextView) {
        self.textView = textView
    }

    func focus() {
        guard let textView else { return }
        textView.window?.makeFirstResponder(textView)
    }

    func toggleBold() {
        guard let textView else { return }
        let range = textView.selectedRange()

        guard range.length > 0 else {
            let current = textView.typingAttributes[.font] as? NSFont ?? .systemFont(ofSize: 16)
            let bold = current.fontDescriptor.symbolicTraits.contains(.bold)
            textView.typingAttributes[.font] = convertedFont(current, bold: !bold)
            return
        }

        guard let storage = textView.textStorage else { return }
        var selectionIsBold = true
        storage.enumerateAttribute(.font, in: range) { value, _, _ in
            let font = value as? NSFont ?? .systemFont(ofSize: 16)
            if !font.fontDescriptor.symbolicTraits.contains(.bold) {
                selectionIsBold = false
            }
        }
        var fontUpdates: [(NSRange, NSFont)] = []
        storage.enumerateAttribute(.font, in: range) { value, subrange, _ in
            let font = value as? NSFont ?? .systemFont(ofSize: 16)
            fontUpdates.append((subrange, convertedFont(font, bold: !selectionIsBold)))
        }
        for (subrange, font) in fontUpdates {
            storage.addAttribute(.font, value: font, range: subrange)
        }
        textView.didChangeText()
    }

    func apply(color: NativeMomentTextColor?) {
        guard let textView else { return }
        let range = textView.selectedRange()
        let nsColor = color?.nsColor ?? .labelColor

        guard range.length > 0 else {
            textView.typingAttributes[.foregroundColor] = nsColor
            return
        }

        textView.textStorage?.addAttribute(.foregroundColor, value: nsColor, range: range)
        textView.didChangeText()
    }

    func toggleHighlight() {
        guard let textView else { return }
        let range = textView.selectedRange()
        guard range.length > 0, let storage = textView.textStorage else {
            let isHighlighted = MomentTextRuns.isHighlighted(textView.typingAttributes)
            apply(highlight: isHighlighted ? nil : highlightColor)
            return
        }
        var allHighlighted = true
        storage.enumerateAttributes(in: range) { attributes, _, _ in
            if !MomentTextRuns.isHighlighted(attributes) { allHighlighted = false }
        }
        apply(highlight: allHighlighted ? nil : highlightColor)
    }

    func apply(highlight color: NativeMomentHighlightColor?) {
        guard let textView else { return }
        if let color { highlightColor = color }
        let range = textView.selectedRange()
        if range.length == 0 {
            for key in [NSAttributedString.Key.backgroundColor, .momentHighlighted, .momentHighlightColor] {
                textView.typingAttributes.removeValue(forKey: key)
            }
            if let color {
                textView.typingAttributes.merge(MomentTextRuns.highlightAttributes(for: color)) { _, next in next }
            }
        } else if let storage = textView.textStorage {
            for key in [NSAttributedString.Key.backgroundColor, .momentHighlighted, .momentHighlightColor] {
                storage.removeAttribute(key, range: range)
            }
            if let color { storage.addAttributes(MomentTextRuns.highlightAttributes(for: color), range: range) }
            textView.didChangeText()
        }
        textView.window?.makeFirstResponder(textView)
    }

    func completeTagSuggestion(_ tag: String) {
        guard let textView,
              let context = tagContext(in: textView.string, selectedRange: textView.selectedRange()) else {
            return
        }

        let replacement = "#\(tag) "
        let attributes: [NSAttributedString.Key: Any]
        if let storage = textView.textStorage, storage.length > 0 {
            attributes = storage.attributes(at: min(context.range.location, storage.length - 1), effectiveRange: nil)
        } else {
            attributes = textView.typingAttributes
        }

        guard textView.shouldChangeText(in: context.range, replacementString: replacement) else { return }
        textView.textStorage?.replaceCharacters(
            in: context.range,
            with: NSAttributedString(string: replacement, attributes: attributes)
        )
        let cursor = context.range.location + (replacement as NSString).length
        textView.setSelectedRange(NSRange(location: cursor, length: 0))
        textView.didChangeText()
        activeTagQuery = nil
        textView.window?.makeFirstResponder(textView)
    }

    func dismissTagSuggestions() {
        activeTagQuery = nil
    }

    fileprivate func updateTagQuery(from textView: NSTextView) {
        activeTagQuery = tagContext(in: textView.string, selectedRange: textView.selectedRange())?.query
    }

    private func tagContext(in text: String, selectedRange: NSRange) -> (range: NSRange, query: String)? {
        guard selectedRange.length == 0 else { return nil }
        let source = text as NSString
        guard selectedRange.location <= source.length else { return nil }
        let prefix = source.substring(to: selectedRange.location) as NSString
        let hashLocations = [
            prefix.range(of: "#", options: .backwards).location,
            prefix.range(of: "＃", options: .backwards).location,
        ].filter { $0 != NSNotFound }
        guard let hashLocation = hashLocations.max() else { return nil }

        let query = source.substring(
            with: NSRange(location: hashLocation + 1, length: selectedRange.location - hashLocation - 1)
        )
        guard !query.contains(where: { $0.isWhitespace || isTagTerminator($0) }) else { return nil }
        return (NSRange(location: hashLocation, length: selectedRange.location - hashLocation), query)
    }

    private func isTagTerminator(_ character: Character) -> Bool {
        let terminators = CharacterSet(charactersIn: ",，.。!！?？;；:：、()（）[]【】{}<>《》\"“”'‘’")
        return character.unicodeScalars.allSatisfy(terminators.contains)
    }

    private func convertedFont(_ font: NSFont, bold: Bool) -> NSFont {
        let manager = NSFontManager.shared
        return bold
            ? manager.convert(font, toHaveTrait: .boldFontMask)
            : manager.convert(font, toNotHaveTrait: .boldFontMask)
    }
}

struct MomentRichTextEditor: NSViewRepresentable {
    @Environment(\.nativeAppPalette) private var appPalette

    @Binding var text: String
    @Binding var textRuns: [NativeMomentTextRun]
    let controller: MomentRichTextController
    let onPasteImages: ([NSImage]) -> Void
    var onDropVideos: (([URL]) -> Void)? = nil
    var maximumLength = NativeMoment.maximumTextLength
    var removesBlankLines = false

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true

        let textView = MomentTextView()
        textView.allowsUndo = true
        textView.autoresizingMask = [.width]
        textView.backgroundColor = NSColor(appPalette.surface)
        textView.delegate = context.coordinator
        textView.font = .systemFont(ofSize: 16, weight: .regular)
        textView.isHorizontallyResizable = false
        textView.isRichText = true
        textView.isVerticallyResizable = true
        textView.importsGraphics = false
        textView.textColor = .labelColor
        textView.typingAttributes = MomentTextRuns.defaultAttributes
        textView.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainerInset = NSSize(width: 12, height: 14)
        textView.textContainer?.lineFragmentPadding = 4
        textView.textContainer?.widthTracksTextView = true
        textView.registerForDraggedTypes([.fileURL, .png, .tiff])
        context.coordinator.synchronizeText(in: textView)
        textView.onPasteImages = { [weak coordinator = context.coordinator] images in
            coordinator?.parent.onPasteImages(images)
        }
        textView.onDropVideos = { [weak coordinator = context.coordinator] urls in
            coordinator?.parent.onDropVideos?(urls)
        }
        textView.acceptsVideoDrops = onDropVideos != nil
        controller.attach(to: textView)

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? MomentTextView else { return }
        textView.acceptsVideoDrops = onDropVideos != nil
        controller.attach(to: textView)
        textView.backgroundColor = NSColor(appPalette.surface)
        textView.insertionPointColor = appPalette.nsColor(.accent)

        context.coordinator.synchronizeText(in: textView)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        private static let blankLine = try! NSRegularExpression(pattern: #"(?m)^[^\S\r\n]*\r?\n"#)
        var parent: MomentRichTextEditor
        private var applyingShortcut = false
        private var pendingInsertion: String?
        private var synchronizedText: String?
        private var synchronizedRuns: [NativeMomentTextRun] = []
        private var isPublishingChanges = false
        private var isApplyingExternalText = false

        init(parent: MomentRichTextEditor) {
            self.parent = parent
        }

        func synchronizeText(in textView: NSTextView) {
            guard !isPublishingChanges else { return }
            let text = parent.text, runs = parent.textRuns
            guard synchronizedText != text || synchronizedRuns != runs else { return }
            isApplyingExternalText = true
            defer { isApplyingExternalText = false }
            if textView.hasMarkedText() { textView.unmarkText() }
            pendingInsertion = nil
            synchronizedText = text
            synchronizedRuns = runs
            textView.textStorage?.setAttributedString(MomentTextRuns.attributedString(text: text, runs: runs))
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            guard !applyingShortcut, !isApplyingExternalText else { return }
            let insertion = pendingInsertion
            pendingInsertion = nil
            if insertion != nil, !textView.hasMarkedText(), textView.undoManager?.isUndoing != true,
               textView.undoManager?.isRedoing != true {
                applyingShortcut = true
                if parent.removesBlankLines { removeBlankLines(in: textView) }
                MomentMarkdownInput.convert(in: textView)
                if insertion == "\n" { MomentMarkdownInput.resetParagraphTyping(in: textView) }
                applyingShortcut = false
            }
            let text = textView.string
            let runs = MomentTextRuns.runs(from: textView.attributedString())
            // The next SwiftUI update echoes this native edit. Remember it before
            // publishing either binding so it need not read the attributed text again.
            synchronizedText = text
            synchronizedRuns = runs
            isPublishingChanges = true
            parent.text = text
            parent.textRuns = runs
            isPublishingChanges = false
            parent.controller.updateTagQuery(from: textView)
        }

        private func removeBlankLines(in textView: NSTextView) {
            let text = textView.string as NSString
            let matches = Self.blankLine.matches(in: text as String, range: NSRange(location: 0, length: text.length))
            guard !matches.isEmpty else { return }
            let selection = textView.selectedRange()
            func adjusted(_ position: Int) -> Int {
                position - matches.reduce(0) { removed, match in
                    removed + min(max(position - match.range.location, 0), match.range.length)
                }
            }
            for match in matches.reversed() {
                textView.insertText("", replacementRange: match.range)
            }
            let start = adjusted(selection.location)
            let end = adjusted(NSMaxRange(selection))
            textView.setSelectedRange(NSRange(location: start, length: end - start))
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.controller.updateTagQuery(from: textView)
        }

        func textView(
            _ textView: NSTextView,
            shouldChangeTextIn affectedCharRange: NSRange,
            replacementString: String?
        ) -> Bool {
            let replacementLength = ((replacementString ?? "") as NSString).length
            let currentLength = (textView.string as NSString).length
            let allowed = currentLength - affectedCharRange.length + replacementLength <= parent.maximumLength
            if allowed, !applyingShortcut { pendingInsertion = replacementString }
            return allowed
        }
    }
}

final class MomentTextView: NSTextView {
    private static let imageTypeIdentifiers = Set(NSImage.imageTypes)
    var onPasteImages: (([NSImage]) -> Void)?
    var onDropVideos: (([URL]) -> Void)?
    var acceptsVideoDrops = false
    private var dragAcceptance: (name: NSPasteboard.Name, changeCount: Int, acceptsVideo: Bool, operation: NSDragOperation)?

    override var readablePasteboardTypes: [NSPasteboard.PasteboardType] {
        var types = super.readablePasteboardTypes
        for imageType in [.png, .tiff, .fileURL] as [NSPasteboard.PasteboardType] where !types.contains(imageType) {
            types.append(imageType)
        }
        return types
    }

    override func paste(_ sender: Any?) {
        if insertPastedImages(from: .general) { return }
        super.paste(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        if insertPastedImages(from: .general) { return }
        super.pasteAsPlainText(sender)
    }

    override func readSelection(
        from pasteboard: NSPasteboard,
        type: NSPasteboard.PasteboardType
    ) -> Bool {
        if insertPastedImages(from: pasteboard) { return true }
        return super.readSelection(from: pasteboard, type: type)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dragOperation(for: sender.draggingPasteboard)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    func dragOperation(for pasteboard: NSPasteboard) -> NSDragOperation {
        if let cached = dragAcceptance, cached.name == pasteboard.name,
           cached.changeCount == pasteboard.changeCount, cached.acceptsVideo == acceptsVideoDrops {
            return cached.operation
        }
        // Hover only examines metadata. Reading an NSImage here loads its payload
        // on every draggingUpdated callback, even if the user never drops it.
        let types = pasteboard.pasteboardItems?.flatMap(\.types) ?? pasteboard.types ?? []
        let hasImageType = types.contains { type in
            UTType(type.rawValue).map(Self.isImageType) == true
        }
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = hasImageType ? [] : pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        let hasMediaURL = urls.contains { url in
            // Extensionless/unknown files may still be readable images. Validate
            // their contents on drop, without opening them during hover.
            guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return true }
            if type.isDynamic { return true }
            return Self.isImageType(type) || (acceptsVideoDrops && type.conforms(to: .movie))
        }
        let operation: NSDragOperation = hasImageType || hasMediaURL ? .copy : []
        dragAcceptance = (pasteboard.name, pasteboard.changeCount, acceptsVideoDrops, operation)
        return operation
    }

    private static func isImageType(_ type: UTType) -> Bool {
        // NSImage also accepts formats such as PDF that do not conform to public.image.
        type.conforms(to: .image) || imageTypeIdentifiers.contains(type.identifier)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let videos = videoURLs(from: sender.draggingPasteboard)
        if acceptsVideoDrops && !videos.isEmpty {
            onDropVideos?(videos)
            return true
        }
        guard insertPastedImages(from: sender.draggingPasteboard) else {
            return super.performDragOperation(sender)
        }
        return true
    }

    private func videoURLs(from pasteboard: NSPasteboard) -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.filter { url in
            url.pathExtension.caseInsensitiveCompare("mp4") == .orderedSame
                || UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true
        }
    }

    @discardableResult
    private func insertPastedImages(from pasteboard: NSPasteboard) -> Bool {
        let pastedImages = images(from: pasteboard)
        guard !pastedImages.isEmpty, let onPasteImages else { return false }
        onPasteImages(pastedImages)
        return true
    }

    private func images(from pasteboard: NSPasteboard) -> [NSImage] {
        if let image = pasteboard
            .readObjects(forClasses: [NSImage.self])?
            .compactMap({ $0 as? NSImage })
            .first {
            return [image]
        }

        var images: [NSImage] = []
        for item in pasteboard.pasteboardItems ?? [] {
            for type in item.types {
                guard let uniformType = UTType(type.rawValue),
                      uniformType.conforms(to: .image),
                      let data = item.data(forType: type),
                      let image = NSImage(data: data) else { continue }
                images.append(image)
                break
            }
        }
        if !images.isEmpty { return images }

        for type in [NSPasteboard.PasteboardType.png, .tiff] {
            if let data = pasteboard.data(forType: type), let image = NSImage(data: data) {
                images.append(image)
                break
            }
        }
        if !images.isEmpty { return images }

        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL] ?? []
        return urls.compactMap(NSImage.init(contentsOf:))
    }
}

enum MomentTextRuns {
    // Clipboard RTF/HTML can carry white, transparent or other page backgrounds.
    // Only an explicit editor action represents our persisted highlight.
    static let highlightAttributes = highlightAttributes(for: .yellow)

    static func highlightAttributes(for color: NativeMomentHighlightColor) -> [NSAttributedString.Key: Any] {
        [.backgroundColor: color.nsColor, .momentHighlighted: true, .momentHighlightColor: color.rawValue]
    }

    static func isHighlighted(_ attributes: [NSAttributedString.Key: Any]) -> Bool {
        attributes[.momentHighlighted] as? Bool == true && attributes[.backgroundColor] != nil
    }

    static func highlightColor(in attributes: [NSAttributedString.Key: Any]) -> NativeMomentHighlightColor? {
        guard isHighlighted(attributes) else { return nil }
        return (attributes[.momentHighlightColor] as? String).flatMap(NativeMomentHighlightColor.init(rawValue:)) ?? .yellow
    }

    static let defaultAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 16, weight: .regular),
        .foregroundColor: NSColor.labelColor,
    ]

    static func attributedString(text: String, runs: [NativeMomentTextRun]) -> NSAttributedString {
        let resolvedRuns = runs.map(\.text).joined() == text && !runs.isEmpty
            ? runs
            : [NativeMomentTextRun(text: text, bold: false, color: nil)]
        let result = NSMutableAttributedString()
        for run in resolvedRuns where !run.text.isEmpty {
            var attributes = defaultAttributes
            var font = run.code == true ? NSFont.monospacedSystemFont(ofSize: 16, weight: run.bold ? .bold : .regular)
                : NSFont.systemFont(ofSize: MomentMarkdownInput.fontSize(for: run.headingLevel), weight: run.bold ? .bold : .regular)
            if run.italic == true { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
            attributes[.font] = font
            attributes[.momentHeadingLevel] = run.headingLevel
            attributes[.momentCode] = run.code
            if run.strikethrough == true { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            attributes[.foregroundColor] = run.color?.nsColor ?? NSColor.labelColor
            if let color = run.resolvedHighlightColor {
                attributes.merge(highlightAttributes(for: color)) { _, next in next }
            }
            result.append(NSAttributedString(string: run.text, attributes: attributes))
        }
        return result
    }

    static func runs(from attributedText: NSAttributedString) -> [NativeMomentTextRun] {
        guard attributedText.length > 0 else { return [] }
        var result: [NativeMomentTextRun] = []
        attributedText.enumerateAttributes(
            in: NSRange(location: 0, length: attributedText.length),
            options: []
        ) { attributes, range, _ in
            let text = attributedText.attributedSubstring(from: range).string
            let font = attributes[.font] as? NSFont ?? .systemFont(ofSize: 16)
            let run = NativeMomentTextRun(
                text: text,
                bold: font.fontDescriptor.symbolicTraits.contains(.bold),
                color: NativeMomentTextColor.resolve(attributes[.foregroundColor] as? NSColor),
                highlighted: isHighlighted(attributes) ? true : nil,
                headingLevel: attributes[.momentHeadingLevel] as? Int,
                italic: font.fontDescriptor.symbolicTraits.contains(.italic) ? true : nil,
                strikethrough: (attributes[.strikethroughStyle] as? Int ?? 0) != 0 ? true : nil,
                code: attributes[.momentCode] as? Bool,
                highlightColor: highlightColor(in: attributes)
            )
            append(run, to: &result)
        }
        return result
    }

    private static func append(_ run: NativeMomentTextRun, to runs: inout [NativeMomentTextRun]) {
        guard !run.text.isEmpty else { return }
        guard let previous = runs.last,
              previous.hasSameStyle(as: run) else {
            runs.append(run)
            return
        }
        runs[runs.count - 1] = run.replacingText(previous.text + run.text)
    }
}

extension NativeMomentHighlightColor {
    var nsColor: NSColor {
        NSColor(srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
                green: CGFloat((rgb >> 8) & 0xff) / 255,
                blue: CGFloat(rgb & 0xff) / 255, alpha: 0.28)
    }
}

private extension NativeMomentTextColor {
    var nsColor: NSColor {
        switch self {
        case .red: return .systemRed
        case .orange: return .systemOrange
        case .green: return .systemGreen
        case .blue: return .systemBlue
        case .purple: return .systemPurple
        case .pink: return .systemPink
        }
    }

    static func resolve(_ color: NSColor?) -> NativeMomentTextColor? {
        guard let color,
              let source = color.usingColorSpace(.deviceRGB) else { return nil }
        return allCases.min { distance(from: source, to: $0.nsColor) < distance(from: source, to: $1.nsColor) }
            .flatMap { distance(from: source, to: $0.nsColor) < 0.02 ? $0 : nil }
    }

    private static func distance(from source: NSColor, to target: NSColor) -> CGFloat {
        guard let target = target.usingColorSpace(.deviceRGB) else { return .greatestFiniteMagnitude }
        let red = source.redComponent - target.redComponent
        let green = source.greenComponent - target.greenComponent
        let blue = source.blueComponent - target.blueComponent
        return red * red + green * green + blue * blue
    }
}
