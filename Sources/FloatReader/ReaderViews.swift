import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ReaderRootView: View {
    @ObservedObject var state: AppState

    @State private var isDropTargeted = false

    var body: some View {
        ZStack {
            readerBackground

            VStack(spacing: 0) {
                if !state.isChromeHidden {
                    readerToolbar
                    Divider().opacity(chromeDividerOpacity)
                }

                Group {
                    if state.currentBook == nil {
                        welcomeView
                    } else {
                        ReaderTextView(
                            text: state.bookText,
                            progress: $state.currentProgress,
                            fontSize: state.fontSize,
                            lineSpacing: state.lineSpacing,
                            horizontalPadding: state.horizontalPadding,
                            pageCommand: state.pageCommand
                        )
                        .accessibilityLabel("《\(state.bookTitle)》正文")
                        .contextMenu {
                            Button(
                                state.isChromeHidden ? "显示阅读控件" : "进入纯阅读模式",
                                action: state.toggleReaderChrome
                            )
                            Button("设置…", action: state.showSettings)
                        }
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !state.isChromeHidden {
                    Divider().opacity(chromeDividerOpacity)
                    readerFooter
                }
            }

            if state.isLoading {
                loadingOverlay
                    .transition(.opacity)
            }

            if state.isChromeHidden && !state.clickThrough {
                HiddenChromeRecoveryHandle(state: state)
                    .transition(.opacity)
            }
        }
        .overlay(alignment: .bottom) {
            if let toastMessage = state.toastMessage {
                toast(message: toastMessage)
                    .padding(.bottom, state.isChromeHidden ? 16 : 52)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .frame(minWidth: 160, minHeight: 48)
        .ignoresSafeArea(.container, edges: .top)
        .overlay {
            if state.backgroundOpacity > 0.001 {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.primary.opacity(windowBorderOpacity), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.18), value: state.isLoading)
        .animation(.easeInOut(duration: 0.18), value: state.toastMessage)
        .animation(.easeInOut(duration: 0.18), value: state.isChromeHidden)
        .alert("无法打开书籍", isPresented: errorIsPresented) {
            Button("选择其他书籍") {
                state.dismissError()
                state.openBookPanel()
            }
            Button("知道了", role: .cancel) {
                state.dismissError()
            }
        } message: {
            Text(state.errorMessage ?? "发生了未知错误。")
        }
    }

    @ViewBuilder
    private var readerBackground: some View {
        if state.backgroundOpacity <= 0.001 {
            Color.clear
                .ignoresSafeArea()
        } else if state.usesVibrancy {
            VisualEffectView(
                material: .underWindowBackground,
                blendingMode: .behindWindow,
                state: .active
            )
            .opacity(state.backgroundOpacity)
            .ignoresSafeArea()
        } else {
            Color(nsColor: .windowBackgroundColor)
                .opacity(state.backgroundOpacity)
                .ignoresSafeArea()
        }
    }

    private var readerToolbar: some View {
        HStack(spacing: 10) {
            // Keep native traffic-light controls inside the same titlebar area.
            Color.clear
                .frame(width: 62, height: 1)

            Image(systemName: "book.pages.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1) {
                Text(state.bookTitle)
                    .font(.headline)
                    .lineLimit(1)

                if !state.bookFormatLabel.isEmpty {
                    Text(state.bookFormatLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                } else {
                    Text("本地透明阅读器")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }

            Spacer(minLength: 8)

            Button(action: state.openBookPanel) {
                Label("打开", systemImage: "folder")
            }
            .help("打开本地书籍")

            Button(action: state.showSettings) {
                Label("设置", systemImage: "slider.horizontal.3")
            }
            .help("调整透明度与阅读样式")

            Button(action: state.toggleReaderChrome) {
                Label("纯阅读", systemImage: "rectangle.compress.vertical")
            }
            .help("隐藏阅读控件；按 ⌥⌘R 恢复")
            .disabled(state.currentBook == nil)

            Button(action: state.toggleClickThrough) {
                Label(
                    state.clickThrough ? "已穿透" : "穿透",
                    systemImage: state.clickThrough ? "cursorarrow.rays" : "cursorarrow.slash"
                )
            }
            .tint(state.clickThrough ? .orange : .accentColor)
            .disabled(!state.rescueHotKeyAvailable)
            .help(
                state.rescueHotKeyAvailable
                    ? "让鼠标操作下层窗口；按 ⌥⌘R 恢复"
                    : "⌥⌘R 注册失败，为避免窗口失去操作，鼠标穿透已停用"
            )

            Button(action: state.hideReader) {
                Label("隐藏", systemImage: "eye.slash")
            }
            .help("隐藏阅读器，可从菜单栏重新显示")
        }
        .labelStyle(.iconOnly)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor).opacity(chromeSurfaceOpacity))
    }

    private var welcomeView: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 20)

            VStack(spacing: 10) {
                Image(systemName: "book.closed")
                    .font(.system(size: 38, weight: .light))
                    .foregroundStyle(.secondary)

                Text("把一本书拖到这里")
                    .font(.title3.weight(.semibold))

                Text("支持 TXT、Markdown、EPUB 和文本型 PDF")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            Button(action: state.openBookPanel) {
                Label("选择书籍…", systemImage: "folder.badge.plus")
                    .padding(.horizontal, 4)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)

            Label("文件只在本机读取，阅读进度也保存在本机", systemImage: "lock")
                .font(.caption)
                .foregroundStyle(.secondary)

            Spacer(minLength: 20)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
        .background {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.accentColor.opacity(isDropTargeted ? 0.10 : 0.025))
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            Color.accentColor.opacity(isDropTargeted ? 0.85 : 0.28),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [7, 6])
                        )
                }
                .padding(22)
        }
        .contentShape(Rectangle())
        .onDrop(
            of: [UTType.fileURL.identifier],
            isTargeted: $isDropTargeted,
            perform: handleDrop(providers:)
        )
    }

    private var readerFooter: some View {
        HStack(spacing: 10) {
            Button(action: state.previousPage) {
                Image(systemName: "chevron.up")
                    .frame(width: 16, height: 16)
            }
            .help("上一页")
            .disabled(state.currentBook == nil)

            Button(action: state.nextPage) {
                Image(systemName: "chevron.down")
                    .frame(width: 16, height: 16)
            }
            .help("下一页")
            .disabled(state.currentBook == nil)

            ProgressView(value: state.currentProgress, total: 1)
                .progressViewStyle(.linear)
                .frame(width: 118)
                .accessibilityLabel("阅读进度")
                .accessibilityValue(progressLabel)

            Text(progressLabel)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 38, alignment: .trailing)

            Spacer()

            Label(
                footerHotKeyLabel,
                systemImage: "keyboard"
            )
            .font(.caption)
            .foregroundStyle(state.clickThrough ? Color.orange : Color.secondary)
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(Color(nsColor: .controlBackgroundColor).opacity(chromeSurfaceOpacity * 0.78))
    }

    private var chromeSurfaceOpacity: Double {
        min(0.18, max(0, state.backgroundOpacity) * 0.32)
    }

    private var chromeDividerOpacity: Double {
        min(0.55, max(0, state.backgroundOpacity))
    }

    private var windowBorderOpacity: Double {
        min(0.10, max(0, state.backgroundOpacity) * 0.18)
    }

    private var footerHotKeyLabel: String {
        guard state.rescueHotKeyAvailable else { return "⌥⌘R 不可用 · 穿透已停用" }
        return state.clickThrough ? "按 ⌥⌘R 恢复操作" : "⌥⌘R 随时唤回"
    }

    private var loadingOverlay: some View {
        VStack(spacing: 12) {
            ProgressView()
                .controlSize(.large)
            Text("正在打开书籍…")
                .font(.callout.weight(.medium))
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.18), radius: 18, y: 8)
    }

    private func toast(message: String) -> some View {
        Label(message, systemImage: state.clickThrough ? "cursorarrow.rays" : "checkmark.circle.fill")
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(.regularMaterial, in: Capsule())
            .overlay {
                Capsule().strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
            }
            .shadow(color: .black.opacity(0.16), radius: 12, y: 5)
    }

    private var progressLabel: String {
        "\(Int((state.currentProgress * 100).rounded()))%"
    }

    private var errorIsPresented: Binding<Bool> {
        Binding(
            get: { state.errorMessage != nil },
            set: { isPresented in
                if !isPresented {
                    state.dismissError()
                }
            }
        )
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: {
            $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        }) else {
            return false
        }

        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL?

            if let itemURL = item as? URL {
                url = itemURL
            } else if let itemURL = item as? NSURL {
                url = itemURL as URL
            } else if let data = item as? Data {
                url = URL(dataRepresentation: data, relativeTo: nil)
            } else {
                url = nil
            }

            guard let url else { return }
            Task { @MainActor in
                state.handleDroppedFiles([url])
            }
        }

        return true
    }
}

private struct HiddenChromeRecoveryHandle: View {
    @ObservedObject var state: AppState
    @State private var isHovering = false
    @State private var isHintVisible = true

    private var isHandleVisible: Bool {
        isHovering || isHintVisible
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                Color.clear
                    .contentShape(Rectangle())
                    .onHover { isHovering = $0 }

                HStack(spacing: 4) {
                    WindowDragArea()
                        .frame(width: 34, height: 14)
                        .overlay {
                            Image(systemName: "line.3.horizontal")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .allowsHitTesting(false)
                        }
                        .help("拖动阅读窗口")

                    Divider()
                        .frame(height: 10)

                    Button(action: state.showReaderChrome) {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.borderless)
                    .help("恢复阅读控件")
                }
                .padding(.horizontal, 4)
                .padding(.vertical, 2)
                .background(.regularMaterial, in: Capsule())
                .overlay {
                    Capsule()
                        .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                }
                .shadow(
                    color: .black.opacity(isHovering ? 0.14 : 0.05),
                    radius: isHovering ? 4 : 1,
                    y: 1
                )
                .opacity(isHandleVisible ? 1 : 0)
                .scaleEffect(isHandleVisible ? 1 : 0.82, anchor: .top)
                .allowsHitTesting(isHandleVisible)
                .accessibilityHidden(!isHandleVisible)
                .onHover { isHovering = $0 }
                .padding(.top, 3)
            }
            .frame(maxWidth: .infinity)
            .frame(height: 24)

            Spacer(minLength: 0)
        }
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .animation(.easeOut(duration: 0.18), value: isHintVisible)
        .task {
            try? await Task.sleep(for: .milliseconds(1_800))
            guard !Task.isCancelled else { return }
            isHintVisible = false
        }
    }
}

private struct WindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragNSView {
        WindowDragNSView()
    }

    func updateNSView(_ nsView: WindowDragNSView, context: Context) {}
}

private final class WindowDragNSView: NSView {
    override var acceptsFirstResponder: Bool { false }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .openHand)
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState

    var body: some View {
        Form {
            Section("窗口背景") {
                settingSlider(
                    title: "背景透明度",
                    value: $state.backgroundOpacity,
                    range: 0 ... 0.92,
                    step: 0.01,
                    valueText: "\(Int((state.backgroundOpacity * 100).rounded()))%"
                )

                Toggle("使用原生毛玻璃效果", isOn: $state.usesVibrancy)
                    .toggleStyle(.switch)

                Text("设为 0% 时，窗口背景、阴影和描边都会完全隐藏，正文仍保持清晰。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("正文") {
                settingSlider(
                    title: "字号",
                    value: $state.fontSize,
                    range: 12 ... 36,
                    step: 1,
                    valueText: "\(Int(state.fontSize)) pt"
                )

                settingSlider(
                    title: "行距",
                    value: $state.lineSpacing,
                    range: 0 ... 16,
                    step: 1,
                    valueText: "\(Int(state.lineSpacing)) pt"
                )

                settingSlider(
                    title: "左右边距",
                    value: $state.horizontalPadding,
                    range: 16 ... 72,
                    step: 2,
                    valueText: "\(Int(state.horizontalPadding)) pt"
                )
            }

            Section("浮窗行为") {
                Toggle("始终置于其他窗口上方", isOn: $state.alwaysOnTop)
                    .toggleStyle(.switch)

                Toggle("在所有桌面空间显示", isOn: $state.appearsOnAllSpaces)
                    .toggleStyle(.switch)

                Label("纯阅读时移到窗口顶部可拖动或恢复控件；⌥⌘R 可随时恢复。", systemImage: "keyboard")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                HStack {
                    Spacer()
                    Button("恢复默认设置", action: state.resetAppearance)
                        .buttonStyle(.bordered)
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 510)
        .navigationTitle("FloatReader 设置")
    }

    private func settingSlider(
        title: String,
        value: Binding<Double>,
        range: ClosedRange<Double>,
        step: Double,
        valueText: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(title)
                Spacer()
                Text(valueText)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Slider(value: value, in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(valueText)
        }
    }
}

struct VisualEffectView: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .underWindowBackground
    var blendingMode: NSVisualEffectView.BlendingMode = .behindWindow
    var state: NSVisualEffectView.State = .active

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        configure(view)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        configure(nsView)
    }

    private func configure(_ view: NSVisualEffectView) {
        view.material = material
        view.blendingMode = blendingMode
        view.state = state
        view.isEmphasized = true
    }
}
