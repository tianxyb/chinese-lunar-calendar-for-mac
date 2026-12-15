import AppKit
import LunarCore
import SwiftUI

/// 日历使用的颜色，自动适配浅色 / 深色模式
enum Palette {
    private static func dynamic(light: UInt32, dark: UInt32) -> Color {
        func color(_ hex: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xff) / 255, green: CGFloat((hex >> 8) & 0xff) / 255,
                    blue: CGFloat(hex & 0xff) / 255, alpha: 1)
        }
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? color(dark) : color(light)
        })
    }

    private static func translucent(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// 节假日红色：比系统红色柔和，避免刺眼
    static let red = dynamic(light: 0xC4473D, dark: 0xE27D72)
    static let blue = dynamic(light: 0x2F6BC4, dark: 0x74A7E8)
    static let accent = Color.accentColor
    /// 弹出列表与浮动面板使用的背景
    static let background = dynamic(light: 0xFFFFFF, dark: 0x1E1E20)
    static let nsBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x20 / 255.0, alpha: 1) : .white
    }
    /// 次要文字（农历日期等），比系统 secondary 颜色更深，提高对比度
    static let secondaryText = dynamic(light: 0x55555A, dark: 0xB4B4B9)
    /// 分组背景：半透明叠加在菜单玻璃上，与原生按钮和玻璃底色协调
    static let panel = translucent(light: NSColor(white: 0, alpha: 0.06),
                                   dark: NSColor(white: 1, alpha: 0.08))
    static let hovered = translucent(light: NSColor(white: 0, alpha: 0.11),
                                     dark: NSColor(white: 1, alpha: 0.15))
    static let selected = Color.accentColor.opacity(0.18)

    static func eventColor(_ event: DayEvent) -> Color {
        event.highlight ? red : .primary
    }

    static func eventColor(_ event: UpcomingEvent) -> Color {
        if let match = event.day.events.first(where: { $0.detailName == event.name }) {
            return eventColor(match)
        }
        return event.name == event.day.solarTerm ? blue : .primary
    }
}

struct CalendarView: View {
    @ObservedObject var model: CalendarViewModel
    let menu: AppMenu
    @ObservedObject var store: DataStore

    static let cellSize = CGSize(width: 64, height: 50)
    private static let weekdays = Array("日一二三四五六").map(String.init)

    @State private var hovered: Int?
    @State private var upcomingPosition: UpcomingListPosition?
    @State private var hoveredUpcoming: String?
    @State private var hoveredTitleUpcoming = false
    @State private var hoveredCustomDates = false
    @State private var hoveredSummaryEvent = false
    @State private var hoveredSummaryUpcoming = false
    @State private var hoveredSettings = false
    @State private var activePanel: CalendarPanel?
    @State private var yearPage = 0

    private enum CalendarPanel { case settings, year, month }
    private enum UpcomingListPosition { case title, summary }
    private static let yearsPerPage = 12

    var body: some View {
        VStack(spacing: 0) {
            titleBar
            weekdayBar
            grid
            DetailPanel(day: model.detailDay)
                .padding(.top, 6)
            if store.showUpcomingSection {
                upcomingSummary
            }
            Divider()
                .padding(.top, 8)
            navigationBar
        }
        .frame(width: Self.cellSize.width * 7)
        .padding(.horizontal, 8)
        .padding(.top, 6)
        .padding(.bottom, 4)
        .contentShape(Rectangle())
        .overlay { activePanelOverlay }
        .overlay { upcomingOverlay }
        .onChange(of: store.showUpcomingSection) { _, visible in
            if !visible {
                hoveredSummaryEvent = false
                hoveredSummaryUpcoming = false
                if upcomingPosition == .summary { upcomingPosition = nil }
            }
        }
        .onDisappear {
            activePanel = nil
            upcomingPosition = nil
            hoveredSettings = false
            hovered = nil
            hoveredUpcoming = nil
            hoveredTitleUpcoming = false
            hoveredCustomDates = false
            hoveredSummaryEvent = false
            hoveredSummaryUpcoming = false
        }
    }

    // MARK: - 标题

    private var titleBar: some View {
        let title = model.title
        return HStack(spacing: 12) {
            Text(title.solar)
                .font(.system(size: 17, weight: .semibold))
            Text(title.lunar)
                .font(.system(size: 15))
                .foregroundStyle(Palette.secondaryText)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 34)
        .overlay(alignment: .leading) {
            iconButton(icon: "list.bullet", help: "即将到来", isHovered: hoveredTitleUpcoming,
                       onHover: { hoveredTitleUpcoming = $0 }) {
                toggleUpcoming(atTitle: true)
            }
        }
        .overlay(alignment: .trailing) {
            iconButton(icon: "calendar.badge.plus", help: "自定义日期", isHovered: hoveredCustomDates,
                       onHover: { hoveredCustomDates = $0 }) {
                menu.onEditCustomEvents()
            }
        }
    }

    private func iconButton(icon: String, help: String, isHovered: Bool,
                            onHover: @escaping (Bool) -> Void, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 6).fill(isHovered ? Palette.hovered : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHover)
        .help(help)
        .accessibilityLabel(help)
    }

    private func toggleUpcoming(atTitle: Bool) {
        let position: UpcomingListPosition = atTitle ? .title : .summary
        activePanel = nil
        upcomingPosition = upcomingPosition == position ? nil : position
    }

    private var upcomingSummary: some View {
        HStack(spacing: 6) {
            Text("接下来")
                .foregroundStyle(Palette.secondaryText)
                .fixedSize()
            if let event = model.upcoming.first {
                Button {
                    model.select(event.day)
                } label: {
                    HStack(spacing: 6) {
                        Text(event.name)
                            .foregroundStyle(Palette.eventColor(event))
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text("\(eventDate(event)) · \(countdown(event.daysAway))")
                            .lineLimit(1)
                            .fixedSize()
                    }
                    .padding(.horizontal, 4)
                    .padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(hoveredSummaryEvent ? Palette.hovered : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .layoutPriority(1)
                .onHover { inside in hoveredSummaryEvent = inside }
                .help("跳转到\(event.name)（\(solarDate(event))）")
            } else {
                Text("近期没有事件")
                    .foregroundStyle(Palette.secondaryText)
            }
            Spacer(minLength: 0)
            iconButton(icon: "list.bullet", help: "即将到来", isHovered: hoveredSummaryUpcoming,
                       onHover: { hoveredSummaryUpcoming = $0 }) {
                toggleUpcoming(atTitle: false)
            }
        }
        .font(.system(size: 12))
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.panel))
        .padding(.top, 4)
    }

    private func countdown(_ days: Int) -> String {
        if days == 0 { return "今天" }
        if days == 1 { return "明天" }
        return "还有\(days)天"
    }

    private func eventDate(_ event: UpcomingEvent) -> String {
        "\(solarDate(event)) \(lunarDate(event))"
    }

    private func solarDate(_ event: UpcomingEvent) -> String {
        let date = event.day.date
        let year = date.year == model.today.year ? "" : "\(date.year)年"
        return "\(year)\(date.month)月\(date.day)日"
    }

    private func lunarDate(_ event: UpcomingEvent) -> String {
        "农历\(event.day.lunarMonthName)月\(event.day.lunarDayName)"
    }

    var upcomingList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text("即将到来")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                PanelIconButton(icon: "xmark", help: "关闭") { upcomingPosition = nil }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            if model.upcoming.isEmpty {
                Text("未来 90 天没有事件")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
            } else {
                List {
                    ForEach(model.upcoming) { event in
                        Button {
                            model.select(event.day)
                            upcomingPosition = nil
                        } label: {
                            HStack(spacing: 8) {
                                Text(event.name)
                                    .foregroundStyle(Palette.eventColor(event))
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Text(solarDate(event))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.secondaryText)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: 82, alignment: .trailing)
                                Text(lunarDate(event))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.secondaryText)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                    .frame(width: 95, alignment: .trailing)
                                Text(countdown(event.daysAway))
                                    .font(.system(size: 11))
                                    .foregroundStyle(Palette.secondaryText)
                                    .frame(width: 50, alignment: .trailing)
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(Palette.secondaryText)
                            }
                            .padding(.horizontal, 8)
                            .frame(minHeight: 36)
                            .contentShape(Rectangle())
                            .background(RoundedRectangle(cornerRadius: 5)
                                .fill(hoveredUpcoming == event.id ? Palette.hovered : .clear))
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                        .onHover { inside in
                            hoveredUpcoming = inside ? event.id : (hoveredUpcoming == event.id ? nil : hoveredUpcoming)
                        }
                        .help("查看\(event.name)的日期")
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                // NSMenu 内嵌 List 的宿主视图会按面板顶部定位并截断底部命中区域，
                // 增加等量高度再用负 padding 抵消占位，让最后一行完整响应悬停。
                .frame(height: CGFloat(model.upcoming.count) * 36 + 32)
                .padding(.bottom, -32)
                Text("显示未来 90 天内最多 6 项")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.secondaryText)
                    .padding(.horizontal, 8)
                    .padding(.top, 8)
            }
        }
        .padding(10)
        .frame(width: 448)
        .onDisappear { hoveredUpcoming = nil }
    }

    private var weekdayBar: some View {
        HStack(spacing: 0) {
            ForEach(0..<7, id: \.self) { i in
                Text(Self.weekdays[i])
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(i == 0 || i == 6 ? Palette.red : Palette.secondaryText)
                    .frame(width: Self.cellSize.width, height: 26)
            }
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(Palette.panel))
        .padding(.bottom, 2)
    }

    // MARK: - 日期格

    private var grid: some View {
        let days = model.grid.days
        return VStack(spacing: 0) {
            ForEach(0..<6, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { col in
                        cell(index: row * 7 + col, day: days[row * 7 + col])
                    }
                }
            }
        }
    }

    private func cell(index: Int, day: CalendarDay) -> some View {
        let inMonth = model.grid.isInMonth(day)
        let isToday = inMonth && day.date == model.today
        let isSelected = inMonth && !isToday && model.isHighlighted(day)

        let background: Color = isToday ? Palette.accent
            : isSelected ? Palette.selected
            : hovered == index ? Palette.hovered
            : .clear

        return VStack(spacing: 1) {
            Text("\(day.date.day)")
                .font(.system(size: 22, weight: isToday ? .semibold : .regular))
                .foregroundStyle(isToday ? AnyShapeStyle(.white) : dayColor(day))
            Text(day.shortText)
                .font(.system(size: 11))
                .foregroundStyle(isToday ? AnyShapeStyle(.white.opacity(0.9)) : lunarColor(day))
                .lineLimit(1)
        }
        .frame(width: Self.cellSize.width - 4, height: Self.cellSize.height - 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(background))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(isSelected ? Palette.accent.opacity(0.7) : .clear))
        .frame(width: Self.cellSize.width, height: Self.cellSize.height)
        .opacity(inMonth ? 1 : 0.3)
        .contentShape(Rectangle())
        .onHover { inside in
            hovered = inside ? index : (hovered == index ? nil : hovered)
        }
        .onTapGesture {
            hovered = nil
            model.select(day)
        }
    }

    private func dayColor(_ day: CalendarDay) -> AnyShapeStyle {
        day.isRestDay ? AnyShapeStyle(Palette.red) : AnyShapeStyle(.primary)
    }

    private func lunarColor(_ day: CalendarDay) -> AnyShapeStyle {
        if day.hasHighlightedEvent || day.isOffDay { return AnyShapeStyle(Palette.red) }
        if !day.solarTerm.isEmpty { return AnyShapeStyle(Palette.blue) }
        return AnyShapeStyle(Palette.secondaryText)
    }

    // MARK: - 底部导航栏

    private var navigationBar: some View {
        HStack(spacing: 4) {
            Button { togglePanel(.settings) } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .frame(width: 24, height: 24)
                    .background(RoundedRectangle(cornerRadius: 5)
                        .fill(activePanel == .settings ? Palette.selected
                            : hoveredSettings ? Palette.hovered : Palette.panel))
                    .overlay(RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(activePanel == .settings ? Palette.accent.opacity(0.7)
                            : Palette.secondaryText.opacity(hoveredSettings ? 0.35 : 0.2)))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("设置")
            .accessibilityLabel("设置")
            .onHover { hoveredSettings = $0 }
            Spacer(minLength: 0)
            SelectorButton(title: String(model.year), width: 66, help: "选择年份", active: activePanel == .year) {
                togglePanel(.year)
            }
            Text("年")
            SelectorButton(title: String(model.month), width: 48, help: "选择月份", active: activePanel == .month) {
                togglePanel(.month)
            }
            Text("月")
            Group {
                navButton("上年", icon: "chevron.backward.2", help: "上一年 (←)") { model.moveYear(by: -1) }
                    .disabled(!model.canMoveBackward)
                navButton("上月", icon: "chevron.backward", help: "上一月 (↑)") { model.moveMonth(by: -1) }
                    .disabled(!model.canMoveBackward)
                navButton("下月", icon: "chevron.forward", trailing: true, help: "下一月 (↓)") { model.moveMonth(by: 1) }
                    .disabled(!model.canMoveForward)
                navButton("下年", icon: "chevron.forward.2", trailing: true, help: "下一年 (→)") { model.moveYear(by: 1) }
                    .disabled(!model.canMoveForward)
                navButton("今日", icon: "arrow.uturn.backward", help: "回到今天 (↵)") { model.showToday() }
            }
        }
        .font(.system(size: 12))
        .frame(height: 32)
    }

    private func navButton(_ title: String, icon: String, trailing: Bool = false, help: String,
                           action: @escaping () -> Void) -> some View {
        BottomBarButton(title: title, icon: icon, trailing: trailing, help: help, action: action)
    }

    // MARK: - 内嵌选择面板

    @ViewBuilder private var upcomingOverlay: some View {
        if let position = upcomingPosition {
            ZStack {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        // 延迟移除遮罩，避免同步卸载视图导致主视图悬停追踪失效。
                        DispatchQueue.main.async { upcomingPosition = nil }
                    }
                panelSurface { upcomingList }
                    .padding(.horizontal, 8)
                    .padding(.top, position == .title ? 42 : 0)
                    .padding(.bottom, position == .summary ? 72 : 0)
                    .frame(maxWidth: .infinity, maxHeight: .infinity,
                           alignment: position == .title ? .topLeading : .bottomTrailing)
            }
        }
    }

    @ViewBuilder private var activePanelOverlay: some View {
        if let activePanel {
            ZStack(alignment: activePanel == .settings ? .bottomLeading : .bottomTrailing) {
                Color.clear
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        DispatchQueue.main.async { self.activePanel = nil }
                    }
                    .padding(.bottom, 40)
                switch activePanel {
                case .settings:
                    panelSurface {
                        AppSettingsPanel(menu: menu, store: store) { self.activePanel = nil }
                    }
                case .year:
                    panelSurface { yearPickerPanel }
                case .month:
                    panelSurface { monthPickerPanel }
                }
            }
            .padding(.horizontal, 8)
            .padding(.bottom, 40)
        }
    }

    private func panelSurface<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Palette.secondaryText.opacity(0.3)))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .shadow(color: .black.opacity(0.22), radius: 8, y: 3)
    }

    private var yearPickerPanel: some View {
        let firstYear = CalendarViewModel.years.lowerBound
        let lastYear = CalendarViewModel.years.upperBound
        let pageStart = firstYear + yearPage * Self.yearsPerPage
        let pageEnd = min(pageStart + Self.yearsPerPage - 1, lastYear)
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
        return VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("选择年份")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                PanelIconButton(icon: "chevron.left", help: "上一页", disabled: yearPage == 0) {
                    yearPage -= 1
                }
                PanelIconButton(icon: "chevron.right", help: "下一页", disabled: pageEnd >= lastYear) {
                    yearPage += 1
                }
                PanelIconButton(icon: "xmark", help: "关闭") { activePanel = nil }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(pageStart...pageEnd, id: \.self) { year in
                    PanelSelectionButton(title: String(year), selected: year == model.year) {
                        model.setYear(year)
                        activePanel = nil
                    }
                }
            }
            Text("\(pageStart)–\(pageEnd) 年")
                .font(.system(size: 10))
                .foregroundStyle(Palette.secondaryText)
        }
        .padding(10)
        .frame(width: 248)
    }

    private var monthPickerPanel: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 4)
        return VStack(spacing: 8) {
            HStack(spacing: 4) {
                Text("选择月份")
                    .font(.system(size: 13, weight: .semibold))
                Spacer(minLength: 4)
                PanelIconButton(icon: "xmark", help: "关闭") { activePanel = nil }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 2)
            LazyVGrid(columns: columns, spacing: 4) {
                ForEach(1...12, id: \.self) { month in
                    PanelSelectionButton(title: "\(month) 月", selected: month == model.month) {
                        model.setMonth(month)
                        activePanel = nil
                    }
                }
            }
        }
        .padding(10)
        .frame(width: 212)
    }

    private func togglePanel(_ panel: CalendarPanel) {
        upcomingPosition = nil
        if activePanel == panel {
            activePanel = nil
        } else {
            if panel == .year {
                yearPage = (model.year - CalendarViewModel.years.lowerBound) / Self.yearsPerPage
            }
            activePanel = panel
        }
    }
}

/// 内嵌面板头部的图标按钮：统一尺寸、圆角和悬停背景
struct PanelIconButton: View {
    let icon: String
    let help: String
    let disabled: Bool
    let action: () -> Void
    @State private var hovered = false

    init(icon: String, help: String, disabled: Bool = false, action: @escaping () -> Void) {
        self.icon = icon
        self.help = help
        self.disabled = disabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 20, height: 20)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(hovered && !disabled ? Palette.hovered : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.35 : 1)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// 内嵌面板的选中格按钮：统一字号、高度、选中态和悬停态
struct PanelSelectionButton: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovered = false

    init(title: String, selected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.selected = selected
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .regular))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5)
                    .fill(selected ? Palette.selected : hovered ? Palette.hovered : Palette.panel))
                .overlay(RoundedRectangle(cornerRadius: 5)
                    .strokeBorder(selected ? Palette.accent.opacity(0.7) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// 底部栏的年份 / 月份选择按钮
private struct SelectorButton: View {
    let title: String
    let width: CGFloat
    let help: String
    let active: Bool
    let action: () -> Void
    @State private var hovered = false

    init(title: String, width: CGFloat, help: String, active: Bool, action: @escaping () -> Void) {
        self.title = title
        self.width = width
        self.help = help
        self.active = active
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8, weight: .semibold))
                    .foregroundStyle(Palette.secondaryText)
            }
            .padding(.horizontal, 5)
            .frame(width: width, height: 24)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(active ? Palette.selected : hovered ? Palette.hovered : Palette.panel))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .strokeBorder(active ? Palette.accent.opacity(0.7)
                    : Palette.secondaryText.opacity(hovered ? 0.35 : 0.2)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// 底部栏的导航按钮（上一年 / 上月 / 下月 / 下一年 / 今日）
private struct BottomBarButton: View {
    let title: String
    let icon: String
    let trailing: Bool
    let help: String
    let action: () -> Void
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    init(title: String, icon: String, trailing: Bool, help: String, action: @escaping () -> Void) {
        self.title = title
        self.icon = icon
        self.trailing = trailing
        self.help = help
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 1) {
                if !trailing {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.system(size: 12))
                if trailing {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .semibold))
                }
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 5)
                .fill(hovered && isEnabled ? Palette.hovered : Palette.panel))
            .overlay(RoundedRectangle(cornerRadius: 5)
                .strokeBorder(Palette.secondaryText.opacity(hovered && isEnabled ? 0.35 : 0.2)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .opacity(isEnabled ? 1 : 0.35)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// 选中日期（默认今天）的详细信息
struct DetailPanel: View {
    let day: CalendarDay

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(day.solarText)  \(day.weekdayName)")
                    .font(.system(size: 13, weight: .semibold))
                Text("农历\(day.lunarMonthName)月\(day.lunarDayName)　\(day.ganZhiYearByLiChun)年 \(day.ganZhiMonth)月 \(day.ganZhiDay)日　属\(day.shengXiao)")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.secondaryText)
                    .lineLimit(1)
            }
            .fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .trailing, spacing: 3) {
                if let tag = adjustmentTag {
                    Text(tag.text)
                        .font(.system(size: 11))
                        .foregroundStyle(tag.color)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(tag.color.opacity(0.15)))
                        .lineLimit(1)
                }
                if !day.allEvents.isEmpty {
                    VStack(alignment: .trailing, spacing: 3) {
                        ForEach(Array(eventLines.enumerated()), id: \.offset) { _, text in
                            text
                                .lineLimit(eventLines.count == 1 && adjustmentTag == nil ? 2 : 1)
                        }
                    }
                    .font(.system(size: 12))
                    .multilineTextAlignment(.trailing)
                    .help(day.allEvents)
                }
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .frame(height: 50)
        .background(RoundedRectangle(cornerRadius: 8).fill(Palette.panel))
    }

    private var eventLines: [Text] {
        var events = day.events.map {
            Text($0.detailName).foregroundColor(Palette.eventColor($0))
        }
        if !day.solarTerm.isEmpty {
            events.append(Text(day.solarTerm).foregroundColor(Palette.blue))
        }
        guard let first = events.first else { return [] }
        if adjustmentTag == nil, events.count > 1 {
            return [first, joinedEvents(Array(events.dropFirst()))]
        }
        return [joinedEvents(events)]
    }

    private func joinedEvents(_ events: [Text]) -> Text {
        guard let first = events.first else { return Text("") }
        return events.dropFirst().reduce(first) { $0 + Text(" ") + $1 }
    }

    /// 调休标记，例如"春节 放假"、"春节 调休上班"
    private var adjustmentTag: (text: String, color: Color)? {
        guard let holiday = day.holiday else { return nil }
        let name = holiday.name.isEmpty ? "" : holiday.name + " "
        return holiday.isOffDay ? (name + "放假", Palette.red) : (name + "调休上班", Palette.secondaryText)
    }
}
