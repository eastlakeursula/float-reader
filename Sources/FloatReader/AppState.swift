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

struct ReaderJumpCommand: Equatable {
    let id = UUID()
    let characterOffset: Int
    let fallbackProgress: Double
}

struct ReaderBookmark: Identifiable, Codable, Equatable {
    let id: UUID
    let characterOffset: Int
    let progress: Double
    let excerpt: String
    let createdAt: Date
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
    private var isPreparingBookState = false

    weak var panelController: ReaderPanelController?
    var showSettingsHandler: (() -> Void)?

    @Published private(set) var currentBook: BookDocument?
    @Published var currentProgress: Double = 0 {
        didSet {
            guard !isPreparingBookState else { return }
            scheduleProgressSave()
        }
    }
    @Published var currentCharacterOffset: Int = 0 {
        didSet {
            guard !isPreparingBookState else { return }
            scheduleProgressSave()
        }
    }
    @Published private(set) var bookmarks: [ReaderBookmark] = []
    @Published private(set) var isLoading = false
    @Published var errorMessage: String?
    @Published private(set) var toastMessage: String?
    @Published var pageCommand: ReaderPageCommand?
    @Published var jumpCommand: ReaderJumpCommand?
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

    var bookSections: [BookSection] {
        currentBook?.sections ?? []
    }

    var isCurrentPositionBookmarked: Bool {
        bookmarkNearCurrentPosition() != nil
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

        flushProgress()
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

                // The previous book remains interactive while the new document
                // loads, so capture its latest location immediately before the
                // successful switch as well.
                flushProgress()
                let textLength = NSString(string: document.text).length
                let savedPosition = savedPosition(for: url, textLength: textLength)
                let savedBookmarks = savedBookmarks(for: url, textLength: textLength)

                progressSaveWorkItem?.cancel()
                isPreparingBookState = true
                currentProgress = savedPosition.progress
                currentCharacterOffset = savedPosition.characterOffset
                bookmarks = savedBookmarks
                currentBook = document
                defaults.set(url.path, forKey: DefaultsKey.lastBookPath)
                jumpCommand = ReaderJumpCommand(
                    characterOffset: savedPosition.characterOffset,
                    fallbackProgress: savedPosition.progress
                )
                isPreparingBookState = false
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

    func toggleBookmarkAtCurrentPosition() {
        guard let book = currentBook else {
            showToast("请先打开一本书")
            return
        }

        if let existingBookmark = bookmarkNearCurrentPosition() {
            bookmarks.removeAll { $0.id == existingBookmark.id }
            saveBookmarks(for: book.sourceURL)
            showToast("已取消当前位置的书签")
            return
        }

        let textLength = NSString(string: book.text).length
        let clampedOffset = min(max(currentCharacterOffset, 0), textLength)
        let bookmark = ReaderBookmark(
            id: UUID(),
            characterOffset: clampedOffset,
            progress: min(max(currentProgress, 0), 1),
            excerpt: bookmarkExcerpt(in: book.text, near: clampedOffset),
            createdAt: Date()
        )
        bookmarks.append(bookmark)
        bookmarks.sort {
            if $0.characterOffset == $1.characterOffset {
                return $0.createdAt < $1.createdAt
            }
            return $0.characterOffset < $1.characterOffset
        }
        saveBookmarks(for: book.sourceURL)
        showToast("已添加书签")
    }

    func removeBookmark(_ bookmark: ReaderBookmark) {
        guard let book = currentBook else {
            showToast("请先打开一本书")
            return
        }
        guard bookmarks.contains(where: { $0.id == bookmark.id }) else {
            showToast("这个书签已不存在")
            return
        }

        bookmarks.removeAll { $0.id == bookmark.id }
        saveBookmarks(for: book.sourceURL)
        showToast("书签已删除")
    }

    func jumpToSection(_ section: BookSection) {
        guard let book = currentBook else {
            showToast("请先打开一本书")
            return
        }

        let textLength = NSString(string: book.text).length
        let characterOffset = min(max(section.characterOffset, 0), textLength)
        let fallbackProgress = progress(for: characterOffset, textLength: textLength)
        updatePositionAndJump(
            characterOffset: characterOffset,
            fallbackProgress: fallbackProgress
        )
        showToast("已跳转到「\(section.title)」")
    }

    func jumpToBookmark(_ bookmark: ReaderBookmark) {
        guard let book = currentBook else {
            showToast("请先打开一本书")
            return
        }

        let textLength = NSString(string: book.text).length
        updatePositionAndJump(
            characterOffset: min(max(bookmark.characterOffset, 0), textLength),
            fallbackProgress: min(max(bookmark.progress, 0), 1)
        )
        showToast("已跳转到书签")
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
        "progress.\(bookIdentifier(for: url))"
    }

    private func positionKey(for url: URL) -> String {
        "position.\(bookIdentifier(for: url))"
    }

    private func bookmarksKey(for url: URL) -> String {
        "bookmarks.\(bookIdentifier(for: url))"
    }

    private func bookIdentifier(for url: URL) -> String {
        Data(url.standardizedFileURL.path.utf8).base64EncodedString()
    }

    private struct SavedReaderPosition: Codable {
        let progress: Double
        let characterOffset: Int
    }

    private func savedPosition(for url: URL, textLength: Int) -> SavedReaderPosition {
        if
            let data = defaults.data(forKey: positionKey(for: url)),
            let saved = try? JSONDecoder().decode(SavedReaderPosition.self, from: data)
        {
            return SavedReaderPosition(
                progress: min(max(saved.progress, 0), 1),
                characterOffset: min(max(saved.characterOffset, 0), textLength)
            )
        }

        // Versions before structured positions stored only the normalized scroll
        // progress. Keep the character offset at zero so the reader can use the
        // more accurate legacy scroll fallback on its first restored session.
        let legacyProgress: Double
        if defaults.object(forKey: progressKey(for: url)) == nil {
            legacyProgress = 0
        } else {
            legacyProgress = min(max(defaults.double(forKey: progressKey(for: url)), 0), 1)
        }
        return SavedReaderPosition(progress: legacyProgress, characterOffset: 0)
    }

    private func savedBookmarks(for url: URL, textLength: Int) -> [ReaderBookmark] {
        guard
            let data = defaults.data(forKey: bookmarksKey(for: url)),
            let decoded = try? JSONDecoder().decode([ReaderBookmark].self, from: data)
        else { return [] }

        return decoded
            .map { bookmark in
                ReaderBookmark(
                    id: bookmark.id,
                    characterOffset: min(max(bookmark.characterOffset, 0), textLength),
                    progress: min(max(bookmark.progress, 0), 1),
                    excerpt: bookmark.excerpt,
                    createdAt: bookmark.createdAt
                )
            }
            .sorted {
                if $0.characterOffset == $1.characterOffset {
                    return $0.createdAt < $1.createdAt
                }
                return $0.characterOffset < $1.characterOffset
            }
    }

    private func scheduleProgressSave() {
        guard currentBook != nil else { return }
        progressSaveWorkItem?.cancel()
        let workItem = DispatchWorkItem { [weak self] in
            self?.saveProgressNow()
        }
        progressSaveWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: workItem)
    }

    private func saveProgressNow() {
        guard let book = currentBook else { return }

        let progress = min(max(currentProgress, 0), 1)
        let textLength = NSString(string: book.text).length
        let characterOffset = min(max(currentCharacterOffset, 0), textLength)
        let position = SavedReaderPosition(
            progress: progress,
            characterOffset: characterOffset
        )

        if let data = try? JSONEncoder().encode(position) {
            defaults.set(data, forKey: positionKey(for: book.sourceURL))
        }
        // Continue writing the old value so downgrades remain usable.
        defaults.set(progress, forKey: progressKey(for: book.sourceURL))
    }

    private func saveBookmarks(for url: URL) {
        guard let data = try? JSONEncoder().encode(bookmarks) else { return }
        defaults.set(data, forKey: bookmarksKey(for: url))
    }

    private func bookmarkNearCurrentPosition() -> ReaderBookmark? {
        return bookmarks.first { bookmark in
            // Progress changes when the window width, font, or line spacing
            // changes. Character offsets are layout-independent, so only they
            // are safe for deciding whether the current location is already
            // bookmarked.
            abs(bookmark.characterOffset - currentCharacterOffset) <= 12
        }
    }

    private func bookmarkExcerpt(in text: String, near characterOffset: Int) -> String {
        let source = NSString(string: text)
        guard source.length > 0 else { return "书签" }

        let clampedOffset = min(max(characterOffset, 0), source.length)
        let start = min(clampedOffset, max(source.length - 80, 0))
        let length = min(80, source.length - start)
        let rawExcerpt = source.substring(with: NSRange(location: start, length: length))
        let normalized = rawExcerpt
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")

        guard !normalized.isEmpty else { return "书签" }
        let excerpt = String(normalized.prefix(60))
        return normalized.count > 60 ? "\(excerpt)…" : excerpt
    }

    private func progress(for characterOffset: Int, textLength: Int) -> Double {
        guard textLength > 0 else { return 0 }
        return min(max(Double(characterOffset) / Double(textLength), 0), 1)
    }

    private func updatePositionAndJump(
        characterOffset: Int,
        fallbackProgress: Double
    ) {
        currentCharacterOffset = characterOffset
        currentProgress = fallbackProgress
        jumpCommand = ReaderJumpCommand(
            characterOffset: characterOffset,
            fallbackProgress: fallbackProgress
        )
    }
}
