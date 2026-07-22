import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

enum ReaderPageDirection {
    case previous
    case next
}

struct ReaderPageCommand: Equatable {
    let id = UUID()
    let direction: ReaderPageDirection
}

@MainActor
final class AppState: ObservableObject {
    private static let publicBundleIdentifier = "io.github.eastlakeursula.floatreader"
    private static let legacyBundleIdentifier = "com.local.floatreader"

    private enum DefaultsKey {
        static let backgroundOpacity = "appearance.backgroundOpacity"
        static let usesVibrancy = "appearance.usesVibrancy"
        static let fontSize = "reader.fontSize"
        static let lineSpacing = "reader.lineSpacing"
        static let horizontalPadding = "reader.horizontalPadding"
        static let alwaysOnTop = "window.alwaysOnTop"
        static let appearsOnAllSpaces = "window.appearsOnAllSpaces"
        static let lastBookPath = "library.lastBookPath"
        static let legacyDefaultsMigrated = "migration.com.local.floatreader.completed"
    }

    private let defaults: UserDefaults
    private var progressSaveWorkItem: DispatchWorkItem?
    private var toastWorkItem: DispatchWorkItem?
    private var activeBookLoadID: UUID?

    weak var panelController: ReaderPanelController?
    var showSettingsHandler: (() -> Void)?

    @Published private(set) var currentBook: BookDocument?
    @Published var currentProgress: Double = 0 {
        didSet {
            scheduleProgressSave()
        }
    }
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var toastMessage: String?
    @Published var pageCommand: ReaderPageCommand?
    @Published private(set) var rescueHotKeyAvailable = true
    /// Deliberately never persisted. A cold launch always exposes the controls.
    @Published private(set) var isChromeHidden = false {
        didSet { panelController?.applyWindowState() }
    }

    @Published var backgroundOpacity: Double {
        didSet {
            defaults.set(min(max(backgroundOpacity, 0), 0.92), forKey: DefaultsKey.backgroundOpacity)
            panelController?.applyWindowState()
        }
    }

    @Published var usesVibrancy: Bool {
        didSet { defaults.set(usesVibrancy, forKey: DefaultsKey.usesVibrancy) }
    }

    @Published var fontSize: Double {
        didSet {
            defaults.set(min(max(fontSize, 12), 36), forKey: DefaultsKey.fontSize)
        }
    }

    @Published var lineSpacing: Double {
        didSet {
            defaults.set(min(max(lineSpacing, 0), 16), forKey: DefaultsKey.lineSpacing)
        }
    }

    @Published var horizontalPadding: Double {
        didSet {
            defaults.set(min(max(horizontalPadding, 16), 72), forKey: DefaultsKey.horizontalPadding)
        }
    }

    @Published var alwaysOnTop: Bool {
        didSet {
            defaults.set(alwaysOnTop, forKey: DefaultsKey.alwaysOnTop)
            panelController?.applyWindowState()
        }
    }

    @Published var appearsOnAllSpaces: Bool {
        didSet {
            defaults.set(appearsOnAllSpaces, forKey: DefaultsKey.appearsOnAllSpaces)
            panelController?.applyWindowState()
        }
    }

    /// Deliberately never persisted. Every cold launch starts interactive.
    @Published private(set) var clickThrough = false {
        didSet { panelController?.applyWindowState() }
    }

    @Published var isReaderVisible = true

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        Self.migrateLegacyDefaultsIfNeeded(to: defaults)

        let savedOpacity = defaults.object(forKey: DefaultsKey.backgroundOpacity) as? Double
        backgroundOpacity = min(max(savedOpacity ?? 0.56, 0), 0.92)

        if defaults.object(forKey: DefaultsKey.usesVibrancy) == nil {
            usesVibrancy = true
        } else {
            usesVibrancy = defaults.bool(forKey: DefaultsKey.usesVibrancy)
        }

        let savedFontSize = defaults.object(forKey: DefaultsKey.fontSize) as? Double
        fontSize = min(max(savedFontSize ?? 19, 12), 36)

        let savedLineSpacing = defaults.object(forKey: DefaultsKey.lineSpacing) as? Double
        lineSpacing = min(max(savedLineSpacing ?? 5, 0), 16)

        let savedPadding = defaults.object(forKey: DefaultsKey.horizontalPadding) as? Double
        horizontalPadding = min(max(savedPadding ?? 34, 16), 72)

        if defaults.object(forKey: DefaultsKey.alwaysOnTop) == nil {
            alwaysOnTop = true
        } else {
            alwaysOnTop = defaults.bool(forKey: DefaultsKey.alwaysOnTop)
        }

        if defaults.object(forKey: DefaultsKey.appearsOnAllSpaces) == nil {
            appearsOnAllSpaces = true
        } else {
            appearsOnAllSpaces = defaults.bool(forKey: DefaultsKey.appearsOnAllSpaces)
        }
    }

    private static func migrateLegacyDefaultsIfNeeded(to defaults: UserDefaults) {
        guard Bundle.main.bundleIdentifier == publicBundleIdentifier else { return }
        guard !defaults.bool(forKey: DefaultsKey.legacyDefaultsMigrated) else { return }

        if let legacyDomain = defaults.persistentDomain(forName: legacyBundleIdentifier) {
            for (key, value) in legacyDomain where defaults.object(forKey: key) == nil {
                defaults.set(value, forKey: key)
            }
        }

        defaults.set(true, forKey: DefaultsKey.legacyDefaultsMigrated)
    }

    var bookTitle: String {
        currentBook?.title ?? "FloatReader"
    }

    var bookText: String {
        currentBook?.text ?? ""
    }

    var bookFormatLabel: String {
        currentBook?.format.uppercased() ?? ""
    }

    func openBookPanel() {
        setClickThrough(false)

        let panel = NSOpenPanel()
        panel.title = "选择一本本地书籍"
        panel.prompt = "打开"
        panel.message = "支持 TXT、Markdown、EPUB 和文本型 PDF"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true
        panel.allowedContentTypes = BookLoader.supportedContentTypes

        guard panel.runModal() == .OK, let url = panel.url else { return }
        openBook(at: url)
    }

    func handleDroppedFiles(_ urls: [URL]) {
        guard let url = urls.first(where: BookLoader.isSupported(url:)) else {
            presentError("暂不支持这个文件。请选择 TXT、Markdown、EPUB 或文本型 PDF。")
            return
        }
        openBook(at: url)
    }

    func openBook(at url: URL) {
        guard BookLoader.isSupported(url: url) else {
            presentError("暂不支持 .\(url.pathExtension.lowercased()) 文件。")
            return
        }

        setClickThrough(false)
        panelController?.showReader(makeKey: true)
        isLoading = true
        errorMessage = nil
        let loadID = UUID()
        activeBookLoadID = loadID

        Task {
            do {
                let document = try await Task.detached(priority: .userInitiated) {
                    try BookLoader.load(from: url)
                }.value

                guard activeBookLoadID == loadID else { return }

                currentBook = document
                defaults.set(url.path, forKey: DefaultsKey.lastBookPath)
                currentProgress = savedProgress(for: url)
                showToast("已打开《\(document.title)》")
            } catch {
                guard activeBookLoadID == loadID else { return }
                presentError(error.localizedDescription)
            }
            if activeBookLoadID == loadID {
                activeBookLoadID = nil
                isLoading = false
            }
        }
    }

    func loadLastBookIfAvailable() {
        guard
            let path = defaults.string(forKey: DefaultsKey.lastBookPath),
            FileManager.default.fileExists(atPath: path)
        else { return }
        openBook(at: URL(fileURLWithPath: path))
    }

    func previousPage() {
        pageCommand = ReaderPageCommand(direction: .previous)
    }

    func nextPage() {
        pageCommand = ReaderPageCommand(direction: .next)
    }

    func toggleClickThrough() {
        setClickThrough(!clickThrough)
    }

    func setClickThrough(_ enabled: Bool) {
        if enabled {
            guard rescueHotKeyAvailable else {
                showToast("⌥⌘R 注册失败，已禁止鼠标穿透")
                return
            }
            panelController?.showReader(makeKey: false)
            clickThrough = true
            showToast("鼠标穿透已开启 · 按 ⌥⌘R 恢复操作")
        } else {
            clickThrough = false
        }
    }

    func rescueReader() {
        setClickThrough(false)
        isChromeHidden = false
        panelController?.showReader(makeKey: true)
        NSApp.activate(ignoringOtherApps: true)
        showToast("阅读器已恢复操作")
    }

    func showReader() {
        setClickThrough(false)
        panelController?.showReader(makeKey: true)
        NSApp.activate(ignoringOtherApps: true)
    }

    func hideReader() {
        setClickThrough(false)
        panelController?.hideReader()
    }

    func showSettings() {
        setClickThrough(false)
        showSettingsHandler?()
        NSApp.activate(ignoringOtherApps: true)
    }

    func toggleReaderChrome() {
        guard currentBook != nil else {
            showToast("打开书籍后即可进入纯阅读模式")
            return
        }
        isChromeHidden.toggle()
        showToast(
            isChromeHidden
                ? "移到窗口顶部可拖动或恢复控件 · ⌥⌘R"
                : "阅读控件已显示"
        )
    }

    func showReaderChrome() {
        guard isChromeHidden else { return }
        isChromeHidden = false
        showToast("阅读控件已显示")
    }

    func setRescueHotKeyAvailability(_ isAvailable: Bool) {
        rescueHotKeyAvailable = isAvailable
        if !isAvailable {
            clickThrough = false
        }
    }

    func resetAppearance() {
        backgroundOpacity = 0.56
        usesVibrancy = true
        fontSize = 19
        lineSpacing = 5
        horizontalPadding = 34
        alwaysOnTop = true
        appearsOnAllSpaces = true
        setClickThrough(false)
        isChromeHidden = false
        panelController?.restoreToVisibleScreen()
        showToast("已恢复默认外观")
    }

    func dismissError() {
        errorMessage = nil
    }

    func flushProgress() {
        progressSaveWorkItem?.cancel()
        saveProgressNow()
    }

    private func presentError(_ message: String) {
        errorMessage = message
        panelController?.showReader(makeKey: true)
    }

    private func showToast(_ message: String) {
        toastWorkItem?.cancel()
        toastMessage = message

        let workItem = DispatchWorkItem { [weak self] in
            guard self?.toastMessage == message else { return }
            self?.toastMessage = nil
        }
        toastWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.2, execute: workItem)
    }

    private func progressKey(for url: URL) -> String {
        let encoded = Data(url.standardizedFileURL.path.utf8).base64EncodedString()
        return "progress.\(encoded)"
    }

    private func savedProgress(for url: URL) -> Double {
        guard defaults.object(forKey: progressKey(for: url)) != nil else { return 0 }
        return min(max(defaults.double(forKey: progressKey(for: url)), 0), 1)
    }

    private func scheduleProgressSave() {
        progressSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveProgressNow()
        }
        progressSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func saveProgressNow() {
        guard let url = currentBook?.sourceURL else { return }
        defaults.set(min(max(currentProgress, 0), 1), forKey: progressKey(for: url))
    }
}
