import AppKit
import LunarCore
import ServiceManagement
import SwiftUI

/// 外观：跟随系统 / 日间模式 / 夜间模式
enum AppearanceMode: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "日间模式"
        case .dark: return "夜间模式"
        }
    }

    private static let key = "appearance"
    static let didChange = Notification.Name("WanNianLiAppearanceDidChange")

    static var saved: AppearanceMode {
        UserDefaults.standard.string(forKey: key).flatMap(AppearanceMode.init) ?? .system
    }

    @MainActor
    func apply() {
        UserDefaults.standard.set(rawValue, forKey: Self.key)
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}

/// 日历左下角的设置菜单
@MainActor
final class AppMenu: ObservableObject {
    static let helpURL = URL(string: "https://calendar.zfdang.com")!
    static let changelogURL = URL(string: "https://github.com/zfdang/chinese-lunar-calendar-for-mac/blob/master/CHANGELOG.md")!
    static let contactURL = URL(string: "mailto:me@zfdang.com?subject=About%20Chinese%20Lunar%20Calendar%20for%20MAC")!
    static let festivalSourcesURL = URL(string: "https://github.com/zfdang/chinese-lunar-calendar-for-mac/blob/master/WanNianLiSwift/Data/FESTIVALS.md")!

    /// 选择"更新假日信息"时调用
    var onUpdateHolidays: () -> Void = {}
    /// 选择"自定义日期"时调用
    var onEditCustomEvents: () -> Void = {}
    /// 执行打开链接、退出等命令前关闭日历菜单
    var onDismiss: () -> Void = {}

    @Published private(set) var launchAtLogin = AppMenu.isLoginItemEnabled
    @Published var appearance = AppearanceMode.saved {
        didSet { appearance.apply() }
    }

    /// 已注册为登录项（包括等待用户在系统设置中批准的情况）
    private static var isLoginItemEnabled: Bool {
        [.enabled, .requiresApproval].contains(SMAppService.mainApp.status)
    }

    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
    }

    func refresh() {
        launchAtLogin = Self.isLoginItemEnabled
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            if SMAppService.mainApp.status == .requiresApproval {
                // 需要用户在"系统设置 > 通用 > 登录项"中允许
                SMAppService.openSystemSettingsLoginItems()
            }
        } catch {
            let alert = NSAlert()
            alert.messageText = enabled ? "无法设置自动启动" : "无法取消自动启动"
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
        refresh()
    }
}

/// 日历内嵌的设置面板。
/// NSMenu 跟踪期间不能再次弹出系统菜单，因此全部使用普通 SwiftUI 按钮和页内切换。
struct AppSettingsPanel: View {
    @ObservedObject var menu: AppMenu
    @ObservedObject var store = DataStore.shared
    let onClose: () -> Void
    @State private var page = Page.main
    @State private var hoveredRow: String?

    private enum Page { case main, festivals, foreign, british }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            switch page {
            case .main: mainPage
            case .festivals: festivalsPage
            case .foreign: foreignPage
            case .british: britishPage
            }
        }
        .font(.system(size: 12))
        .padding(10)
        .frame(width: 286)
        .onAppear { menu.refresh() }
    }

    @ViewBuilder private var mainPage: some View {
        header("设置")
        checkRow("自动启动", isOn: menu.launchAtLogin) {
            menu.setLaunchAtLogin(!menu.launchAtLogin)
        }
        appearanceRow
        actionRow("显示节日", trailing: "chevron.right") { show(.festivals) }
        actionRow("自定义日期…") {
            onClose()
            menu.onEditCustomEvents()
        }
        Divider().padding(.vertical, 3)
        actionRow("使用帮助") { openAndDismiss(AppMenu.helpURL) }
        actionRow("更新假日信息…") {
            onClose()
            menu.onUpdateHolidays()
        }
        Divider().padding(.vertical, 3)
        actionRow("版本: \(AppMenu.version)") { openAndDismiss(AppMenu.changelogURL) }
        actionRow("万年历 © zfdang") { openAndDismiss(AppMenu.contactURL) }
        Divider().padding(.vertical, 3)
        actionRow("退出") {
            menu.onDismiss()
            NSApp.terminate(nil)
        }
    }

    @ViewBuilder private var festivalsPage: some View {
        header("显示节日", back: .main)
        ForEach(FestivalCategory.allCases) { category in
            checkRow(category.title, isOn: !store.hiddenCategories.contains(category)) {
                store.setCategory(category, visible: store.hiddenCategories.contains(category))
            }
        }
        Divider().padding(.vertical, 3)
        actionRow("国外公共假日", trailing: "chevron.right") { show(.foreign) }
        actionRow("节日来源与收录范围…") { openAndDismiss(AppMenu.festivalSourcesURL) }
    }

    @ViewBuilder private var foreignPage: some View {
        header("国外公共假日", back: .festivals)
        actionRow("英国", trailing: "chevron.right") { show(.british) }
        Divider().padding(.vertical, 3)
        ForEach(FestivalCalendar.allCases.filter { !$0.isBritish }) { calendar in
            calendarRow(calendar)
        }
    }

    @ViewBuilder private var britishPage: some View {
        header("英国", back: .foreign)
        ForEach(FestivalCalendar.allCases.filter(\.isBritish)) { calendar in
            calendarRow(calendar)
        }
    }

    private var appearanceRow: some View {
        HStack(spacing: 4) {
            Text("外观")
            Spacer(minLength: 4)
            ForEach(AppearanceMode.allCases) { mode in
                Button { menu.appearance = mode } label: {
                    Text(mode.title)
                        .font(.system(size: 11))
                        .lineLimit(1)
                        .padding(.horizontal, 6)
                        .frame(height: 22)
                        .background(RoundedRectangle(cornerRadius: 5)
                            .fill(menu.appearance == mode ? Palette.selected : Palette.panel))
                        .overlay(RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(menu.appearance == mode ? Palette.accent.opacity(0.7) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 28)
    }

    private func header(_ title: String, back: Page? = nil) -> some View {
        HStack(spacing: 6) {
            if let back {
                Button { show(back) } label: {
                    Image(systemName: "chevron.left")
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("返回")
            }
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 0)
            Button(action: onClose) {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("关闭")
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 2)
    }

    private func actionRow(_ title: String, trailing: String? = nil,
                           action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 0)
                if let trailing {
                    Image(systemName: trailing)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(Palette.secondaryText)
                }
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(Rectangle())
            .background(rowBackground(title))
        }
        .buttonStyle(.plain)
        .onHover { inside in hover(title, inside: inside) }
    }

    private func checkRow(_ title: String, isOn: Bool,
                          action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .semibold))
                    .frame(width: 14)
                    .opacity(isOn ? 1 : 0)
                Text(title)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .frame(height: 26)
            .contentShape(Rectangle())
            .background(rowBackground(title))
        }
        .buttonStyle(.plain)
        .accessibilityValue(isOn ? "已开启" : "已关闭")
        .onHover { inside in hover(title, inside: inside) }
    }

    private func calendarRow(_ calendar: FestivalCalendar) -> some View {
        checkRow(calendar.title, isOn: store.selectedCalendars.contains(calendar)) {
            store.setCalendar(calendar, visible: !store.selectedCalendars.contains(calendar))
        }
    }

    private func rowBackground(_ key: String) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(hoveredRow == key ? Palette.hovered : .clear)
    }

    private func hover(_ key: String, inside: Bool) {
        if inside {
            hoveredRow = key
        } else if hoveredRow == key {
            hoveredRow = nil
        }
    }

    private func show(_ page: Page) {
        hoveredRow = nil
        self.page = page
    }

    private func openAndDismiss(_ url: URL) {
        menu.onDismiss()
        NSWorkspace.shared.open(url)
    }
}
