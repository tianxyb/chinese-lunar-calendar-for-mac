import AppKit
import Combine
import LunarCore
import SwiftUI

/// 菜单栏图标及日历弹出窗口
@MainActor
final class StatusItemController: NSObject, NSPopoverDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let popover = NSPopover()
    private let store: DataStore
    private let model: CalendarViewModel
    private let menu = AppMenu()

    private var shownDay: SolarDate?
    private var timer: Timer?
    private var keyMonitor: Any?
    private var clickMonitor: Any?
    private var globalClickMonitor: Any?
    private var updateWindow: UpdateHolidaysWindowController?
    private var customEventsWindow: CustomEventsWindowController?
    private var toggleState = PopoverToggleState()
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

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover)
            button.sendAction(on: [.leftMouseDown, .rightMouseDown])
        }

        let hosting = NSHostingController(rootView: CalendarView(model: model, menu: menu))
        hosting.sizingOptions = .preferredContentSize
        popover.contentViewController = hosting
        // 菜单栏按钮和外部点击由同一套逻辑处理，避免系统自动关闭与按钮 action 重复切换。
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.delegate = self

        refreshIcon()
        // 节日设置、假日信息变化时，更新图标的提示文字
        dataObserver = store.$data.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.shownDay = nil
                self?.refreshIcon()
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidBecomeActive),
                                               name: NSApplication.didBecomeActiveNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(applicationDidResignActive),
                                               name: NSApplication.didResignActiveNotification, object: nil)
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

    // MARK: - 弹出窗口

    @objc private func togglePopover() {
        // 按钮的 mouseUp 会清除跟踪高亮，在本次按钮事件结束后恢复弹窗的实际状态。
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.statusItem.button?.highlight(self.popover.isShown && !self.toggleState.isClosing)
        }
        switch toggleState.toggle(isShown: popover.isShown) {
        case .show: showPopover()
        case .close: popover.performClose(nil)
        case .none: break
        }
    }

    private func closePopover() {
        // 打开辅助窗口时，不再执行关闭动画期间积累的重新打开意图。
        toggleState.cancelReopen()
        popover.performClose(nil)
    }

    private func showPopover() {
        guard let button = statusItem.button else { return }
        #if DEBUG
        testPopoverShowRequests += 1
        #endif
        // 每次打开时回到今天
        model.showToday()
        refreshIcon()

        updateAppearance()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        button.highlight(true)
        NSApp.activate(ignoringOtherApps: true)
        popover.contentViewController?.view.window?.makeKey()

        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.popover.isShown else { return event }
            return self.handleKey(event) ? nil : event
        }
        installClickMonitors()
    }

    private func installClickMonitors() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        clickMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.closePopoverIfOutside(event)
            return event
        }
        // 全局监控仅接收其他应用的点击，本应用的点击由上面的本地监控处理。
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] event in
            self?.handleGlobalClick(event)
        }
    }

    private func handleGlobalClick(_ event: NSEvent) {
        // 菜单栏点击可能没有本应用的窗口归属，仍须留给按钮 action 切换。
        guard !isStatusItemClick(event) else { return }
        closePopover()
    }

    private func isStatusItemClick(_ event: NSEvent) -> Bool {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown else { return false }
        let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
        return isStatusItemLocation(point)
    }

    private func isStatusItemLocation(_ point: NSPoint) -> Bool {
        guard let button = statusItem.button, let window = button.window else { return false }
        return window.convertToScreen(button.convert(button.bounds, to: nil)).contains(point)
    }

    private func closePopoverIfOutside(_ event: NSEvent) {
        guard popover.isShown || toggleState.isClosing else { return }
        if let buttonWindow = statusItem.button?.window, event.window === buttonWindow { return }
        guard !isStatusItemClick(event) else { return }
        var window = event.window
        while let current = window {
            if current === popover.contentViewController?.view.window { return }
            // 保留日历内的子窗口、菜单和仅在需要时成为 key 的面板的交互。
            if let panel = current as? NSPanel, panel.becomesKeyOnlyIfNeeded { return }
            window = current.parent
        }
        closePopover()
    }

    // 应用激活是异步的，弹出窗口显示时可能还没激活，这里再次让它成为键盘焦点窗口，
    // 否则方向键、回车无法控制日历
    func popoverDidShow(_ notification: Notification) {
        popover.contentViewController?.view.window?.makeKey()
        installOpaqueBackground()
    }

    /// 弹出窗口默认跟随菜单栏按钮的外观，而不是 NSApp.appearance，这里显式设置
    @objc private func updateAppearance() {
        popover.appearance = NSApp.appearance ?? NSApp.effectiveAppearance
        popover.contentViewController?.view.window?.contentView?.superview?.subviews
            .filter { $0 is PopoverBackgroundView }
            .forEach { $0.needsDisplay = true }
    }

    /// 把弹出窗口箭头部分的半透明材质也换成不透明背景。
    /// 依赖 NSPopover 内部的视图层级（contentView.superview），如果系统改变了层级，
    /// 只有箭头会恢复为半透明，内容区域的背景由 CalendarView 自己绘制，不受影响
    private func installOpaqueBackground() {
        guard let frameView = popover.contentViewController?.view.window?.contentView?.superview,
              !frameView.subviews.contains(where: { $0 is PopoverBackgroundView }) else { return }
        let background = PopoverBackgroundView(frame: frameView.bounds)
        background.autoresizingMask = [.width, .height]
        frameView.addSubview(background, positioned: .below, relativeTo: nil)
    }

    @objc private func applicationDidBecomeActive() {
        if popover.isShown { popover.contentViewController?.view.window?.makeKey() }
    }

    @objc private func applicationDidResignActive() {
        handleResignActive(mouseLocation: NSEvent.mouseLocation, pressedButtons: NSEvent.pressedMouseButtons)
    }

    private func handleResignActive(mouseLocation: NSPoint, pressedButtons: Int) {
        // 点击菜单栏可能先改变激活状态，不能在按钮 action 前关闭弹窗。
        guard pressedButtons & 3 == 0 || !isStatusItemLocation(mouseLocation) else { return }
        closePopover()
    }

    func popoverWillClose(_ notification: Notification) {
        toggleState.willClose()
    }

    func popoverDidClose(_ notification: Notification) {
        let shouldReopen = toggleState.didClose()
        statusItem.button?.highlight(false)
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor) }
        clickMonitor = nil
        globalClickMonitor = nil
        if shouldReopen { showPopover() }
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
        case 53: closePopover(); return true
        default: return false
        }
        if !moved { NSSound.beep() }
        return true
    }

    // MARK: - 自定义日期

    private func showCustomEventsWindow() {
        closePopover()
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
    func testOpenCustomEventsFromCalendar() {
        showPopover()
        menu.onEditCustomEvents()
    }

    func testOpenUpdateWindowFromCalendar() {
        showPopover()
        menu.onUpdateHolidays()
    }

    func testTogglePopover() {
        togglePopover()
    }

    private(set) var testPopoverShowRequests = 0
    var testButtonWindow: NSWindow? { statusItem.button?.window }
    var testButtonLocation: NSPoint? {
        guard let button = statusItem.button else { return nil }
        return button.convert(NSPoint(x: button.bounds.midX, y: button.bounds.midY), to: nil)
    }
    func testHandleGlobalClick(_ event: NSEvent) { handleGlobalClick(event) }
    func testHandleLocalClick(_ event: NSEvent) { closePopoverIfOutside(event) }
    func testHandleResignActive(mouseLocation: NSPoint, pressedButtons: Int) {
        handleResignActive(mouseLocation: mouseLocation, pressedButtons: pressedButtons)
    }
    var testPopoverWindow: NSWindow? { popover.contentViewController?.view.window }
    var testHasClickMonitors: Bool { clickMonitor != nil && globalClickMonitor != nil }

    func testClosePopoverExternally() {
        popover.performClose(nil)
    }

    var testIsPopoverShown: Bool { popover.isShown }
    var testIsPopoverClosing: Bool { toggleState.isClosing }
    var testHasKeyMonitor: Bool { keyMonitor != nil }
    var testIsStatusItemHighlighted: Bool { statusItem.button?.isHighlighted == true }
    #endif

    // MARK: - 更新假日信息

    private func showUpdateWindow() {
        closePopover()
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


/// 保存关闭动画期间的最终开关意图；只有菜单栏按钮 action 执行切换。
struct PopoverToggleState {
    enum Action: Equatable {
        case show, close, none
    }

    private(set) var isClosing = false
    private var shouldReopen = false

    mutating func toggle(isShown: Bool) -> Action {
        if isClosing {
            shouldReopen.toggle()
            return .none
        }
        return isShown ? .close : .show
    }

    mutating func willClose() {
        isClosing = true
        shouldReopen = false
    }

    mutating func didClose() -> Bool {
        isClosing = false
        let reopen = shouldReopen
        shouldReopen = false
        return reopen
    }

    mutating func cancelReopen() {
        shouldReopen = false
    }
}

/// 弹出窗口的不透明背景
private final class PopoverBackgroundView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        Palette.nsBackground.setFill()
        bounds.fill()
    }
}
