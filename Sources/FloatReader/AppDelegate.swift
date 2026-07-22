import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    init(state: AppState) {
        let rootView = SettingsView(state: state)
        let hostingController = NSHostingController(rootView: rootView)
        let window = NSWindow(contentViewController: hostingController)
        window.title = "FloatReader 设置"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.setContentSize(NSSize(width: 470, height: 560))
        window.minSize = NSSize(width: 430, height: 500)
        window.isReleasedWhenClosed = false
        window.center()
        super.init(window: window)
        window.delegate = self
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func present() {
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var state: AppState!
    private var readerPanelController: ReaderPanelController!
    private var settingsWindowController: SettingsWindowController!
    private var globalHotKey: GlobalHotKey?
    private var statusItem: NSStatusItem?
    private var pendingOpenURLs: [URL] = []
    private var isReady = false

    private var showHideMenuItem: NSMenuItem?
    private var clickThroughMenuItem: NSMenuItem?
    private var alwaysOnTopMenuItem: NSMenuItem?
    private var chromeMenuItem: NSMenuItem?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.applicationIconImage = makeApplicationIcon()

        state = AppState()
        readerPanelController = ReaderPanelController(state: state)
        settingsWindowController = SettingsWindowController(state: state)
        state.panelController = readerPanelController
        state.showSettingsHandler = { [weak self] in
            self?.settingsWindowController.present()
        }

        setupMainMenu()
        setupStatusItem()

        globalHotKey = GlobalHotKey { [weak self] in
            self?.state.rescueReader()
        }
        state.setRescueHotKeyAvailability(globalHotKey?.isRegistered == true)

        readerPanelController.showReader(makeKey: true)
        NSApp.activate(ignoringOtherApps: true)
        isReady = true

        if let pendingBookURL = pendingOpenURLs.first(where: BookLoader.isSupported(url:)) {
            pendingOpenURLs.removeAll()
            state.openBook(at: pendingBookURL)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.state.loadLastBookIfAvailable()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        state?.flushProgress()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard isReady else {
            pendingOpenURLs.append(contentsOf: urls)
            return
        }
        guard let firstSupportedURL = urls.first(where: BookLoader.isSupported(url:)) else { return }
        state.openBook(at: firstSupportedURL)
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        state.showReader()
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func menuWillOpen(_ menu: NSMenu) {
        showHideMenuItem?.title = state.isReaderVisible ? "隐藏阅读器" : "显示阅读器"
        clickThroughMenuItem?.state = state.clickThrough ? .on : .off
        clickThroughMenuItem?.isEnabled = state.rescueHotKeyAvailable
        clickThroughMenuItem?.title = state.rescueHotKeyAvailable
            ? "鼠标穿透"
            : "鼠标穿透（⌥⌘R 不可用）"
        alwaysOnTopMenuItem?.state = state.alwaysOnTop ? .on : .off
        chromeMenuItem?.title = state.isChromeHidden ? "显示阅读控件" : "隐藏阅读控件"
        chromeMenuItem?.isEnabled = state.currentBook != nil
    }

    @objc private func openBook(_ sender: Any?) {
        state.openBookPanel()
    }

    @objc private func toggleReaderVisibility(_ sender: Any?) {
        if state.isReaderVisible {
            state.hideReader()
        } else {
            state.showReader()
        }
    }

    @objc private func rescueReader(_ sender: Any?) {
        state.rescueReader()
    }

    @objc private func previousPage(_ sender: Any?) {
        state.previousPage()
    }

    @objc private func nextPage(_ sender: Any?) {
        state.nextPage()
    }

    @objc private func toggleClickThrough(_ sender: Any?) {
        state.toggleClickThrough()
    }

    @objc private func toggleReaderChrome(_ sender: Any?) {
        state.toggleReaderChrome()
    }

    @objc private func toggleAlwaysOnTop(_ sender: Any?) {
        state.alwaysOnTop.toggle()
    }

    @objc private func showSettings(_ sender: Any?) {
        state.showSettings()
    }

    @objc private func quitApplication(_ sender: Any?) {
        NSApp.terminate(nil)
    }

    private func setupStatusItem() {
        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(
            systemSymbolName: "book.pages",
            accessibilityDescription: "FloatReader"
        )
        statusItem.button?.toolTip = "FloatReader · ⌥⌘R 恢复操作与阅读控件"

        let menu = NSMenu(title: "FloatReader")
        menu.delegate = self

        let showHideItem = NSMenuItem(
            title: "隐藏阅读器",
            action: #selector(toggleReaderVisibility(_:)),
            keyEquivalent: ""
        )
        showHideItem.target = self
        menu.addItem(showHideItem)
        showHideMenuItem = showHideItem

        let rescueItem = NSMenuItem(
            title: "恢复操作（⌥⌘R）",
            action: #selector(rescueReader(_:)),
            keyEquivalent: ""
        )
        rescueItem.target = self
        menu.addItem(rescueItem)

        let chromeItem = NSMenuItem(
            title: "隐藏阅读控件",
            action: #selector(toggleReaderChrome(_:)),
            keyEquivalent: ""
        )
        chromeItem.target = self
        menu.addItem(chromeItem)
        chromeMenuItem = chromeItem

        menu.addItem(.separator())

        let openItem = NSMenuItem(
            title: "打开书籍…",
            action: #selector(openBook(_:)),
            keyEquivalent: "o"
        )
        openItem.keyEquivalentModifierMask = [.command]
        openItem.target = self
        menu.addItem(openItem)

        let previousItem = NSMenuItem(
            title: "上一页",
            action: #selector(previousPage(_:)),
            keyEquivalent: "["
        )
        previousItem.keyEquivalentModifierMask = [.command]
        previousItem.target = self
        menu.addItem(previousItem)

        let nextItem = NSMenuItem(
            title: "下一页",
            action: #selector(nextPage(_:)),
            keyEquivalent: "]"
        )
        nextItem.keyEquivalentModifierMask = [.command]
        nextItem.target = self
        menu.addItem(nextItem)

        menu.addItem(.separator())

        let clickThroughItem = NSMenuItem(
            title: "鼠标穿透",
            action: #selector(toggleClickThrough(_:)),
            keyEquivalent: ""
        )
        clickThroughItem.target = self
        menu.addItem(clickThroughItem)
        clickThroughMenuItem = clickThroughItem

        let alwaysOnTopItem = NSMenuItem(
            title: "窗口置顶",
            action: #selector(toggleAlwaysOnTop(_:)),
            keyEquivalent: ""
        )
        alwaysOnTopItem.target = self
        menu.addItem(alwaysOnTopItem)
        alwaysOnTopMenuItem = alwaysOnTopItem

        let settingsItem = NSMenuItem(
            title: "设置…",
            action: #selector(showSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 FloatReader",
            action: #selector(quitApplication(_:)),
            keyEquivalent: "q"
        )
        quitItem.keyEquivalentModifierMask = [.command]
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
        self.statusItem = statusItem
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu(title: "Main Menu")

        let appMenuItem = NSMenuItem()
        let appMenu = NSMenu(title: "FloatReader")
        appMenu.addItem(
            withTitle: "关于 FloatReader",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        ).target = NSApp
        appMenu.addItem(.separator())

        let settingsItem = NSMenuItem(
            title: "设置…",
            action: #selector(showSettings(_:)),
            keyEquivalent: ","
        )
        settingsItem.target = self
        appMenu.addItem(settingsItem)
        appMenu.addItem(.separator())

        let hideItem = NSMenuItem(
            title: "隐藏 FloatReader",
            action: #selector(NSApplication.hide(_:)),
            keyEquivalent: "h"
        )
        hideItem.target = NSApp
        appMenu.addItem(hideItem)
        appMenu.addItem(.separator())

        let quitItem = NSMenuItem(
            title: "退出 FloatReader",
            action: #selector(quitApplication(_:)),
            keyEquivalent: "q"
        )
        quitItem.target = self
        appMenu.addItem(quitItem)
        appMenuItem.submenu = appMenu
        mainMenu.addItem(appMenuItem)

        let fileMenuItem = NSMenuItem()
        let fileMenu = NSMenu(title: "文件")
        let openItem = NSMenuItem(
            title: "打开书籍…",
            action: #selector(openBook(_:)),
            keyEquivalent: "o"
        )
        openItem.target = self
        fileMenu.addItem(openItem)
        fileMenuItem.submenu = fileMenu
        mainMenu.addItem(fileMenuItem)

        let readingMenuItem = NSMenuItem()
        let readingMenu = NSMenu(title: "阅读")
        let previousItem = NSMenuItem(
            title: "上一页",
            action: #selector(previousPage(_:)),
            keyEquivalent: "["
        )
        previousItem.target = self
        readingMenu.addItem(previousItem)
        let nextItem = NSMenuItem(
            title: "下一页",
            action: #selector(nextPage(_:)),
            keyEquivalent: "]"
        )
        nextItem.target = self
        readingMenu.addItem(nextItem)
        readingMenu.addItem(.separator())

        let chromeItem = NSMenuItem(
            title: "显示/隐藏阅读控件",
            action: #selector(toggleReaderChrome(_:)),
            keyEquivalent: "t"
        )
        chromeItem.keyEquivalentModifierMask = [.command, .option]
        chromeItem.target = self
        readingMenu.addItem(chromeItem)
        let rescueItem = NSMenuItem(
            title: "恢复阅读器操作",
            action: #selector(rescueReader(_:)),
            keyEquivalent: "r"
        )
        rescueItem.keyEquivalentModifierMask = [.command, .option]
        rescueItem.target = self
        readingMenu.addItem(rescueItem)
        readingMenuItem.submenu = readingMenu
        mainMenu.addItem(readingMenuItem)

        NSApp.mainMenu = mainMenu
    }

    private func makeApplicationIcon() -> NSImage {
        let size = NSSize(width: 512, height: 512)
        return NSImage(size: size, flipped: false) { rect in
            let insetRect = rect.insetBy(dx: 34, dy: 34)
            let path = NSBezierPath(roundedRect: insetRect, xRadius: 104, yRadius: 104)
            NSColor.controlAccentColor.setFill()
            path.fill()

            let symbolConfiguration = NSImage.SymbolConfiguration(
                pointSize: 230,
                weight: .medium
            ).applying(
                NSImage.SymbolConfiguration(paletteColors: [.white])
            )

            guard let symbol = NSImage(
                systemSymbolName: "book.pages.fill",
                accessibilityDescription: "FloatReader"
            )?.withSymbolConfiguration(symbolConfiguration) else { return true }

            let symbolSize = symbol.size
            let symbolRect = NSRect(
                x: rect.midX - symbolSize.width / 2,
                y: rect.midY - symbolSize.height / 2,
                width: symbolSize.width,
                height: symbolSize.height
            )
            symbol.draw(
                in: symbolRect,
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: nil
            )
            return true
        }
    }
}
