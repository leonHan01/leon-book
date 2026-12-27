import AppKit
import LeonBookBackupModule
import SwiftUI

public struct NativeSettingsView: View {
    @ObservedObject var appearancePreferences = NativeAppearancePreferences.shared
    private var appPalette: NativeAppPalette { appearancePreferences.palette(system: systemColorScheme) }

    @ObservedObject var model: NativeAppModel
    @StateObject private var readingPreferences: NativeReadingPreferences
    @ObservedObject var languagePreferences: NativeLanguagePreferences
    @Environment(\.colorScheme) private var systemColorScheme
    @State private var visibleSnapshotCount = 12

    public init(model: NativeAppModel) {
        self.model = model
        _readingPreferences = StateObject(wrappedValue: NativeReadingPreferences())
        languagePreferences = .shared
    }

    init(
        model: NativeAppModel,
        readingPreferences: NativeReadingPreferences
    ) {
        self.model = model
        _readingPreferences = StateObject(wrappedValue: readingPreferences)
        languagePreferences = .shared
    }

    init(
        model: NativeAppModel,
        readingPreferences: NativeReadingPreferences,
        languagePreferences: NativeLanguagePreferences,
        appearancePreferences: NativeAppearancePreferences? = nil
    ) {
        self.model = model
        _readingPreferences = StateObject(wrappedValue: readingPreferences)
        self.languagePreferences = languagePreferences
        self.appearancePreferences = appearancePreferences ?? .shared
    }

    public var body: some View {
        Form {
            Section(NativeLocalization.text("通用")) {
                Picker("语言", selection: $languagePreferences.language) {
                    ForEach(NativeAppLanguage.allCases) { language in
                        Text(language.displayName).tag(language)
                    }
                }
                Text("语言更改会立即应用，并在下次启动时保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(NativeLocalization.text("外观与配色")) {
                Picker("外观", selection: $appearancePreferences.appearance) {
                    ForEach(NativeAppAppearance.allCases) { appearance in
                        Text(LocalizedStringKey(appearance.title)).tag(appearance)
                    }
                }
                .pickerStyle(.segmented)
                NativeThemePicker(selection: $appearancePreferences.theme, colorScheme: appPalette.colorScheme)
                Text("配色会立即应用到整个应用，并自动保留。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(NativeLocalization.text("用户与工作空间")) {
                LabeledContent(NativeLocalization.text("当前用户")) { Text(model.currentUser.name) }
                LabeledContent(NativeLocalization.text("用户数量")) { Text(NativeLocalization.text("\(model.users.count) 位")) }
                Text("用户之间的数据完全隔离；切换用户不会共享文章、草稿、媒体或创作活动。")
                    .foregroundStyle(.secondary)
            }

            Section(NativeLocalization.text("本地文件")) {
                LabeledContent(NativeLocalization.text("状态")) {
                    Label(LocalizedStringKey(model.storageReady ? "已连接" : "未连接"), nativeIcon: model.storageReady ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(model.storageReady ? appPalette.accent : Color.red)
                }
                LabeledContent(NativeLocalization.text("存储方式")) { Text("SQLite + 本地文件") }
                LabeledContent(NativeLocalization.text("数据目录")) { Text(model.dataDirectoryPath).textSelection(.enabled) }
            }

            NativeMobileSyncSettings(model: model)

            Section(NativeLocalization.text("邮件设置")) {
                EmailSettingsPanel(account: EmailAccountStore(scope: EmailAccountStore.scope(for: model.store.rootURL)))
                    .id(model.workspaceGeneration)
            }

            Section(NativeLocalization.text("AI 阅读设置")) {
                AIReadingSettingsPanel(account: AIReadingAccountStore(root: model.store.rootURL))
                    .id(model.workspaceGeneration)
            }

            Section(NativeLocalization.text("数据")) {
                Text("HTML 文章和媒体保存在本地文件中，SQLite 保存索引、评论、聊天记录等结构化数据。主动发送邮件或 AI 消息时，会将相关内容发送到所选服务。")
                    .foregroundStyle(.secondary)
                Button("在 Finder 中打开项目目录") {
                    NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: model.dataDirectoryPath)
                }
                Button("重新加载文章") { model.executeCommand(.reload) }
            }

            Section(NativeLocalization.text("阅读与编辑排版")) {
                typographySlider(
                    title: "正文字号",
                    value: $readingPreferences.profile.fontSize,
                    range: NativeReadingProfile.fontSizeRange,
                    step: 1,
                    suffix: "pt"
                )
                Picker("正文字体", selection: $readingPreferences.profile.bodyFont) {
                    ForEach(NativeReadingFontFamily.allCases) { font in
                        Text(LocalizedStringKey(font.title)).tag(font)
                    }
                }
                Picker("代码字体", selection: $readingPreferences.profile.codeFont) {
                    ForEach(NativeCodeFontFamily.allCases) { font in
                        Text(LocalizedStringKey(font.title)).tag(font)
                    }
                }
                Picker("阅读主题", selection: $readingPreferences.profile.theme) {
                    ForEach(NativeReadingTheme.allCases) { theme in
                        Text(LocalizedStringKey(theme.title)).tag(theme)
                    }
                }

                typographySlider(
                    title: "正文宽度",
                    value: $readingPreferences.profile.readingWidth,
                    range: 520...1_400,
                    step: 20,
                    suffix: "pt"
                )
                typographySlider(
                    title: "行距",
                    value: $readingPreferences.profile.lineSpacing,
                    range: 0...18,
                    step: 1,
                    suffix: "pt"
                )
                typographySlider(
                    title: "段距",
                    value: $readingPreferences.profile.paragraphSpacing,
                    range: 4...36,
                    step: 1,
                    suffix: "pt"
                )

                VStack(alignment: .leading, spacing: readingPreferences.typography.paragraphSpacing) {
                    Text("排版预览")
                        .font(readingPreferences.profile.bodyFont.swiftUIFont(
                            size: readingPreferences.typography.fontSize,
                            weight: .semibold
                        ))
                    Text("文字应当让内容呼吸，也让长时间阅读保持舒适。")
                        .font(readingPreferences.profile.bodyFont.swiftUIFont(
                            size: readingPreferences.typography.fontSize
                        ))
                        .lineSpacing(readingPreferences.typography.lineSpacing)
                    Text("let markdown = true")
                        .font(readingPreferences.profile.codeFont.swiftUIFont(
                            size: max(11, readingPreferences.typography.fontSize - 2)
                        ))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    readingPreferences.profile.theme.background(system: systemColorScheme, palette: appPalette),
                    in: RoundedRectangle(cornerRadius: 10)
                )
                .environment(
                    \.colorScheme,
                    readingPreferences.profile.theme.colorScheme(system: systemColorScheme)
                )

                Button("恢复默认排版") { readingPreferences.reset() }
            }

            Section(NativeLocalization.text("命令与快捷键")) {
                DisclosureGroup("管理命令与快捷键") {
                    NativeCommandSettingsPanel(model: model)
                }
            }

            Section(NativeLocalization.text("第一方模块")) {
                ForEach(model.firstPartyModules) { module in
                    Toggle(isOn: Binding(
                        get: { model.isFirstPartyModuleEnabled(module.id) },
                        set: { model.setFirstPartyModuleEnabled($0, moduleID: module.id) }
                    )) {
                        Label {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(LocalizedStringKey(module.name))
                                Text(LocalizedStringKey(module.summary))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } icon: {
                            NativeIcon.image(module.systemImage)
                        }
                    }
                    Text(NativeLocalization.text("权限：\(model.firstPartyPermissionLabels(module))"))
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                if let event = model.latestFirstPartyModuleEvent,
                   let module = model.firstPartyModules.first(where: { $0.id == event.moduleID }) {
                    LabeledContent(NativeLocalization.text("最近事件")) {
                        Text("\(module.name) · \(event.name)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text("停用后，该模块拥有的命令会从命令面板消失，直接入口也会经过同一权限门禁。模块状态保存在本机。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(NativeLocalization.text("声明式扩展")) {
                NativeDeclarativeExtensionSettingsPanel(model: model)
            }

            Section(NativeLocalization.text("文章格式")) {
                Label("HTML 富文本", nativeIcon: "textformat")
                Text("正文按段落保存为富文本块，可直接编辑文字样式、代码框、高亮框、列表和表格。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("在段落开头输入 / 呼出快捷操作，例如 /code、/callout、/h1、/task 和 /table。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.activeMarkdownWorkspaceMode.isMounted {
                    LabeledContent(NativeLocalization.text("原目录"), value: model.markdownSourceDirectoryPath)
                    Button("切回应用内资料库") { model.useNativeArticleLibrary() }
                }
            }

            Section(NativeLocalization.text("备份")) {
                LabeledContent(NativeLocalization.text("备份目录")) {
                    Group {
                        if model.backupDirectoryPath.isEmpty {
                            Text("未设置")
                        } else {
                            Text(model.backupDirectoryPath)
                        }
                    }
                        .textSelection(.enabled)
                }
                LabeledContent(NativeLocalization.text("状态")) {
                    HStack(spacing: 8) {
                        if model.isBackingUp { ProgressView().controlSize(.small) }
                        Text(LocalizedStringKey(model.backupStatus))
                    }
                }
                if !model.lastBackupPath.isEmpty {
                    LabeledContent(NativeLocalization.text("最新快照")) {
                        Text(model.lastBackupPath).textSelection(.enabled)
                    }
                }

                if !model.backupDirectoryPath.isEmpty {
                    DisclosureGroup("自动备份与保留策略") {
                        VStack(alignment: .leading, spacing: 12) {
                            Stepper(
                                value: Binding(
                                    get: { model.backupAutomaticIntervalHours },
                                    set: { model.updateBackupPolicy(automaticIntervalHours: $0) }
                                ),
                                in: 1...24
                            ) {
                                LabeledContent(NativeLocalization.text("最短自动备份间隔")) {
                                    Text(NativeLocalization.text("\(model.backupAutomaticIntervalHours) 小时"))
                                }
                            }
                            Stepper(
                                value: Binding(
                                    get: { model.backupRetentionDays },
                                    set: { model.updateBackupPolicy(retentionDays: $0) }
                                ),
                                in: 7...365,
                                step: 7
                            ) {
                                LabeledContent(NativeLocalization.text("最长保留时间")) {
                                    Text(NativeLocalization.text("\(model.backupRetentionDays) 天"))
                                }
                            }
                            Stepper(
                                value: Binding(
                                    get: { model.backupMaximumSnapshotCount },
                                    set: { model.updateBackupPolicy(maximumSnapshotCount: $0) }
                                ),
                                in: 10...200,
                                step: 5
                            ) {
                                LabeledContent(NativeLocalization.text("最多快照")) {
                                    Text(NativeLocalization.text("\(model.backupMaximumSnapshotCount) 个"))
                                }
                            }
                            Stepper(
                                value: Binding(
                                    get: { model.backupMinimumFreeSpaceGB },
                                    set: { model.updateBackupPolicy(minimumFreeSpaceGB: $0) }
                                ),
                                in: 1...100
                            ) {
                                LabeledContent(NativeLocalization.text("备份后最低剩余空间")) {
                                    Text("\(model.backupMinimumFreeSpaceGB) GB")
                                }
                            }
                        }
                        .padding(.top, 8)
                    }

                    if let estimate = model.backupStorageEstimate {
                        LabeledContent(NativeLocalization.text("数据规模")) {
                            Text(backupByteLabel(estimate.sourceSizeBytes))
                        }
                        LabeledContent(NativeLocalization.text("下次预计新增")) {
                            Text(backupByteLabel(estimate.estimatedAdditionalBytes))
                        }
                        if let available = estimate.availableBytes {
                            LabeledContent(NativeLocalization.text("备份盘可用")) {
                                Text(backupByteLabel(available))
                            }
                            let remaining = max(0, available - estimate.estimatedAdditionalBytes)
                            LabeledContent(NativeLocalization.text("预计备份后剩余")) {
                                Text(backupByteLabel(remaining))
                                    .foregroundStyle(
                                        remaining < model.backupPolicy.minimumFreeSpaceBytes ? .red : .primary
                                    )
                            }
                        }
                        if estimate.reusableFileCount > 0 {
                            Text(NativeLocalization.text("下次快照预计复用 \(estimate.reusableFileCount) 个未变化文件。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                HStack {
                    Button(LocalizedStringKey(model.backupDirectoryPath.isEmpty ? "设置备份路径" : "更改备份路径")) {
                        model.chooseBackupDirectory()
                    }
                    .disabled(model.isRestoringBackup)
                    if !model.backupDirectoryPath.isEmpty {
                        Button("立即备份") { model.backupNow() }
                            .disabled(model.isBackingUp || model.isRestoringBackup || !model.storageReady)
                        Button("打开目录") { model.openBackupDirectory() }
                        Button("刷新快照") { model.refreshBackupOverviewNow() }
                            .disabled(model.isBackingUp || model.isRestoringBackup)
                        Button("清除路径") { model.clearBackupDirectory() }
                            .disabled(model.isBackingUp || model.isRestoringBackup)
                    }
                }

                if !model.manualBackupSnapshots.isEmpty {
                    DisclosureGroup("其他资料库或旧版快照（\(model.manualBackupSnapshots.count)）") {
                        Text("这些快照仅供手动恢复，不会自动清理。恢复会替换当前资料库。")
                            .font(.caption)
                        ForEach(model.manualBackupSnapshots.prefix(visibleSnapshotCount)) { snapshot in
                            BackupSnapshotRow(model: model, snapshot: snapshot)
                        }
                        if visibleSnapshotCount < model.manualBackupSnapshots.count {
                            Button("显示更多快照") { visibleSnapshotCount += 12 }
                        }
                    }
                }
                if !model.backupSnapshots.isEmpty {
                    DisclosureGroup("快照浏览（\(model.backupSnapshots.count)）") {
                        VStack(spacing: 8) {
                            let visibleSnapshots = model.backupSnapshots.prefix(visibleSnapshotCount)
                            ForEach(visibleSnapshots) { snapshot in
                                BackupSnapshotRow(model: model, snapshot: snapshot)
                                if snapshot.id != visibleSnapshots.last?.id {
                                    Divider()
                                }
                            }
                            if visibleSnapshots.count < model.backupSnapshots.count {
                                Button("显示更多快照") { visibleSnapshotCount += 12 }
                            }
                        }
                        .padding(.top, 8)
                    }
                }
                if !model.backupSnapshots.isEmpty || !model.manualBackupSnapshots.isEmpty {
                    LabeledContent(NativeLocalization.text("校验状态")) {
                        HStack(spacing: 8) {
                            if model.isValidatingBackup { ProgressView().controlSize(.small) }
                            Text(LocalizedStringKey(model.backupValidationStatus))
                        }
                    }
                }

                Text("自动备份会合并短时间内的连续变更；未变化文件从上一快照复用，APFS 同卷时优先使用写时复制。超过保留天数或数量的旧快照会自动清理，备份前会预留最低剩余空间。整库恢复前会先校验所选快照，并为当前数据额外创建安全快照。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("备份不会上传云端。建议选择另一块磁盘，并为磁盘启用 FileVault 或其他加密。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .disabled(model.isRestoringBackup)
        .frame(maxWidth: 720)
        .padding(24)
        .nativeAppTheme(preferences: appearancePreferences)
        .task { readingPreferences.prepare(for: model.currentUser.id) }
        .onChange(of: model.currentUser.id) { readingPreferences.prepare(for: $0) }
        .onChange(of: model.backupDirectoryPath) { _ in visibleSnapshotCount = 12 }
    }

    private func typographySlider(
        title: LocalizedStringKey,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        suffix: String
    ) -> some View {
        LabeledContent(title) {
            HStack(spacing: 10) {
                Slider(value: value, in: range, step: step) { Text(title) }
                    .labelsHidden()
                    .frame(width: 240)
                Text("\(Int(value.wrappedValue.rounded())) \(suffix)")
                    .monospacedDigit()
                    .frame(width: 56, alignment: .trailing)
            }
        }
    }

    @ViewBuilder
    private func markdownSourceConfirmationTitle(_ preview: NativeObsidianImportPreview) -> some View {
        switch model.selectedMarkdownWorkspaceMode {
        case .copyImport: Text(NativeLocalization.text("确认复制 \(preview.importableCount) 篇"))
        case .readOnlyMount: Text("只读挂载此文件夹")
        case .directEdit: Text("直接编辑此文件夹")
        }
    }
}

private struct NativeCommandSettingsPanel: View {
    @ObservedObject var model: NativeAppModel
    @ObservedObject private var preferences: NativeCommandPreferences
    @State private var query = ""
    @State private var confirmsReset = false

    init(model: NativeAppModel) {
        self.model = model
        _preferences = ObservedObject(wrappedValue: model.commandPreferences)
    }

    private var definitions: [NativeCommandDefinition] {
        let context = model.commandContext
        let ranking = preferences.ranking
        let palette = model.commandRegistry.matches(
            query,
            on: .palette,
            context: context,
            ranking: ranking,
            includingUnavailable: true
        ).map(\.definition)
        let slash = model.commandRegistry.matches(
            query,
            on: .editorSlash,
            context: context,
            ranking: ranking,
            includingUnavailable: true
        ).map(\.definition)
        var seen = Set<NativeCommandID>()
        return (palette + slash).filter { seen.insert($0.id).inserted }
    }

    var body: some View {
        let matches = definitions
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                TextField("筛选命令", text: $query).textFieldStyle(.roundedBorder)
                if !query.isEmpty {
                    Button("清空搜索") { query = "" }.buttonStyle(.borderless)
                }
            }

            Text("快捷键由统一命令注册表驱动，修改后菜单和命令面板会同步更新。点击快捷键开始录制；Delete 移除，Esc 取消。")
                .font(.caption)
                .foregroundStyle(.secondary)

            if matches.isEmpty {
                Text("没有匹配的命令").foregroundStyle(.secondary)
            }

            ForEach(matches) { definition in
                NativeCommandShortcutRow(
                    definition: definition,
                    preferences: preferences,
                    registry: model.commandRegistry
                )
                if definition.id != matches.last?.id { Divider() }
            }

            HStack {
                Text(NativeLocalization.text("共 \(matches.count) 个命令"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("恢复全部默认设置") { confirmsReset = true }
                    .controlSize(.small)
                    .disabled(preferences.state == NativeCommandPreferenceState())
                    .confirmationDialog("恢复默认命令设置？", isPresented: $confirmsReset) {
                        Button("恢复全部默认设置", role: .destructive) { preferences.resetAll() }
                        Button("取消", role: .cancel) {}
                    } message: {
                        Text("将重置快捷键、固定命令和最近使用记录。")
                    }
            }
        }
        .padding(.vertical, 4)
    }
}

private struct NativeCommandShortcutRow: View {
    let definition: NativeCommandDefinition
    @ObservedObject var preferences: NativeCommandPreferences
    let registry: NativeCommandRegistry
    @State private var conflictMessage: String?

    private var shortcut: NativeCommandShortcut? {
        preferences.shortcut(for: definition)
    }

    private var isCustomized: Bool {
        preferences.state.customShortcuts[definition.id.rawValue] != nil
            || preferences.state.disabledDefaultShortcuts.contains(definition.id.rawValue)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                NativeIcon.image(definition.systemImage)
                    .frame(width: 22)
                    .foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(LocalizedStringKey(definition.title)).font(.callout.weight(.medium))
                    Text(LocalizedStringKey(definition.detail))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 12)
                if definition.surfaces.contains(.palette) {
                    Button {
                        preferences.togglePinned(definition.id)
                    } label: {
                        NativeIcon.image(preferences.isPinned(definition.id) ? "pin.fill" : "pin")
                    }
                    .buttonStyle(.borderless)
                    .help(Text(LocalizedStringKey(preferences.isPinned(definition.id) ? "取消固定命令" : "固定到命令面板顶部")))
                }
                NativeShortcutRecorder(shortcut: shortcut) { captured in
                    conflictMessage = nil
                    if let conflict = preferences.setShortcut(captured, for: definition.id),
                       let conflictDefinition = registry.definition(for: conflict) {
                        conflictMessage = NativeLocalization.text("与“\(conflictDefinition.title)”冲突，未保存。")
                    }
                }
                if isCustomized {
                    Button("默认") {
                        preferences.resetShortcut(for: definition.id)
                        conflictMessage = nil
                    }
                    .controlSize(.small)
                }
            }
            if let conflictMessage {
                Label(conflictMessage, nativeIcon: "exclamationmark.triangle.fill", iconSize: 12)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .padding(.leading, 32)
            }
        }
        .padding(.vertical, 3)
    }
}

private struct NativeShortcutRecorder: View {
    let shortcut: NativeCommandShortcut?
    let onCapture: (NativeCommandShortcut?) -> Void
    @State private var isRecording = false

    var body: some View {
        Button {
            isRecording = true
        } label: {
            Group {
                if isRecording {
                    Text("请按快捷键…")
                } else if let shortcut {
                    Text(shortcut.displayLabel)
                } else {
                    Text("未设置")
                }
            }
                .font(.caption.monospaced())
                .frame(minWidth: 82)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .background(
            NativeShortcutCaptureView(
                isRecording: isRecording,
                onCapture: {
                    isRecording = false
                    onCapture($0)
                },
                onCancel: { isRecording = false }
            )
        )
    }
}

private struct NativeShortcutCaptureView: NSViewRepresentable {
    let isRecording: Bool
    let onCapture: (NativeCommandShortcut?) -> Void
    let onCancel: () -> Void

    func makeNSView(context: Context) -> NativeShortcutCaptureNSView {
        let view = NativeShortcutCaptureNSView()
        view.onCapture = onCapture
        view.onCancel = onCancel
        return view
    }

    func updateNSView(_ nsView: NativeShortcutCaptureNSView, context: Context) {
        nsView.onCapture = onCapture
        nsView.onCancel = onCancel
        nsView.isRecording = isRecording
        guard isRecording else { return }
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView, nsView.isRecording else { return }
            nsView.window?.makeFirstResponder(nsView)
        }
    }
}

private final class NativeShortcutCaptureNSView: NSView {
    var isRecording = false
    var onCapture: ((NativeCommandShortcut?) -> Void)?
    var onCancel: (() -> Void)?

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        if event.keyCode == 53 {
            onCancel?()
            return
        }
        if event.keyCode == 51 || event.keyCode == 117 {
            onCapture?(nil)
            return
        }
        guard let key = event.charactersIgnoringModifiers?.lowercased().first,
              !key.isWhitespace,
              !key.isNewline else {
            NSSound.beep()
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var modifiers = Set<NativeCommandShortcut.Modifier>()
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        if flags.contains(.control) { modifiers.insert(.control) }
        guard !modifiers.isEmpty else {
            NSSound.beep()
            return
        }
        onCapture?(NativeCommandShortcut(key: String(key), modifiers: modifiers))
    }
}

private struct BackupSnapshotRow: View {
    @ObservedObject var model: NativeAppModel
    let snapshot: NativeBackupSnapshot

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            NativeIcon.image(snapshot.isManifestReadable ? "externaldrive.fill.badge.checkmark" : "externaldrive.badge.exclamationmark")
                .foregroundStyle(snapshot.isManifestReadable ? .green : .orange)
            VStack(alignment: .leading, spacing: 3) {
                Text(snapshot.createdAt.formatted(.dateTime.year().month(.abbreviated).day().hour().minute().locale(NativeLocalization.currentLanguage.locale)))
                    .font(.callout.weight(.medium))
                HStack(spacing: 8) {
                    Text(snapshot.url.lastPathComponent)
                    if snapshot.logicalSizeBytes > 0 {
                        Text("· \(backupByteLabel(snapshot.logicalSizeBytes))")
                    }
                    if snapshot.reusedFileCount > 0 {
                        Text(NativeLocalization.text("· 复用 \(snapshot.reusedFileCount) 个文件"))
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            Spacer()
            Button("显示") { model.showBackupSnapshotInFinder(snapshot) }
                .buttonStyle(.bordered)
                .controlSize(.small)
            Button("校验") { model.validateBackupSnapshot(snapshot) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isValidatingBackup || model.isRestoringBackup || !snapshot.isManifestReadable)
            Button("恢复", role: .destructive) { model.restoreBackupSnapshot(snapshot) }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(model.isBackingUp || model.isRestoringBackup || !snapshot.isManifestReadable)
        }
    }
}

private func backupByteLabel(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}
