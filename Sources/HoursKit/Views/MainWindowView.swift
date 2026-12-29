import SwiftUI

public enum Pane: String, CaseIterable, Identifiable, Hashable {
    case clock, period, history, settings

    public var id: String { rawValue }

    var title: String {
        switch self {
        case .clock:    return "Clock"
        case .period:   return "Timesheet"
        case .history:  return "History"
        case .settings: return "Settings"
        }
    }
}

public struct MainWindowView: View {
    @EnvironmentObject var c: StoreController
    @EnvironmentObject var account: CloudAccount
    @State private var pane: Pane
    /// Only for taking pictures of the app at a chosen time of day.
    private let fixedHour: Double?

    public init(pane: Pane = .clock, fixedHour: Double? = nil) {
        _pane = State(initialValue: pane)
        self.fixedHour = fixedHour
    }

    public var body: some View {
        ZStack(alignment: .top) {
            Sky(fixedHour: fixedHour)
            switch pane {
            case .clock:
                ClockPane(openTimesheet: { pane = .period }, fixedHour: fixedHour)
            case .period:   page { PeriodPane() }
            case .history:  page { HistoryPane(onOpenPeriod: { pane = .period }) }
            case .settings: page { SettingsPane() }
            }
            bar
        }
        .overlay(alignment: pane == .clock ? .top : .bottom) {
            // Clear of the buttons that run along the bottom of the clock page.
            if let n = c.notice { NoticeStrip(notice: n).id(n.id).padding(pane == .clock ? .top : .bottom, pane == .clock ? 66 : 7) }
        }
        // The title bar's 32 points come on top of this.
        .frame(minWidth: 940, minHeight: 568)
        .ignoresSafeArea()
        .foregroundStyle(.white)
        .tint(Ink.blue)
        .environment(\.colorScheme, .dark)
        .sheet(item: $account.door) { AccountSheet(door: $0) }
    }

    private func page<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        content().padding(.top, 62).transition(.opacity)
    }

    private var bar: some View {
        ZStack {
            HStack {
                SyncLine {
                    if case .ready = account.state { pane = .settings } else { account.door = .signIn }
                }
                Spacer()
                if pane != .clock { MiniClock(besideRing: pane == .period) }
            }
            // Clear of the window's own three buttons, and of the ring.
            .padding(.leading, 78).padding(.trailing, pane == .period ? RingClock.size + 30 : 20)
            PillPicker(options: Pane.allCases.map { ($0, $0.title) }, selection: $pane)
        }
        .frame(height: 62)
        .overlay(alignment: .topTrailing) {
            if pane == .period { RingClock { pane = .clock }.padding(.top, 12).padding(.trailing, 20) }
        }
    }
}

/// Says where a moved day went, and takes it back. Goes away by itself.
private struct NoticeStrip: View {
    @EnvironmentObject var c: StoreController
    let notice: MoveNotice

    var body: some View {
        HStack(spacing: 12) {
            Text(notice.text).num(14, .semibold).foregroundStyle(Ink.navy).fixedSize(horizontal: false, vertical: true)
            if !notice.before.isEmpty {
                Button("Undo") { c.undoMove() }.buttonStyle(PillButton(kind: .tinted(Ink.blue), height: 30)).fixedSize()
            } else if let offer = notice.offer {
                Button(offer.label) { c.takeOffer() }.buttonStyle(PillButton(kind: .tinted(Ink.blue), height: 30)).fixedSize()
            }
        }
        .padding(.leading, 18).padding(.trailing, notice.before.isEmpty && notice.offer == nil ? 18 : 8).padding(.vertical, 8)
        .background(.white, in: RoundedRectangle(cornerRadius: 23, style: .continuous))
        .shadow(color: Ink.navy.opacity(0.4), radius: 12, y: 4)
        .frame(maxWidth: 680)
        .fixedSize(horizontal: false, vertical: true)
        .task {
            try? await Task.sleep(for: .seconds(notice.offer == nil ? 10 : 25))
            if !Task.isCancelled, c.notice == notice { c.notice = nil }
        }
    }
}
