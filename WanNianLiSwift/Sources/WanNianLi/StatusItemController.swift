import AppKit
import Combine
import LunarCore
import OSLog
import SwiftUI

/// 菜单栏图标及日历弹出窗口
@MainActor
final class StatusItemController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let calendarMenu = NSMenu(title: "万年历")
    private lazy var hostingView = NSHostingView(rootView: CalendarView(model: model, menu: menu, store: store))
    private var isMenuOpen = false
    private let store: DataStore
    private let model: CalendarViewModel
    private let menu = AppMenu()
    private let sessionLogger = Logger(subsystem: "WanNianLiSwift", category: "MenuBarSession")

    private var shownDay: SolarDate?
    private var timer: Timer?
    private var keyMonitor: Any?
    private var layoutObserver: AnyCancellable?
    private var updateWindow: UpdateHolidaysWindowController?
    private var customEventsWindow: CustomEventsWindowController?
    private var dataObserver: AnyCancellable?

    override convenience init() { self.init(store: .shared) }

    init(store: DataStore) {
        self.store = store
        model = CalendarViewModel(store: store)
        super.init()

        // 记住用户按住 Command 键拖动后的图标位置
        statusItem.autosaveName = "WanNianLiSwift"

        menu.onUpdateHolidays = { [weak self] in self?.showUpdateWindow() }
        menu.onEditCustomEvents = { [weak self] in self?.showCustomEventsWindow() }
        menu.onDismiss = { [weak self] in self?.closeCalendarMenu() }

        // 直接绑定系统菜单，由 AppKit 管理整块按钮区域、高亮、外部点击和 Esc。
        calendarMenu.autoenablesItems = false
        calendarMenu.showsStateColumn = false
        calendarMenu.delegate = self
        hostingView.sizingOptions = .intrinsicContentSize
        resizeCalendarView()
        let item = NSMenuItem(title: "日历", action: nil, keyEquivalent: "")
        item.view = hostingView
        calendarMenu.addItem(item)
        statusItem.menu = calendarMenu
        updateAppearance()
        traceSession("init")

        // NSMenuItem 按 view.frame 布局；跟踪期间也同步 SwiftUI 内容的尺寸变化。
        layoutObserver = model.objectWillChange.merge(with: store.objectWillChange).sink { [weak self] _ in
            RunLoop.main.perform(inModes: [.common]) { [weak self] in
                MainActor.assumeIsolated { self?.resizeCalendarView() }
            }
        }

        refreshIcon()
        // 节日设置、假日信息变化时，更新图标的提示文字
        dataObserver = store.$data.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.shownDay = nil
                self?.refreshIcon()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(updateAppearance),
                                               name: AppearanceMode.didChange, object: nil)
        // 每 5 秒检查一次日期是否变化
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshIcon() }
        }
    }

    private func refreshIcon() {
        let today = SolarDate.today
        guard today != shownDay, let button = statusItem.button else { return }
        shownDay = today
        model.refreshToday()
        button.image = MenuBarIcon.image(day: today.day)
        let day = CalendarDay(date: today, data: store.data)
        button.toolTip = "\(day.solarText) \(day.weekdayName)\n\(day.lunarText)"
    }

    // MARK: - 日历菜单

    /// 只记录生命周期和事件类型，不记录日历数据、键盘文字或鼠标位置。
    private func traceSession(_ phase: String, event: NSEvent? = nil) {
        let event = event ?? NSApp.currentEvent
        let type = event.map { String(describing: $0.type) } ?? "none"
        let ownButtonWindow = event?.window != nil && event?.window === statusItem.button?.window
        sessionLogger.notice("\(phase, privacy: .public) open=\(self.isMenuOpen) active=\(NSApp.isActive) main=\(Thread.isMainThread) event=\(type, privacy: .public) buttonWindow=\(ownButtonWindow)")
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === calendarMenu else { return }
        // 每次打开时回到今天；在跟踪开始前完成内容和尺寸更新。
        model.showToday()
        refreshIcon()
        updateAppearance()
        resizeCalendarView()
    }

    func menuWillOpen(_ menu: NSMenu) {
        guard menu === calendarMenu else { return }
        isMenuOpen = true
        #if DEBUG
        testMenuBegins += 1
        #endif
        traceSession("menu.willOpen")
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isMenuOpen, let window = self.hostingView.window,
                  event.window === window else { return event }
            // 只处理日历自己的导航键；Esc 和子菜单的键盘交互交给系统。
            return self.handleKey(event) ? nil : event
        }
    }

    func menuDidClose(_ menu: NSMenu) {
        guard menu === calendarMenu else { return }
        isMenuOpen = false
        #if DEBUG
        testMenuEnds += 1
        #endif
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        traceSession("menu.didClose")
    }

    private func closeCalendarMenu() {
        traceSession("close.request")
        calendarMenu.cancelTrackingWithoutAnimation()
    }

    private func resizeCalendarView() {
        hostingView.layoutSubtreeIfNeeded()
        let size = hostingView.fittingSize
        guard size.width > 0, size.height > 0 else { return }
        let rounded = NSSize(width: ceil(size.width), height: ceil(size.height))
        if hostingView.frame.size != rounded { hostingView.setFrameSize(rounded) }
    }

    @objc private func updateAppearance() {
        let appearance = NSApp.appearance ?? NSApp.effectiveAppearance
        calendarMenu.appearance = appearance
        hostingView.appearance = appearance
    }

    /// 键盘控制：← 上一年，→ 下一年，↑ 上一月，↓ 下一月，↵ 回到今天
    private func handleKey(_ event: NSEvent) -> Bool {
        let moved: Bool
        switch event.keyCode {
        case 123: moved = model.moveYear(by: -1)
        case 124: moved = model.moveYear(by: 1)
        case 126: moved = model.moveMonth(by: -1)
        case 125: moved = model.moveMonth(by: 1)
        case 36, 76: model.showToday(); moved = true
        default: return false
        }
        if !moved { NSSound.beep() }
        return true
    }

    // MARK: - 自定义日期

    private func showCustomEventsWindow() {
        closeCalendarMenu()
        // 等系统退出菜单跟踪循环后再激活辅助窗口。
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.presentCustomEventsWindow() }
        }
    }

    private func presentCustomEventsWindow() {
        if customEventsWindow == nil {
            customEventsWindow = CustomEventsWindowController(store: store) { [weak self] in
                self?.customEventsWindow = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        customEventsWindow?.showWindow(nil)
        customEventsWindow?.window?.makeKeyAndOrderFront(nil)
    }

    #if DEBUG
    func testOpenCustomEventsFromCalendar() { menu.onEditCustomEvents() }
    func testOpenUpdateWindowFromCalendar() { menu.onUpdateHolidays() }

    private(set) var testMenuBegins = 0
    private(set) var testMenuEnds = 0
    var testUsesSystemMenu: Bool {
        statusItem.menu === calendarMenu && calendarMenu.delegate === self &&
        statusItem.expandedInterfaceDelegate == nil && statusItem.button?.action == nil &&
        calendarMenu.numberOfItems == 1 && calendarMenu.item(at: 0)?.view === hostingView
    }
    func testPrepareCalendarContent() { menuNeedsUpdate(calendarMenu) }
    var testCalendarView: NSView { hostingView }
    var testCalendarModel: CalendarViewModel { model }
    func testTrackMenu() {
        guard let button = statusItem.button else { return }
        calendarMenu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.minY), in: button)
    }
    var testButtonBounds: NSRect? {
        guard let button = statusItem.button else { return nil }
        return button.convert(button.bounds, to: nil)
    }
    var testButtonWindow: NSWindow? { statusItem.button?.window }
    var testButtonLocation: NSPoint? {
        guard let button = statusItem.button else { return nil }
        return button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    }
    var testMenuWindow: NSWindow? { hostingView.window }
    func testCancelMenu() { closeCalendarMenu() }
    var testIsMenuOpen: Bool { isMenuOpen }
    var testHasKeyMonitor: Bool { keyMonitor != nil }
    var testIsStatusItemHighlighted: Bool { statusItem.button?.isHighlighted == true }
    #endif

    // MARK: - 更新假日信息

    private func showUpdateWindow() {
        closeCalendarMenu()
        RunLoop.main.perform(inModes: [.default]) { [weak self] in
            MainActor.assumeIsolated { self?.presentUpdateWindow() }
        }
    }

    private func presentUpdateWindow() {
        if updateWindow == nil {
            updateWindow = UpdateHolidaysWindowController(store: store) { [weak self] in
                self?.updateWindow = nil
            }
        }
        NSApp.activate(ignoringOtherApps: true)
        updateWindow?.showWindow(nil)
        updateWindow?.window?.makeKeyAndOrderFront(nil)
    }
}
