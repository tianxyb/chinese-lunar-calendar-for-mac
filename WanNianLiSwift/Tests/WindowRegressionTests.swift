import AppKit
import CoreGraphics
import Foundation

@MainActor
final class WindowTestDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusItemController?
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let suite = "window-regressions-" + UUID().uuidString
    private lazy var preferences = UserDefaults(suiteName: suite)!
    private lazy var store = DataStore(supportDirectory: directory, defaults: preferences)

    func applicationDidFinishLaunching(_ notification: Notification) {
        controller = StatusItemController(store: store)
        schedule(after: 60) { [self] in require(false, "窗口回归测试超时") }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await checkContentWindows()
            if CommandLine.arguments.contains("--native-events") {
                require(CGPreflightPostEventAccess(), "原生菜单栏事件测试需要系统鼠标注入权限；不会主动请求权限")
                checkNativeWindows()
            } else {
                print("未执行真实菜单栏点击测试：--native-events 需要系统鼠标注入权限；程序性菜单跟踪不等同于按钮点击")
                finishTests()
            }
        }
    }

    private func finishTests() {
        preferences.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: directory)
        NSApp.terminate(nil)
    }

    private func schedule(after interval: TimeInterval, _ action: @escaping @MainActor () -> Void) {
        let timer = Timer(timeInterval: interval, repeats: false) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .eventTracking)
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("失败：\(message)\n".utf8))
            preferences.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
            exit(1)
        }
    }


    private func sendButtonClick(at point: NSPoint? = nil,
                                 type: NSEvent.EventType = .leftMouseDown, count: Int = 1) {
        guard let window = controller?.testButtonWindow, let location = point ?? controller?.testButtonLocation else {
            require(false, "菜单栏按钮没有可派发事件的窗口")
            return
        }
        sendClick(to: window, at: location, type: type, count: count)
    }

    private func sendClick(to window: NSWindow, at location: NSPoint,
                           type: NSEvent.EventType = .leftMouseDown, count: Int = 1) {
        let screenPoint = window.convertPoint(toScreen: location)
        let quartzPoint = CGPoint(x: screenPoint.x, y: CGDisplayBounds(CGMainDisplayID()).maxY - screenPoint.y)
        let right = type == .rightMouseDown
        for eventType in [right ? CGEventType.rightMouseDown : .leftMouseDown,
                          right ? CGEventType.rightMouseUp : .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: nil, mouseType: eventType,
                                      mouseCursorPosition: quartzPoint, mouseButton: right ? .right : .left) else {
                require(false, "系统鼠标事件构造失败")
                return
            }
            event.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            event.post(tap: .cghidEventTap)
        }
    }

    private func requireMenu(open: Bool, context: String) {
        guard let controller else { require(false, "菜单栏控制器不存在"); return }
        require(controller.testIsMenuOpen == open, "\(context)：菜单开关状态错误")
        require(controller.testHasKeyMonitor == open, "\(context)：键盘监控状态错误")
        require(controller.testMenuBegins - controller.testMenuEnds == (open ? 1 : 0),
                "\(context)：菜单开始/结束不平衡")
    }

    private func checkContentWindows() async {
        guard let controller else { require(false, "菜单栏控制器不存在"); return }
        require(controller.testUsesSystemMenu, "未绑定系统菜单，或仍使用手动 action / expandedInterfaceDelegate")
        controller.testPrepareCalendarContent()
        let model = controller.testCalendarModel
        require(controller.testCalendarView.frame.width == 464 && controller.testCalendarView.frame.height > 400,
                "日历内容尺寸异常：\(controller.testCalendarView.frame)")
        model.setYear(1901)
        model.setMonth(1)
        require(!model.moveYear(by: -1) && !model.moveMonth(by: -1), "导航越过下限")
        model.setYear(2099)
        model.setMonth(12)
        require(!model.moveYear(by: 1) && !model.moveMonth(by: 1), "导航越过上限")
        controller.testPrepareCalendarContent()
        require(model.year == model.today.year && model.month == model.today.month, "菜单打开前未回到今天")
        print("ok   系统菜单配置、SwiftUI 内容尺寸、导航边界和打开前回到今天")

        let expandedSize = controller.testCalendarView.frame.size
        let upcomingNames = model.upcoming.map(\.name)
        store.setShowUpcomingSection(false)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let collapsedSize = controller.testCalendarView.frame.size
        require(collapsedSize.width == expandedSize.width && collapsedSize.height < expandedSize.height,
                "关闭接下来栏目后尺寸未收起：展开=\(expandedSize)，收起=\(collapsedSize)")
        store.setShowUpcomingSection(true)
        try? await Task.sleep(nanoseconds: 200_000_000)
        require(controller.testCalendarView.frame.size == expandedSize, "重新开启接下来栏目未恢复原尺寸")

        schedule(after: 0.2) { [self] in
            requireMenu(open: true, context: "栏目切换前")
            guard let expandedWindowSize = controller.testMenuWindow?.frame.size else {
                require(false, "栏目切换前菜单窗口不存在")
                return
            }
            store.setShowUpcomingSection(false)
            schedule(after: 0.2) { [self] in
                requireMenu(open: true, context: "菜单跟踪期间关闭栏目")
                require(controller.testCalendarView.frame.size == collapsedSize,
                        "跟踪期间关闭栏目未同步内容尺寸：\(controller.testCalendarView.frame.size)")
                require(model.upcoming.map(\.name) == upcomingNames && model.year == model.today.year
                        && model.month == model.today.month, "显示开关改变了即将到来数据或当前月份")
                require(controller.testMenuWindow?.frame.width == expandedWindowSize.width
                        && (controller.testMenuWindow?.frame.height ?? expandedWindowSize.height) < expandedWindowSize.height,
                        "跟踪期间关闭栏目未缩小菜单窗口或宽度发生变化")
                store.setShowUpcomingSection(true)
                schedule(after: 0.2) { [self] in
                    requireMenu(open: true, context: "菜单跟踪期间重新开启栏目")
                    require(controller.testCalendarView.frame.size == expandedSize, "跟踪期间开启栏目未恢复内容尺寸")
                    require(controller.testMenuWindow?.frame.size == expandedWindowSize, "跟踪期间开启栏目未恢复菜单窗口")
                    controller.testCancelMenu()
                }
            }
        }
        controller.testTrackMenu()
        requireMenu(open: false, context: "栏目切换后取消跟踪")
        print("ok   接下来栏目开关、宽高变化、即将到来数据保持和菜单跟踪期间尺寸同步")

        // 真正运行 NSMenu 跟踪循环，定时取消；不直接调用 willOpen / didClose 委托。
        // 这验证菜单本身的生命周期，不代表真实菜单栏按钮点击已通过。
        for _ in 0..<3 {
            let begins = controller.testMenuBegins
            schedule(after: 0.2) { [self] in
                requireMenu(open: true, context: "程序性菜单跟踪")
                require(controller.testMenuWindow != nil, "菜单没有承载日历的窗口")
                controller.testCancelMenu()
            }
            controller.testTrackMenu()
            require(controller.testMenuBegins == begins + 1, "程序性菜单未开始跟踪")
            requireMenu(open: false, context: "取消菜单跟踪")
        }
        controller.testCancelMenu()
        requireMenu(open: false, context: "重复取消")
        print("ok   程序性菜单跟踪、取消和重复取消的生命周期及监控清理（非按钮点击）")

        schedule(after: 0.2) { controller.testOpenCustomEventsFromCalendar() }
        controller.testTrackMenu()
        requireMenu(open: false, context: "自定义日期入口结束菜单跟踪")
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let window = NSApp.windows.first(where: { $0.title == "自定义日期" && $0.isVisible }),
              let visible = window.screen?.visibleFrame else {
            require(false, "自定义日期窗口未出现")
            return
        }
        require(visible.contains(window.frame) && window.occlusionState.contains(.visible),
                "自定义日期窗口不在屏幕内或不可见：frame=\(window.frame)，screen=\(visible)，contains=\(visible.contains(window.frame))，visible=\(window.occlusionState.contains(.visible))，active=\(NSApp.isActive)")
        window.close()
        await Task.yield()
        schedule(after: 0.2) { controller.testOpenUpdateWindowFromCalendar() }
        controller.testTrackMenu()
        requireMenu(open: false, context: "更新假日入口结束菜单跟踪")
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let update = NSApp.windows.first(where: { $0.title == "更新假日信息" && $0.isVisible }),
              let screen = update.screen?.visibleFrame else {
            require(false, "更新假日信息窗口未出现")
            return
        }
        require(screen.contains(update.frame) && update.occlusionState.contains(.visible), "更新假日信息窗口不可见或超出屏幕")
        update.close()
        print("ok   菜单跟踪结束后两个辅助窗口可见且位于屏幕内")
    }

    private enum NativeStep {
        case action(() -> Void)
        case wait(Bool, String)
        case pause(TimeInterval)
    }
    private var nativeSteps: [NativeStep] = []
    private var nativeIndex = 0
    private var waitDeadline: TimeInterval?
    private var beginsBeforeClick = 0

    private func checkNativeWindows() {
        guard let controller, let bounds = controller.testButtonBounds else {
            require(false, "菜单栏按钮没有点击区域")
            return
        }
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            for interval in [0.02, 0.08] {
                for count in [2, 3, 4, 8] {
                    nativeSteps += [.action { controller.testCancelMenu() }, .wait(false, "快速点击前关闭"),
                                    .action { self.beginsBeforeClick = controller.testMenuBegins }]
                    for index in 1...count {
                        nativeSteps += [.action { self.sendButtonClick(type: type, count: index) }, .pause(interval)]
                    }
                    nativeSteps += [.pause(0.1), .wait(count % 2 == 1, "快速 \(count) 次点击"), .action {
                        self.require(controller.testMenuBegins == self.beginsBeforeClick + (count + 1) / 2,
                                     "快速点击丢失或重复打开")
                    }]
                }
            }
        }
        let points = [
            NSPoint(x: bounds.midX, y: bounds.midY),
            NSPoint(x: bounds.minX + 1, y: bounds.midY),
            NSPoint(x: bounds.maxX - 1, y: bounds.midY),
            NSPoint(x: bounds.midX, y: bounds.minY + 1),
            NSPoint(x: bounds.midX, y: bounds.maxY - 1),
            NSPoint(x: bounds.minX + 1, y: bounds.minY + 1),
            NSPoint(x: bounds.maxX - 1, y: bounds.minY + 1),
            NSPoint(x: bounds.minX + 1, y: bounds.maxY - 1),
            NSPoint(x: bounds.maxX - 1, y: bounds.maxY - 1),
        ]
        nativeSteps += [.action { controller.testCancelMenu() }, .wait(false, "边缘点击前关闭")]
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            for point in points {
                nativeSteps += [.action { self.sendButtonClick(at: point, type: type) },
                                .wait(true, "菜单项中心/边缘打开"),
                                .action { self.beginsBeforeClick = controller.testMenuBegins },
                                .action { self.sendButtonClick(at: point, type: type, count: 2) },
                                .wait(false, "菜单项中心/边缘关闭"), .pause(0.35), .action {
                    self.requireMenu(open: false, context: "关闭后保持关闭")
                    self.require(controller.testMenuBegins == self.beginsBeforeClick, "同一次关闭点击重新打开")
                }]
            }
        }
        nativeSteps += [.action { self.sendButtonClick() }, .wait(true, "程序性取消前打开"),
                        .action { controller.testCancelMenu() }, .wait(false, "程序性取消"),
                        .action { self.sendButtonClick() }, .wait(true, "取消后立即打开"),
                        .action { self.sendKey(53) }, .wait(false, "未点击日历时 Esc 关闭")]
        nativeSteps += [.action { self.sendButtonClick() }, .wait(true, "内部点击前打开"), .action {
            guard let window = controller.testMenuWindow else { self.require(false, "日历菜单窗口不存在"); return }
            let view = controller.testCalendarView
            let point = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
            self.sendClick(to: window, at: point)
        }, .pause(0.1), .wait(true, "点击日历内部不关闭"),
                        .action { self.sendButtonClick() }, .wait(false, "点击日历后图标关闭")]
        let outside = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 100, height: 100),
                               styleMask: .borderless, backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        nativeSteps += [.action { outside.orderFront(nil) }, .action { self.sendButtonClick() },
                        .wait(true, "未点击日历时外部点击前打开"),
                        .action { self.sendClick(to: outside, at: NSPoint(x: 10, y: 10)) },
                        .wait(false, "未取得日历焦点也能外部关闭"), .action { outside.close() }]
        for (title, action) in [("自定义日期", controller.testOpenCustomEventsFromCalendar),
                                ("更新假日信息", controller.testOpenUpdateWindowFromCalendar)] {
            nativeSteps += [.action { self.sendButtonClick() }, .wait(true, "\(title)入口前打开"),
                            .action(action), .wait(false, "\(title)入口关闭菜单"), .pause(0.5), .action {
                guard let window = NSApp.windows.first(where: { $0.title == title && $0.isVisible }),
                      let screen = window.screen?.visibleFrame else {
                    self.require(false, "\(title)窗口未出现")
                    return
                }
                self.require(screen.contains(window.frame) && window.occlusionState.contains(.visible),
                             "\(title)窗口不可见或超出屏幕")
                self.requireMenu(open: false, context: "辅助窗口未重新打开日历")
                window.close()
            }]
        }
        // NSMenu 使用嵌套 eventTracking 循环；用该模式的定时器推进，不能依赖默认队列的 async 等待。
        schedule(after: 0.1) { [self] in runNativeStep() }
    }

    private func sendKey(_ code: CGKeyCode) {
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down) else {
                require(false, "系统键盘事件构造失败")
                return
            }
            event.post(tap: .cghidEventTap)
        }
    }

    private func runNativeStep() {
        guard let controller else { require(false, "菜单栏控制器不存在"); return }
        while nativeIndex < nativeSteps.count {
            switch nativeSteps[nativeIndex] {
            case .action(let action):
                nativeIndex += 1
                action()
            case .pause(let interval):
                nativeIndex += 1
                schedule(after: interval) { [self] in runNativeStep() }
                return
            case .wait(let open, let context):
                if controller.testIsMenuOpen == open {
                    requireMenu(open: open, context: context)
                    waitDeadline = nil
                    nativeIndex += 1
                } else {
                    let now = ProcessInfo.processInfo.systemUptime
                    if waitDeadline == nil { waitDeadline = now + 2 }
                    require(now < waitDeadline!, "\(context)：open=\(controller.testIsMenuOpen)，begin=\(controller.testMenuBegins)，end=\(controller.testMenuEnds)")
                    schedule(after: 0.01) { [self] in runNativeStep() }
                    return
                }
            }
        }
        print("ok   系统事件：快速切换、整块按钮中心/边缘、关闭后不重开、Esc、内部/外部点击及辅助窗口")
        finishTests()
    }
}

@main
struct WindowRegressionTests {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = WindowTestDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}
