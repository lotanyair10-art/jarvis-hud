import SwiftUI

enum PhoneTab: String, CaseIterable, Identifiable {
    case pad, keys, screen, mirror
    var id: String { rawValue }

    var title: String {
        switch self {
        case .pad: return "משטח"
        case .keys: return "קיצורים"
        case .screen: return "מסך"
        case .mirror: return "שיקוף"
        }
    }

    var symbol: String {
        switch self {
        case .pad: return "hand.point.up.left"
        case .keys: return "command"
        case .screen: return "clock"
        case .mirror: return "rectangle.on.rectangle"
        }
    }
}

struct KeyItem: Identifiable {
    let id: String
    let symbol: String
    let label: String
}

struct PhoneRoot: View {
    @StateObject private var hub = PhoneHub()
    @AppStorage("tab") private var tab: PhoneTab = .pad

    var body: some View {
        VStack(spacing: 0) {
            Header(hub: hub)
            Group {
                switch tab {
                case .pad: PadTab(hub: hub)
                case .keys: KeysTab(hub: hub)
                case .screen: ScreenTab(hub: hub)
                case .mirror: MirrorTab(hub: hub)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            TabBar(tab: $tab)
        }
        .background(Theme.paper.ignoresSafeArea())
        .overlay(alignment: .top) {
            if let toast = hub.toast {
                Text(toast)
                    .font(Theme.font(14))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 16).padding(.vertical, 10)
                    .background(Capsule().fill(Theme.ink))
                    .padding(.top, 60)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: hub.toast)
        .preferredColorScheme(.light)
        .tint(Theme.signal)
        .onAppear {
            hub.start()
            UIApplication.shared.isIdleTimerDisabled = true   // the strip stays awake while it's open
        }
    }
}

struct Header: View {
    @ObservedObject var hub: PhoneHub

    var body: some View {
        HStack {
            (Text("strip").foregroundColor(Theme.ink) + Text(".").foregroundColor(Theme.signal))
                .font(Theme.font(28, .heavy))
            Spacer()
            HStack(spacing: 7) {
                Circle()
                    .fill(hub.connected ? Theme.go : Theme.ink.opacity(0.2))
                    .frame(width: 8, height: 8)
                Text(hub.connected ? hub.hostName : "מחפש iPad…")
                    .font(Theme.font(13))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 12).padding(.vertical, 7)
            .background(Capsule().fill(Color.white))
        }
        .padding(.horizontal, 20)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }
}

struct TabBar: View {
    @Binding var tab: PhoneTab

    var body: some View {
        HStack(spacing: 4) {
            ForEach(PhoneTab.allCases) { t in
                Button { tab = t } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol).font(.system(size: 18, weight: .semibold))
                        Text(t.title).font(Theme.font(11))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .foregroundStyle(tab == t ? Color.white : Theme.ink.opacity(0.55))
                    .background(Capsule().fill(tab == t ? Theme.ink : Color.clear))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(5)
        .background(Capsule().fill(Color.white))
        .shadow(color: .black.opacity(0.06), radius: 10, y: 3)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 4)
    }
}

// MARK: trackpad + keyboard

struct PadTab: View {
    @ObservedObject var hub: PhoneHub
    @AppStorage("speed") private var speed = 2.0
    @State private var text = ""

    private let strip = [
        KeyItem(id: "click", symbol: "cursorarrow.click", label: "לחיצה"),
        KeyItem(id: "back", symbol: "chevron.backward", label: "אחורה"),
        KeyItem(id: "enter", symbol: "return", label: "Enter"),
        KeyItem(id: "backspace", symbol: "delete.left", label: "מחק"),
        KeyItem(id: "tab", symbol: "arrow.right.to.line", label: "Tab"),
        KeyItem(id: "esc", symbol: "escape", label: "Esc"),
        KeyItem(id: "pgup", symbol: "chevron.up", label: "למעלה"),
        KeyItem(id: "pgdn", symbol: "chevron.down", label: "למטה"),
        KeyItem(id: "center", symbol: "scope", label: "מרכז"),
    ]

    var body: some View {
        VStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Theme.ink)
                Canvas { ctx, size in
                    for x in stride(from: 12.0, to: size.width, by: 24) {
                        for y in stride(from: 12.0, to: size.height, by: 24) {
                            ctx.fill(Path(ellipseIn: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)), with: .color(.white.opacity(0.12)))
                        }
                    }
                }
                .allowsHitTesting(false)
                TrackpadSurface(speed: speed, onMove: hub.move, onScroll: hub.scroll, onClick: hub.click)
                    .environment(\.layoutDirection, .leftToRight)
                VStack {
                    Spacer()
                    Text("אצבע אחת מזיזה · הקשה לוחצת · שתי אצבעות גוללות")
                        .font(Theme.font(12, .medium))
                        .foregroundStyle(.white.opacity(0.4))
                        .padding(.bottom, 14)
                }
                .allowsHitTesting(false)
            }
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(strip) { item in
                        Button {
                            if item.id == "click" { hub.click() } else { hub.key(item.id) }
                        } label: {
                            Label(item.label, systemImage: item.symbol)
                                .font(Theme.font(13))
                                .padding(.horizontal, 14).padding(.vertical, 11)
                        }
                        .buttonStyle(KeyStyle())
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("הקלדה לאייפד", text: $text)
                    .font(Theme.font(16, .medium))
                    .submitLabel(.send)
                    .onSubmit { sendText(enter: true) }
                    .padding(.horizontal, 16).padding(.vertical, 12)
                    .background(Capsule().fill(Color.white))
                Button { sendText(enter: false) } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Circle().fill(Theme.signal))
                }
            }

            HStack(spacing: 10) {
                Image(systemName: "tortoise")
                Slider(value: $speed, in: 1...5)
                Image(systemName: "hare")
            }
            .foregroundStyle(Theme.muted)
            .padding(.horizontal, 6)
        }
        .padding(.horizontal, 16)
    }

    private func sendText(enter: Bool) {
        if !text.isEmpty { hub.type(text) }
        if enter { hub.key("enter") }
        text = ""
    }
}

// MARK: shortcut bar

struct KeysTab: View {
    @ObservedObject var hub: PhoneHub
    @State private var address = ""

    private let keys = [
        KeyItem(id: "back", symbol: "chevron.backward", label: "אחורה"),
        KeyItem(id: "forward", symbol: "chevron.forward", label: "קדימה"),
        KeyItem(id: "reload", symbol: "arrow.clockwise", label: "רענון"),
        KeyItem(id: "home", symbol: "house", label: "בית"),
        KeyItem(id: "top", symbol: "arrow.up.to.line", label: "לראש"),
        KeyItem(id: "pgup", symbol: "chevron.up", label: "עמוד ↑"),
        KeyItem(id: "pgdn", symbol: "chevron.down", label: "עמוד ↓"),
        KeyItem(id: "address", symbol: "link", label: "כתובת"),
        KeyItem(id: "zoomIn", symbol: "plus.magnifyingglass", label: "הגדלה"),
        KeyItem(id: "zoomOut", symbol: "minus.magnifyingglass", label: "הקטנה"),
        KeyItem(id: "notes", symbol: "note.text", label: "פתקים"),
        KeyItem(id: "center", symbol: "scope", label: "מרכז סמן"),
        KeyItem(id: "enter", symbol: "return", label: "Enter"),
        KeyItem(id: "backspace", symbol: "delete.left", label: "מחק"),
        KeyItem(id: "tab", symbol: "arrow.right.to.line", label: "Tab"),
        KeyItem(id: "esc", symbol: "escape", label: "Esc"),
        KeyItem(id: "mirror", symbol: "rectangle.on.rectangle", label: "שיקוף"),
    ]

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(spacing: 8) {
                    TextField("פתח כתובת או חיפוש באייפד", text: $address)
                        .font(Theme.font(16, .medium))
                        .keyboardType(.webSearch)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(openAddress)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .background(Capsule().fill(Color.white))
                    Button(action: openAddress) {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 17, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(Circle().fill(Theme.signal))
                    }
                }
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 10) {
                    ForEach(keys) { item in
                        Button { hub.key(item.id) } label: {
                            VStack(spacing: 6) {
                                Image(systemName: item.symbol).font(.system(size: 21, weight: .semibold))
                                Text(item.label).font(Theme.font(12))
                            }
                            .frame(maxWidth: .infinity, minHeight: 76)
                        }
                        .buttonStyle(KeyStyle())
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
    }

    private func openAddress() {
        let a = address.trimmingCharacters(in: .whitespaces)
        guard !a.isEmpty else { return }
        hub.open(a)
        address = ""
    }
}

// MARK: second screen

struct ScreenTab: View {
    @ObservedObject var hub: PhoneHub
    @State private var notes = ""
    @FocusState private var editing: Bool
    @State private var timerEnd: Date?

    var body: some View {
        ScrollView {
            VStack(spacing: 14) {
                TimelineView(.periodic(from: .now, by: 1)) { ctx in
                    VStack(spacing: 2) {
                        Text(ctx.date.formatted(.dateTime.hour().minute()))
                            .font(Theme.font(86, .heavy))
                            .monospacedDigit()
                            .foregroundStyle(Theme.ink)
                        Text(ctx.date.formatted(.dateTime.weekday(.wide).day().month(.wide)))
                            .font(Theme.font(15, .medium))
                            .foregroundStyle(Theme.muted)
                        if let end = timerEnd {
                            let left = Int(end.timeIntervalSince(ctx.date).rounded(.up))
                            Text(left > 0 ? String(format: "%02d:%02d", left / 60, left % 60) : "הזמן נגמר!")
                                .font(Theme.font(34, .bold))
                                .monospacedDigit()
                                .foregroundStyle(Theme.signal)
                                .padding(.top, 6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("באייפד עכשיו").font(Theme.font(12)).foregroundStyle(Theme.muted)
                    if hub.connected {
                        Text(hub.state.title.isEmpty ? "—" : hub.state.title)
                            .font(Theme.font(18, .bold)).lineLimit(2)
                        Text(hub.state.url).font(Theme.font(12, .medium)).foregroundStyle(Theme.muted).lineLimit(1)
                        if hub.state.battery >= 0 {
                            Label("\(hub.state.battery)%", systemImage: "battery.75percent")
                                .font(Theme.font(13)).foregroundStyle(Theme.muted)
                        }
                    } else {
                        Text("פתח את Strip באייפד").font(Theme.font(17, .bold))
                        Text("שני המכשירים צריכים להיות באותה רשת Wi-Fi. החיבור קורה לבד.")
                            .font(Theme.font(13, .medium)).foregroundStyle(Theme.muted)
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 10) {
                    Text("טיימר").font(Theme.font(12)).foregroundStyle(Theme.muted)
                    HStack(spacing: 8) {
                        ForEach([5, 10, 25, 50], id: \.self) { m in
                            Button("\(m) דק׳") { timerEnd = Date().addingTimeInterval(Double(m) * 60) }
                                .font(Theme.font(14))
                                .padding(.vertical, 10)
                                .frame(maxWidth: .infinity)
                                .buttonStyle(KeyStyle())
                        }
                        if timerEnd != nil {
                            Button { timerEnd = nil } label: { Image(systemName: "xmark").padding(10) }
                                .buttonStyle(KeyStyle())
                        }
                    }
                }
                .card()

                VStack(alignment: .leading, spacing: 8) {
                    Text("פתקים (מסונכרנים עם האייפד)").font(Theme.font(12)).foregroundStyle(Theme.muted)
                    TextEditor(text: $notes)
                        .focused($editing)
                        .font(Theme.font(16, .medium))
                        .scrollContentBackground(.hidden)
                        .frame(minHeight: 170)
                }
                .card()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .onAppear { notes = hub.state.notes }
        .onChange(of: hub.state.notes) { value in if !editing { notes = value } }
        .onChange(of: notes) { value in if editing { hub.setNotes(value) } }
    }
}

// MARK: mirror

struct MirrorTab: View {
    @ObservedObject var hub: PhoneHub
    @State private var extraTurns = 0

    var body: some View {
        ZStack {
            MirrorSurface(hub: hub, turns: hub.turns + extraTurns, videoSize: hub.videoSize)
                .environment(\.layoutDirection, .leftToRight)

            if !hub.mirroring {
                VStack(alignment: .leading, spacing: 10) {
                    Text("שיקוף מסך האייפד").font(Theme.font(20, .bold))
                    Text("1. באייפד, בפס העליון של Strip, הקש על כפתור השיקוף. אפשר גם ממרכז הבקרה: לחיצה ארוכה על ״הקלטת מסך״ ← Strip.")
                    Text("2. הקש ״התחל שידור״. כל מסך האייפד יופיע כאן.")
                    Text("הקשה על התמונה לוחצת באותה נקודה בתוך Strip באייפד.")
                        .foregroundStyle(Theme.muted)
                    Button { hub.key("mirror") } label: {
                        Text("פתח את חלון השיקוף באייפד")
                            .font(Theme.font(15, .bold))
                            .foregroundStyle(.white)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                            .background(Capsule().fill(Theme.signal))
                    }
                    .disabled(!hub.connected)
                    .opacity(hub.connected ? 1 : 0.4)
                    .padding(.top, 4)
                }
                .font(Theme.font(14, .medium))
                .card()
                .padding(20)
            } else {
                VStack {
                    HStack {
                        Spacer()
                        Button { extraTurns += 1 } label: {
                            Image(systemName: "rotate.right")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(.black.opacity(0.55)))
                        }
                    }
                    Spacer()
                }
                .padding(12)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .padding(.horizontal, 12)
    }
}
