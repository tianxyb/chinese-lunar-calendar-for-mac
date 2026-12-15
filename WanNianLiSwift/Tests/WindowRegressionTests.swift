import AppKit
import Foundation

@MainActor
final class WindowTestDelegate: NSObject, NSApplicationDelegate {
    private var controller: StatusItemController?
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    func applicationDidFinishLaunching(_ notification: Notification) {
        checkToggleState()
        let store = DataStore(supportDirectory: directory)
        controller = StatusItemController(store: store)
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [self] in
            require(false, "窗口回归测试超时")
        }
        Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            await checkWindows()
        }
    }

    private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        guard condition() else {
            FileHandle.standardError.write(Data("失败：\(message)\n".utf8))
            try? FileManager.default.removeItem(at: directory)
            exit(1)
        }
    }

    private func sendClick(to window: NSWindow, at location: NSPoint,
                           type: NSEvent.EventType = .leftMouseDown, count: Int = 1) {
        let up: NSEvent.EventType = type == .rightMouseDown ? .rightMouseUp : .leftMouseUp
        for eventType in [type, up] {
            let event = NSEvent.mouseEvent(with: eventType, location: location, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime,
                                          windowNumber: window.windowNumber, context: nil,
                                          eventNumber: count, clickCount: count, pressure: 1)!
            NSApp.postEvent(event, atStart: false)
        }
    }

    private func sendButtonClick(type: NSEvent.EventType = .leftMouseDown, count: Int = 1) {
        guard let window = controller?.testButtonWindow, let point = controller?.testButtonLocation else {
            require(false, "菜单栏按钮没有可派发事件的窗口")
            return
        }
        sendClick(to: window, at: point, type: type, count: count)
    }

    private func checkToggleState() {
        for count in 1...8 {
            var state = PopoverToggleState()
            var shown = false
            for _ in 1...count {
                switch state.toggle(isShown: shown) {
                case .show: shown = true
                case .close:
                    state.willClose()
                    shown = false
                    require(!state.didClose(), "一次关闭不应产生重新打开意图")
                case .none: require(false, "独立的点击被忽略")
                }
            }
            require(shown == (count % 2 == 1), "连续 \(count) 次点击状态错误")
        }
        for pendingClicks in 0...6 {
            var state = PopoverToggleState()
            state.willClose()
            for _ in 0..<pendingClicks {
                require(state.toggle(isShown: true) == .none, "关闭动画结束前不应直接显示窗口")
            }
            require(state.didClose() == (pendingClicks % 2 == 1),
                    "关闭期间 \(pendingClicks) 次点击的最终意图错误")
            require(!state.isClosing && !state.didClose(), "关闭后的待显示意图必须清除")
        }
        var programmaticClose = PopoverToggleState()
        programmaticClose.willClose()
        _ = programmaticClose.toggle(isShown: true)
        programmaticClose.cancelReopen()
        require(!programmaticClose.didClose(), "外部或程序性关闭应取消待重新打开意图")
        require(programmaticClose.toggle(isShown: false) == .show, "关闭后的新点击必须立即有效")
        print("ok   单次关闭不重开及关闭期间的最终意图")
    }

    private func waitForPopover(shown: Bool, context: String) async {
        guard let controller else { require(false, "菜单栏控制器不存在"); return }
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while ProcessInfo.processInfo.systemUptime < deadline {
            // 合成调用不经过按钮的事件派发，需要显式刷新窗口以推进 AppKit 动画。
            let pulse = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [],
                                          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0,
                                          context: nil, subtype: 0, data1: 0, data2: 0)!
            NSApp.postEvent(pulse, atStart: false)
            NSApp.updateWindows()
            if !controller.testIsPopoverClosing && controller.testIsPopoverShown == shown
                && controller.testIsStatusItemHighlighted == shown {
                require(controller.testHasKeyMonitor == shown, "\(context)：键盘监控状态错误")
                require(controller.testHasClickMonitors == shown, "\(context)：外部点击监控状态错误")
                require(controller.testIsStatusItemHighlighted == shown, "\(context)：按钮高亮状态错误")
                return
            }
            if let event = NSApp.nextEvent(matching: .any, until: Date().addingTimeInterval(0.01),
                                           inMode: .default, dequeue: true) {
                NSApp.sendEvent(event)
            }
            await Task.yield()
        }
        require(false, "\(context)：shown=\(controller.testIsPopoverShown)，closing=\(controller.testIsPopoverClosing)，highlighted=\(controller.testIsStatusItemHighlighted)")
    }

    private func checkWindows() async {
        guard let controller else { require(false, "菜单栏控制器不存在"); return }
        // 将完整的鼠标按下、抬起派发给菜单栏窗口，经过按钮 action 与本地事件监控。
        sendButtonClick()
        await waitForPopover(shown: true, context: "初始化弹窗")
        try? await Task.sleep(nanoseconds: 500_000_000)
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            for interval in [UInt64(20_000_000), 80_000_000] {
                for count in [2, 3, 4, 8] {
                    controller.testClosePopoverExternally()
                    await waitForPopover(shown: false, context: "连续点击前关闭")
                    for index in 1...count {
                        sendButtonClick(type: type, count: index)
                        try? await Task.sleep(nanoseconds: interval)
                    }
                    await waitForPopover(shown: count % 2 == 1, context: "快速 \(count) 次点击")
                }
            }
        }
        print("ok   按钮事件派发：20/80 毫秒间隔，两次、三次、四次及八次切换，左右键一致")

        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            sendButtonClick(type: type)
            await waitForPopover(shown: true, context: "按钮打开")
            let requests = controller.testPopoverShowRequests
            sendButtonClick(type: type, count: 2)
            await waitForPopover(shown: false, context: "按钮第二次点击关闭")
            try? await Task.sleep(nanoseconds: 350_000_000)
            NSApp.updateWindows()
            require(!controller.testIsPopoverShown && controller.testPopoverShowRequests == requests,
                    "一次关闭点击导致窗口关闭后又重新打开")
        }
        print("ok   左右键单次关闭后保持关闭，没有额外的重新打开请求")

        controller.testTogglePopover()
        await waitForPopover(shown: true, context: "无鼠标事件打开")
        controller.testClosePopoverExternally()
        await waitForPopover(shown: false, context: "外部关闭")
        let start = ProcessInfo.processInfo.systemUptime
        sendButtonClick()
        require(ProcessInfo.processInfo.systemUptime - start < 0.3, "快速重新打开测试未落在 0.3 秒内")
        await waitForPopover(shown: true, context: "外部关闭后立即打开")
        controller.testTogglePopover()
        await waitForPopover(shown: false, context: "无鼠标事件关闭")
        try? await Task.sleep(nanoseconds: 350_000_000)
        controller.testTogglePopover()
        await waitForPopover(shown: true, context: "慢速点击打开")
        try? await Task.sleep(nanoseconds: 350_000_000)
        controller.testTogglePopover()
        await waitForPopover(shown: false, context: "慢速点击关闭")
        print("ok   外部关闭后立即打开、无鼠标事件及慢速切换")

        sendButtonClick()
        await waitForPopover(shown: true, context: "内部点击前打开")
        guard let popoverWindow = controller.testPopoverWindow else {
            require(false, "日历窗口不存在")
            return
        }
        sendClick(to: popoverWindow, at: NSPoint(x: 3, y: 3))
        try? await Task.sleep(nanoseconds: 50_000_000)
        await waitForPopover(shown: true, context: "点击日历内部不关闭")
        let escape = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                     timestamp: ProcessInfo.processInfo.systemUptime,
                                     windowNumber: popoverWindow.windowNumber, context: nil,
                                     characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}",
                                     isARepeat: false, keyCode: 53)!
        NSApp.postEvent(escape, atStart: false)
        await waitForPopover(shown: false, context: "Esc 关闭")

        let outside = NSWindow(contentRect: NSRect(x: 100, y: 100, width: 100, height: 100),
                               styleMask: .borderless, backing: .buffered, defer: false)
        outside.isReleasedWhenClosed = false
        outside.orderFront(nil)
        sendButtonClick()
        await waitForPopover(shown: true, context: "外部点击前打开")
        sendClick(to: outside, at: NSPoint(x: 10, y: 10))
        await waitForPopover(shown: false, context: "本应用外部窗口点击关闭")
        outside.close()
        sendButtonClick()
        await waitForPopover(shown: true, context: "失去激活前打开")
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
        await waitForPopover(shown: false, context: "应用失去激活时关闭")
        print("ok   日历内部点击、Esc、外部窗口点击及应用失去激活")

        guard let buttonWindow = controller.testButtonWindow, let buttonPoint = controller.testButtonLocation else {
            require(false, "菜单栏按钮没有屏幕坐标")
            return
        }
        let screenPoint = buttonWindow.convertPoint(toScreen: buttonPoint)
        for type in [NSEvent.EventType.leftMouseDown, .rightMouseDown] {
            let windowlessClick = NSEvent.mouseEvent(with: type, location: screenPoint, modifierFlags: [],
                                                    timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: 0, context: nil, eventNumber: 1,
                                                    clickCount: 1, pressure: 1)!
            require(windowlessClick.window == nil, "窗口无归属事件构造失败")
            for source in ["全局点击", "无归属本地点击", "失去激活"] {
                sendButtonClick(type: type)
                await waitForPopover(shown: true, context: "\(source)前打开")
                let requests = controller.testPopoverShowRequests
                switch source {
                case "全局点击": controller.testHandleGlobalClick(windowlessClick)
                case "无归属本地点击": controller.testHandleLocalClick(windowlessClick)
                default:
                    controller.testHandleResignActive(mouseLocation: screenPoint,
                                                      pressedButtons: type == .leftMouseDown ? 1 : 2)
                }
                require(controller.testIsPopoverShown && !controller.testIsPopoverClosing,
                        "\(source)不应在按钮 action 前关闭日历")
                sendButtonClick(type: type, count: 2)
                await waitForPopover(shown: false, context: "\(source)后的按钮 action 关闭")
                require(controller.testPopoverShowRequests == requests, "\(source)导致按钮关闭后重新打开")
            }
        }
        let outsideClick = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 100, y: 100),
                                             modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: 0, context: nil, eventNumber: 1,
                                             clickCount: 1, pressure: 1)!
        sendButtonClick()
        await waitForPopover(shown: true, context: "全局外部点击前打开")
        controller.testHandleGlobalClick(outsideClick)
        await waitForPopover(shown: false, context: "全局外部点击关闭")
        sendButtonClick()
        await waitForPopover(shown: true, context: "鼠标停留在图标时失去激活前打开")
        controller.testHandleResignActive(mouseLocation: screenPoint, pressedButtons: 0)
        await waitForPopover(shown: false, context: "仅停留在图标不应阻止失去激活关闭")
        print("ok   图标区域的全局/无归属点击及失去激活不会抢先关闭，真正外部事件仍关闭")

        controller.testOpenCustomEventsFromCalendar()
        await waitForPopover(shown: false, context: "自定义日期入口关闭日历")
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let window = NSApp.windows.first(where: { $0.title == "自定义日期" && $0.isVisible }),
              let visible = window.screen?.visibleFrame else {
            require(false, "自定义日期窗口未出现")
            return
        }
        require(visible.contains(window.frame), "自定义日期窗口超出可见屏幕")
        require(window.occlusionState.contains(.visible), "自定义日期窗口不可见")
        require(!controller.testIsPopoverShown, "自定义日期入口意外重新打开日历")
        print("ok   custom dates window is visible within the screen")
        window.close()
        await Task.yield()

        controller.testOpenUpdateWindowFromCalendar()
        await waitForPopover(shown: false, context: "更新假日信息入口关闭日历")
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let update = NSApp.windows.first(where: { $0.title == "更新假日信息" && $0.isVisible }) else {
            require(false, "更新假日信息窗口未出现")
            return
        }
        require(!controller.testIsPopoverShown, "更新假日信息入口意外重新打开日历")
        update.close()
        print("ok   两个辅助窗口入口不会意外重新打开日历")
        try? FileManager.default.removeItem(at: directory)
        NSApp.terminate(nil)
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
