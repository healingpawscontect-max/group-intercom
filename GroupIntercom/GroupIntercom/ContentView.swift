import Combine
import SwiftUI

/// Tactical obsidian UI (v1.4): two tabs — "Group" (create/join, nearby
/// groups, members, status, run check) and "Live PTT" (state badge,
/// active speaker, spectrum, big bezel PTT button, latch/mute/audio
/// dock). All state and actions come from IntercomViewModel; the 1.3
/// BLE/host/client/floor logic is untouched.
private enum Palette {
    static let obsidian = Color(red: 9.0 / 255.0, green: 10.0 / 255.0, blue: 15.0 / 255.0)
    static let card = Color(red: 17.0 / 255.0, green: 19.0 / 255.0, blue: 26.0 / 255.0)
    static let cardRaised = Color(red: 24.0 / 255.0, green: 27.0 / 255.0, blue: 36.0 / 255.0)
    static let border = Color.white.opacity(0.08)
    static let orange = Color(red: 249.0 / 255.0, green: 115.0 / 255.0, blue: 22.0 / 255.0)
    static let orangeLight = Color(red: 251.0 / 255.0, green: 146.0 / 255.0, blue: 60.0 / 255.0)
    static let emerald = Color(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0)
    static let emeraldLight = Color(red: 52.0 / 255.0, green: 211.0 / 255.0, blue: 153.0 / 255.0)
    static let rose = Color(red: 244.0 / 255.0, green: 63.0 / 255.0, blue: 94.0 / 255.0)
    static let amber = Color(red: 245.0 / 255.0, green: 158.0 / 255.0, blue: 11.0 / 255.0)
    static let slate = Color(red: 148.0 / 255.0, green: 163.0 / 255.0, blue: 184.0 / 255.0)
    static let slateDim = Color(red: 100.0 / 255.0, green: 116.0 / 255.0, blue: 139.0 / 255.0)
}

private extension View {
    func tacticalCard() -> some View {
        self
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 16).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 16).stroke(Palette.border, lineWidth: 1))
    }
}

struct ContentView: View {
    @EnvironmentObject private var vm: IntercomViewModel

    private enum AppTab { case group, livePTT }
    @State private var selectedTab: AppTab = .group
    @State private var statusExpanded = false
    @State private var barLevels: [Double] = ContentView.idleBars
    @State private var peakLevels: [Double] = ContentView.idleBars

    // Static so view re-renders (TX/RX counters) don't restart the timer.
    private static let spectrumTimer = Timer.publish(every: 0.075, on: .main, in: .common).autoconnect()

    private static var idleBars: [Double] {
        (0..<32).map { 0.12 + 0.04 * (0.5 + 0.5 * sin(Double($0) * 0.35)) }
    }

    private var isTX: Bool { vm.iAmSpeaking }
    private var isRX: Bool { vm.someoneElseTalking }
    private var stateColor: Color {
        if vm.micMuted { return Palette.rose }
        if isTX { return Palette.orange }
        if isRX { return Palette.emerald }
        return Palette.slateDim
    }

    var body: some View {
        ZStack {
            Palette.obsidian.ignoresSafeArea()
            ambientGlow
            VStack(spacing: 0) {
                Group {
                    if selectedTab == .group {
                        groupTab
                    } else {
                        livePTTTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomNav
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
    }

    private var ambientGlow: some View {
        VStack {
            Circle()
                .fill(stateColor.opacity(isTX || isRX ? 0.20 : 0.08))
                .frame(width: 320, height: 320)
                .blur(radius: 70)
                .offset(y: -190)
            Spacer()
        }
        .allowsHitTesting(false)
        .animation(.easeInOut(duration: 0.4), value: isTX)
        .animation(.easeInOut(duration: 0.4), value: isRX)
    }

    // MARK: - Shared bits

    private func monoLabel(_ text: String, size: CGFloat = 10,
                           color: Color = Palette.slate,
                           weight: Font.Weight = .semibold) -> some View {
        Text(text.uppercased())
            .font(.system(size: size, weight: weight, design: .monospaced))
            .tracking(1.4)
            .foregroundColor(color)
    }

    private func initials(of name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    private func stateBadge(text: String, color: Color) -> some View {
        HStack(spacing: 7) {
            Circle().fill(color).frame(width: 7, height: 7)
            monoLabel(text, size: 10, color: color, weight: .bold)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(Capsule().fill(color.opacity(0.12)))
        .overlay(Capsule().stroke(color.opacity(0.45), lineWidth: 1))
    }

    // MARK: - Bottom nav

    private var bottomNav: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Palette.border).frame(height: 1)
            HStack(spacing: 8) {
                navButton(tab: .group, icon: "person.3.fill", label: "Group",
                          selectedColor: .white, showDot: false)
                navButton(tab: .livePTT, icon: "mic.fill", label: "Live PTT",
                          selectedColor: Palette.orange, showDot: isTX || isRX)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .background(Palette.obsidian.opacity(0.97))
    }

    private func navButton(tab: AppTab, icon: String, label: String,
                           selectedColor: Color, showDot: Bool) -> some View {
        let selected = selectedTab == tab
        return Button(action: { selectedTab = tab }) {
            VStack(spacing: 3) {
                ZStack {
                    Image(systemName: icon)
                        .font(.system(size: 17, weight: .semibold))
                    if showDot {
                        Circle()
                            .fill(isTX ? Palette.orange : Palette.emerald)
                            .frame(width: 7, height: 7)
                            .offset(x: 13, y: -8)
                    }
                }
                monoLabel(label, size: 10,
                          color: selected ? selectedColor : Palette.slateDim,
                          weight: .bold)
            }
            .foregroundColor(selected ? selectedColor : Palette.slateDim)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .background(RoundedRectangle(cornerRadius: 12)
                .fill(selected ? Color.white.opacity(0.05) : Color.clear))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Group tab

    private var groupTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                groupHeader
                HStack {
                    groupStateBadge
                    Spacer()
                }
                telemetryPill
                nameCard
                actionButtons
                if (vm.mode == .idle || vm.mode == .scanning)
                    && (!vm.foundGroups.isEmpty || vm.mode == .scanning) {
                    foundGroupsCard
                }
                if vm.inGroup || !vm.members.isEmpty {
                    membersCard
                }
                statusCard
                runCheckCard
                Text("Keep the app open and phones within ~10–30 metres. One person talks at a time.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.slateDim)
                    .multilineTextAlignment(.center)
                    .padding(.top, 2)
            }
            .padding(18)
        }
    }

    private var groupHeader: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Group Intercom")
                    .font(.system(size: 26, weight: .bold))
                monoLabel("Version 1.5 · Bluetooth BLE", size: 10, color: Palette.slate)
            }
            Spacer()
            RoundedRectangle(cornerRadius: 14)
                .fill(Palette.card)
                .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.border, lineWidth: 1))
                .overlay(
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundColor(Palette.orange)
                )
                .frame(width: 48, height: 48)
        }
        .padding(.top, 6)
    }

    private var groupBadgeInfo: (String, Color) {
        let bt = vm.bluetoothStateText
        if bt != "ON" && bt != "Unknown" && bt != "starting" {
            if bt.contains("not allowed") { return ("Bluetooth not allowed", Palette.rose) }
            if bt.contains("not supported") { return ("Bluetooth not supported", Palette.rose) }
            if bt == "restarting" { return ("Bluetooth restarting", Palette.amber) }
            return ("Bluetooth \(bt)", Palette.rose)
        }
        switch vm.mode {
        case .idle:
            return ("Not connected", Palette.rose)
        case .scanning:
            return ("Scanning for groups", Palette.amber)
        case .joining:
            return ("Connecting", Palette.amber)
        case .hosting where vm.members.count <= 1:
            return ("Group created · Waiting", Palette.amber)
        case .hosting, .client:
            return ("Connected · \(vm.members.count) members", Palette.emerald)
        }
    }

    private var groupStateBadge: some View {
        let info = groupBadgeInfo
        return stateBadge(text: info.0, color: info.1)
    }

    private var telemetryPill: some View {
        let codePart = vm.groupCode.isEmpty ? "No group" : "Group code \(vm.groupCode)"
        var text = "BLE · \(codePart) · \(vm.members.count)/6"
            + " · MTU \(vm.mtuValue)"
            + " · Sent \(vm.txPackets) · Recv \(vm.rxPackets)"
            + " · Drop \(vm.txDropped) · Miss \(vm.rxMissing)"
            + " · Buf \(vm.audio.jitterTargetMs)ms"
        return HStack(spacing: 8) {
            Image(systemName: "antenna.radiowaves.left.and.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(vm.inGroup ? Palette.emerald : Palette.slateDim)
            monoLabel(text, size: 10, color: Palette.slate)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.border, lineWidth: 1))
    }

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            monoLabel("Your name")
            TextField("Type your name", text: $vm.name)
                .textFieldStyle(.plain)
                .font(.system(size: 17, weight: .medium))
                .foregroundColor(.white)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Palette.obsidian))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.border, lineWidth: 1))
                .disabled(vm.mode != .idle)
                .opacity(vm.mode != .idle ? 0.55 : 1)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if vm.inGroup || vm.mode == .joining {
                Button(action: { vm.leaveGroup() }) {
                    HStack(spacing: 8) {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 16, weight: .semibold))
                        Text("Leave Group")
                            .font(.system(size: 16, weight: .semibold))
                    }
                    .foregroundColor(Palette.rose)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 15)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Palette.rose.opacity(0.08)))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke(Palette.rose.opacity(0.55), lineWidth: 1))
                }
                .buttonStyle(.plain)
            } else {
                HStack(spacing: 10) {
                    Button(action: { vm.createGroup() }) {
                        HStack(spacing: 7) {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16, weight: .semibold))
                            Text("Create Group")
                                .font(.system(size: 16, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(
                            LinearGradient(colors: [Palette.orangeLight, Palette.orange],
                                           startPoint: .top, endPoint: .bottom)))
                    }
                    .buttonStyle(.plain)
                    Button(action: { vm.joinGroupTapped() }) {
                        HStack(spacing: 7) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 16, weight: .semibold))
                            Text(vm.mode == .scanning ? "Scanning…" : "Join Group")
                                .font(.system(size: 16, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundColor(.black)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(RoundedRectangle(cornerRadius: 14).fill(
                            LinearGradient(colors: [Palette.emeraldLight, Palette.emerald],
                                           startPoint: .top, endPoint: .bottom)))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.mode == .scanning)
                    .opacity(vm.mode == .scanning ? 0.55 : 1)
                }
                Text("One phone taps Create Group. The others tap Join Group.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.slateDim)
                    .multilineTextAlignment(.center)
            }
        }
    }

    // MARK: - Found groups

    private func signalStrength(rssi: Int) -> Int {
        switch rssi {
        case -55...0: return 4
        case -65..<(-55): return 3
        case -75..<(-65): return 2
        case -90..<(-75): return 1
        default: return 0
        }
    }

    private func signalBars(strength: Int, color: Color) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(1...4, id: \.self) { bar in
                RoundedRectangle(cornerRadius: 1)
                    .fill(bar <= strength ? color : Color.white.opacity(0.15))
                    .frame(width: 3, height: CGFloat(3 + bar * 3))
            }
        }
    }

    private var foundGroupsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                monoLabel("Groups nearby")
                Spacer()
                if !vm.foundGroups.isEmpty {
                    monoLabel("\(vm.foundGroups.count) found", size: 9,
                              color: Palette.emerald, weight: .bold)
                }
            }
            if vm.mode == .scanning {
                HStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(CircularProgressViewStyle(tint: Palette.amber))
                        .scaleEffect(0.75)
                    Text("Scanning… \(vm.devicesSeen) device(s) seen")
                        .font(.system(size: 13))
                        .foregroundColor(Palette.slate)
                }
            }
            ForEach(vm.foundGroups) { group in
                foundGroupRow(group)
            }
            if vm.foundGroups.isEmpty && vm.mode == .scanning {
                Text("Keep the host phone close — its group will appear here with its code.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.slateDim)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    private func foundGroupRow(_ group: FoundGroup) -> some View {
        HStack(spacing: 12) {
            VStack(spacing: 1) {
                monoLabel(group.code.isEmpty ? "Group" : "Code", size: 8,
                          color: Palette.slateDim, weight: .bold)
                Text(group.code.isEmpty ? "BLE" : group.code)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundColor(group.code.isEmpty ? Palette.slate : Palette.emeraldLight)
            }
            .frame(width: 54, height: 50)
            .background(RoundedRectangle(cornerRadius: 12).fill(Palette.obsidian))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .stroke(group.code.isEmpty ? Palette.border : Palette.emerald.opacity(0.4),
                        lineWidth: 1))
            VStack(alignment: .leading, spacing: 3) {
                Text("\(group.name)'s group")
                    .font(.system(size: 15, weight: .semibold))
                    .lineLimit(1)
                monoLabel(group.rssi > -127 ? "Host · \(group.rssi) dBm" : "Host · Nearby",
                          size: 9, color: Palette.slateDim)
            }
            Spacer(minLength: 4)
            signalBars(strength: signalStrength(rssi: group.rssi),
                       color: Palette.emerald)
            Button(action: { vm.join(group) }) {
                monoLabel("Join", size: 11, color: .black, weight: .bold)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Palette.emerald))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(Palette.cardRaised.opacity(0.6)))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Palette.border, lineWidth: 1))
    }

    // MARK: - Members

    private var membersCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                monoLabel("Members (\(vm.members.count)/6)")
                Spacer()
                if isTX || isRX {
                    monoLabel(isTX ? "TX Live" : "RX Live", size: 9,
                              color: isTX ? Palette.orange : Palette.emerald,
                              weight: .bold)
                }
            }
            if vm.members.isEmpty {
                Text("Waiting for members…")
                    .font(.system(size: 14))
                    .foregroundColor(Palette.slate)
            }
            ForEach(vm.members) { member in
                memberRow(member)
            }
            if vm.mode == .hosting && vm.members.count <= 1 && !vm.groupCode.isEmpty {
                Text("Share code \(vm.groupCode) — the other phones tap Join Group and pick this code.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.amber)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    private func memberRow(_ member: Member) -> some View {
        let isSpeaker = member.id == vm.speakerId
        let speakerColor = member.id == vm.myId ? Palette.orange : Palette.emerald
        var tags: [String] = []
        if member.id == 0 { tags.append("Host") }
        if member.id == vm.myId { tags.append("You") }
        if tags.isEmpty { tags.append("Member") }
        return HStack(spacing: 11) {
            Text(initials(of: member.name))
                .font(.system(size: 13, weight: .bold, design: .monospaced))
                .foregroundColor(.white)
                .frame(width: 40, height: 40)
                .background(RoundedRectangle(cornerRadius: 12).fill(
                    isSpeaker
                        ? LinearGradient(colors: [speakerColor.opacity(0.85), speakerColor],
                                         startPoint: .top, endPoint: .bottom)
                        : LinearGradient(colors: [Palette.cardRaised, Palette.obsidian],
                                         startPoint: .top, endPoint: .bottom)))
                .overlay(RoundedRectangle(cornerRadius: 12)
                    .stroke(isSpeaker ? speakerColor.opacity(0.7) : Palette.border,
                            lineWidth: 1))
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name)
                    .font(.system(size: 15, weight: isSpeaker ? .bold : .semibold))
                    .lineLimit(1)
                monoLabel(tags.joined(separator: " · "), size: 9, color: Palette.slateDim)
            }
            Spacer(minLength: 4)
            if isSpeaker {
                HStack(spacing: 4) {
                    Image(systemName: "mic.fill")
                        .font(.system(size: 11, weight: .bold))
                    monoLabel("Talking", size: 9, color: speakerColor, weight: .bold)
                }
                .foregroundColor(speakerColor)
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 13)
            .fill(isSpeaker ? speakerColor.opacity(0.10) : Color.white.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 13)
            .stroke(isSpeaker ? speakerColor.opacity(0.45) : Color.clear, lineWidth: 1))
    }

    // MARK: - Status (collapsible)

    private var headlineColor: Color {
        if vm.statusHeadline.hasPrefix("ERROR") { return Palette.rose }
        if vm.statusHeadline.hasPrefix("WARNING") { return Palette.amber }
        return .white
    }

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) { statusExpanded.toggle() }
            }) {
                HStack {
                    monoLabel("Status")
                    Spacer()
                    monoLabel(statusExpanded ? "Hide log" : "Show log", size: 9,
                              color: Palette.slateDim)
                    Image(systemName: statusExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(Palette.slateDim)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(vm.statusHeadline)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(headlineColor)
                .fixedSize(horizontal: false, vertical: true)
            if statusExpanded {
                Rectangle().fill(Palette.border).frame(height: 1)
                if vm.statusEvents.isEmpty {
                    Text("No events yet.")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundColor(Palette.slateDim)
                }
                ForEach(Array(vm.statusEvents.enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundColor(event.hasPrefix("ERROR")
                                         ? Palette.rose : Palette.slate)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    // MARK: - Run Check

    private var runCheckCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            monoLabel("Self test")
            Button(action: { vm.runCheck() }) {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Palette.emerald)
                    Text("Run Check")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.white)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Palette.cardRaised))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Palette.border, lineWidth: 1))
            }
            .buttonStyle(.plain)
            ForEach(Array(vm.checkLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 13))
                    .foregroundColor(line.hasPrefix("✗") ? Palette.rose
                                     : Color.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    // MARK: - Live PTT tab

    private var livePTTTab: some View {
        ScrollView {
            VStack(spacing: 14) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Live PTT")
                            .font(.system(size: 26, weight: .bold))
                        monoLabel("Version 1.5 · Bluetooth BLE", size: 10,
                                  color: Palette.slate)
                    }
                    Spacer()
                    monoLabel(vm.groupCode.isEmpty ? "No group" : "Code \(vm.groupCode)",
                              size: 10,
                              color: vm.groupCode.isEmpty ? Palette.slateDim : Palette.emerald,
                              weight: .bold)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(RoundedRectangle(cornerRadius: 10).fill(Palette.card))
                        .overlay(RoundedRectangle(cornerRadius: 10)
                            .stroke(Palette.border, lineWidth: 1))
                }
                .padding(.top, 6)
                liveStateBadge
                speakerCard
                spectrumCard
                pttButton
                monoLabel(vm.latchLocked
                          ? "Tap Latch Lock to end TX"
                          : "Press & hold · One person talks at a time",
                          size: 9, color: Palette.slateDim)
                    .multilineTextAlignment(.center)
                controlDock
            }
            .padding(18)
        }
    }

    private func txElapsedText(since start: Date, now: Date) -> String {
        let total = max(0, now.timeIntervalSince(start))
        if total < 60 {
            return String(format: "%.1fs", total)
        }
        return String(format: "%d:%02ds", Int(total) / 60, Int(total) % 60)
    }

    @ViewBuilder
    private var liveStateBadge: some View {
        if vm.micMuted {
            stateBadge(text: "Mic muted", color: Palette.rose)
        } else if isTX, let start = vm.txStartedAt {
            TimelineView(.periodic(from: start, by: 0.1)) { context in
                stateBadge(text: "Transmitting · TX \(txElapsedText(since: start, now: context.date))",
                           color: Palette.orange)
            }
        } else if isTX {
            stateBadge(text: "Transmitting · TX", color: Palette.orange)
        } else if isRX {
            stateBadge(text: "Receiving · RX", color: Palette.emerald)
        } else if vm.pttHeld && vm.mode == .client {
            stateBadge(text: "Asking host…", color: Palette.amber)
        } else if !vm.inGroup {
            stateBadge(text: "Standby · No group", color: Palette.slateDim)
        } else {
            stateBadge(text: "Standby", color: Palette.slate)
        }
    }

    private var speakerMember: Member? {
        vm.members.first { $0.id == vm.speakerId }
    }

    private var myDisplayName: String {
        if let me = vm.members.first(where: { $0.id == vm.myId }), !me.name.isEmpty {
            return me.name
        }
        return vm.name.isEmpty ? "You" : vm.name
    }

    private var speakerCard: some View {
        let kicker: String
        let title: String
        let detail: String
        let avatarText: String
        let tag: String
        if vm.micMuted {
            kicker = "Microphone off"
            title = myDisplayName
            detail = "Mic muted — unmute to talk"
            avatarText = initials(of: myDisplayName)
            tag = "Muted"
        } else if isTX {
            kicker = "Outgoing carrier"
            title = myDisplayName
            detail = vm.latchLocked
                ? "Hands-free latch TX — tap Latch to stop"
                : "Hold PTT — release to stop"
            avatarText = initials(of: myDisplayName)
            tag = "TX"
        } else if isRX {
            kicker = "Incoming unit"
            title = speakerMember?.name ?? "Someone"
            detail = "Receiving voice over BLE"
            avatarText = initials(of: speakerMember?.name ?? "?")
            tag = "RX"
        } else if vm.pttHeld && vm.mode == .client {
            kicker = "Floor request"
            title = myDisplayName
            detail = "Asking the host for permission to talk…"
            avatarText = initials(of: myDisplayName)
            tag = "Wait"
        } else if vm.inGroup {
            kicker = "Net floor open"
            title = vm.groupCode.isEmpty ? "Group" : "Group · Code \(vm.groupCode)"
            detail = "Press & hold PTT to broadcast · \(vm.members.count)/6 members"
            avatarText = "\(vm.members.count)"
            tag = "Idle"
        } else {
            kicker = "Not connected"
            title = "No group yet"
            detail = "Create or join a group on the Group tab first"
            avatarText = "0"
            tag = "Idle"
        }
        return HStack(spacing: 14) {
            ZStack {
                if isTX || isRX {
                    RoundedRectangle(cornerRadius: 16)
                        .fill(stateColor.opacity(0.55))
                        .frame(width: 58, height: 58)
                        .blur(radius: 12)
                }
                Text(avatarText)
                    .font(.system(size: 15, weight: .bold, design: .monospaced))
                    .foregroundColor(.white)
                    .frame(width: 52, height: 52)
                    .background(RoundedRectangle(cornerRadius: 14).fill(
                        isTX
                            ? LinearGradient(colors: [Palette.orangeLight, Palette.orange],
                                             startPoint: .top, endPoint: .bottom)
                            : isRX
                                ? LinearGradient(colors: [Palette.emeraldLight, Palette.emerald],
                                                 startPoint: .top, endPoint: .bottom)
                                : LinearGradient(colors: [Palette.cardRaised, Palette.obsidian],
                                                 startPoint: .top, endPoint: .bottom)))
                    .overlay(RoundedRectangle(cornerRadius: 14)
                        .stroke((isTX || isRX) ? stateColor.opacity(0.7) : Palette.border,
                                lineWidth: 1))
            }
            VStack(alignment: .leading, spacing: 3) {
                monoLabel(kicker, size: 9, color: Palette.slateDim)
                Text(title)
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(detail)
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.slate)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 4)
            monoLabel(tag, size: 10, color: stateColor, weight: .bold)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 8)
                    .fill(stateColor.opacity(0.12)))
                .overlay(RoundedRectangle(cornerRadius: 8)
                    .stroke(stateColor.opacity(0.4), lineWidth: 1))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
    }

    // MARK: - Spectrum (32 bars, animates only while TX/RX)

    private func updateSpectrum() {
        guard isTX || isRX else { return }
        let t = Date().timeIntervalSince1970
        var levels: [Double] = []
        levels.reserveCapacity(32)
        for i in 0..<32 {
            let norm = (Double(i) - 15.5) / 16.0
            let envelope = exp(-norm * norm * 1.4)
            let harmonic = sin(t * 9.0 + Double(i) * 0.48) * 0.26
                + cos(t * 14.0 - Double(i) * 0.32) * 0.20
                + Double.random(in: 0...0.24)
            levels.append(min(0.96, max(0.10, (0.42 + harmonic) * envelope + 0.08)))
        }
        barLevels = levels
        peakLevels = zip(levels, peakLevels).map { max($0.0, $0.1 - 0.03) }
    }

    private func resetSpectrumIfIdle() {
        guard !isTX && !isRX else { return }
        barLevels = ContentView.idleBars
        peakLevels = ContentView.idleBars
    }

    private var spectrumCard: some View {
        let header = isTX ? "TX uplink · BLE"
            : isRX ? "RX downlink · BLE" : "Carrier idle"
        let barColors: [Color] = isTX
            ? [Palette.orange, Palette.orangeLight]
            : [Palette.emerald, Palette.emeraldLight]
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 7) {
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(stateColor)
                monoLabel(header, size: 10, color: Palette.slate)
                Spacer()
                monoLabel("Sent \(vm.txPackets) · Recv \(vm.rxPackets) · Drop \(vm.txDropped) · Miss \(vm.rxMissing)",
                          size: 10, color: Palette.slateDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
                    Spacer()
                    Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1)
                    Spacer()
                }
                .frame(height: 52)
                HStack(alignment: .bottom, spacing: 2.5) {
                    ForEach(0..<32, id: \.self) { i in
                        ZStack(alignment: .bottom) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(isTX || isRX
                                      ? LinearGradient(colors: barColors,
                                                       startPoint: .bottom, endPoint: .top)
                                      : LinearGradient(colors: [Color.white.opacity(0.09),
                                                                Color.white.opacity(0.09)],
                                                       startPoint: .bottom, endPoint: .top))
                                .frame(height: max(4, CGFloat(barLevels[i]) * 48))
                            if isTX || isRX {
                                Rectangle()
                                    .fill((isTX ? Palette.orangeLight : Palette.emeraldLight)
                                        .opacity(0.85))
                                    .frame(height: 1.5)
                                    .offset(y: -min(50, CGFloat(peakLevels[i]) * 48))
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
                .frame(height: 52, alignment: .bottom)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .tacticalCard()
        .onReceive(ContentView.spectrumTimer) { _ in updateSpectrum() }
        .onChange(of: vm.iAmSpeaking) { _ in resetSpectrumIfIdle() }
        .onChange(of: vm.speakerId) { _ in resetSpectrumIfIdle() }
    }

    // MARK: - PTT button (bezel rings + dot-matrix cap)

    private var pttLabel: String {
        if vm.micMuted { return "Mic Muted" }
        if vm.latchLocked { return "Locked TX" }
        if isTX { return "Live TX" }
        if vm.pttHeld && vm.mode == .client { return "Asking Host" }
        return "Hold to Talk"
    }

    private var pttButton: some View {
        let capColors: [Color] = vm.micMuted
            ? [Palette.cardRaised, Palette.card]
            : isTX
                ? [Palette.orangeLight, Palette.orange]
                : [Color(red: 30.0 / 255.0, green: 34.0 / 255.0, blue: 46.0 / 255.0),
                   Color(red: 19.0 / 255.0, green: 22.0 / 255.0, blue: 31.0 / 255.0)]
        let capBorder: Color = vm.micMuted
            ? Palette.rose.opacity(0.5)
            : isTX ? Palette.orangeLight : Color.white.opacity(0.14)
        let contentColor: Color = vm.micMuted
            ? Palette.rose
            : isTX ? .black : .white
        return ZStack {
            Circle()
                .stroke((isTX || isRX) ? stateColor.opacity(0.35) : Color.white.opacity(0.05),
                        lineWidth: 1)
                .frame(width: 224, height: 224)
            Circle()
                .stroke((isTX || isRX) ? stateColor.opacity(0.5) : Palette.border,
                        lineWidth: 1)
                .frame(width: 206, height: 206)
            Circle()
                .fill(Palette.card)
                .overlay(Circle().stroke(Color.white.opacity(0.10), lineWidth: 1))
                .frame(width: 190, height: 190)
                .shadow(color: Color.black.opacity(0.65), radius: 18, x: 0, y: 10)
            ZStack {
                Circle()
                    .fill(LinearGradient(colors: capColors,
                                         startPoint: .top, endPoint: .bottom))
                    .overlay(Circle().stroke(capBorder, lineWidth: 2))
                dotMatrix(color: isTX ? Color.black.opacity(0.20)
                           : Color.white.opacity(0.09))
                    .clipShape(Circle())
                VStack(spacing: 7) {
                    Image(systemName: vm.micMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 34, weight: .semibold))
                        .foregroundColor(vm.micMuted ? Palette.rose
                                         : isTX ? .black : Palette.orange)
                    monoLabel(pttLabel, size: 11, color: contentColor, weight: .bold)
                    monoLabel(vm.groupCode.isEmpty ? "No group" : "Code \(vm.groupCode)",
                              size: 8,
                              color: isTX ? Color.black.opacity(0.65) : Palette.slateDim)
                }
            }
            .frame(width: 164, height: 164)
            .shadow(color: isTX ? Palette.orange.opacity(0.55) : Color.black.opacity(0.5),
                    radius: isTX ? 26 : 12, x: 0, y: isTX ? 0 : 6)
            .scaleEffect((vm.pttHeld || isTX) && !vm.micMuted ? 0.95 : 1.0)
            .animation(.easeOut(duration: 0.12), value: vm.pttHeld)
            .animation(.easeOut(duration: 0.12), value: isTX)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in vm.pttPressed() }
                    .onEnded { _ in vm.pttReleased() }
            )
            .onDisappear {
                // Leaving the tab mid-hold ends TX, unless latched.
                if !vm.latchLocked { vm.pttReleased() }
            }
            .accessibilityLabel("Push to talk")
        }
        .frame(width: 232, height: 232)
        .padding(.vertical, 2)
    }

    private func dotMatrix(color: Color) -> some View {
        Canvas { context, size in
            let spacing: CGFloat = 7
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width {
                    context.fill(
                        Path(ellipseIn: CGRect(x: x - 1.1, y: y - 1.1,
                                               width: 2.2, height: 2.2)),
                        with: .color(color))
                    x += spacing
                }
                y += spacing
            }
        }
    }

    // MARK: - Bottom dock (latch / mute / audio route)

    private var audioRouteShortLabel: String {
        switch vm.routeKind {
        case .earbuds: return "Earbuds"
        case .wired: return "Wired headset"
        case .phone: return "Phone speaker"
        }
    }

    private var controlDock: some View {
        HStack(spacing: 10) {
            dockButton(
                icon: vm.latchLocked ? "lock.fill" : "lock.open.fill",
                label: vm.latchLocked ? "Latched" : "Latch Lock",
                sub: vm.latchLocked ? "TX on" : "Hands-free",
                active: vm.latchLocked,
                activeColor: Palette.orange,
                action: { vm.toggleLatch() })
            dockButton(
                icon: vm.micMuted ? "mic.slash.fill" : "mic.fill",
                label: vm.micMuted ? "Muted" : "Mic Mute",
                sub: vm.micMuted ? "Mic off" : "Mic live",
                active: vm.micMuted,
                activeColor: Palette.rose,
                action: { vm.toggleMicMute() })
            dockButton(
                icon: vm.routeKind == .phone ? "speaker.wave.2.fill" : "headphones",
                label: audioRouteShortLabel,
                sub: vm.routeModeLabel == "Auto"
                    ? "Auto" : "Manual · \(vm.routeModeLabel)",
                active: false,
                activeColor: Palette.emerald,
                iconColor: Palette.emerald,
                action: { vm.cycleAudioRoute() })
        }
    }

    private func dockButton(icon: String, label: String, sub: String,
                            active: Bool, activeColor: Color,
                            iconColor: Color? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundColor(active ? activeColor : (iconColor ?? Palette.slate))
                monoLabel(label, size: 10,
                          color: active ? activeColor : .white, weight: .bold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                monoLabel(sub, size: 8, color: Palette.slateDim)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 12)
            .padding(.horizontal, 4)
            .background(RoundedRectangle(cornerRadius: 14)
                .fill(active ? activeColor.opacity(0.13) : Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 14)
                .stroke(active ? activeColor.opacity(0.6) : Palette.border,
                        lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(IntercomViewModel())
    }
}
