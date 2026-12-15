import Combine
import SwiftUI

/// Sage redesign (v1.6, preview V4): olive-sage background, deep
/// charcoal-green cards with large rounded corners, mint/sage pill
/// buttons, thin line icons. Three real tabs — Home (name, create/
/// join, nearby groups, group status, STATUS log, Run Check), Talk
/// (Call Mode + Push to Talk, both real), Profile (name, audio,
/// mute, version). All state and actions come from IntercomViewModel.
private enum Palette {
    static let background = Color(red: 92.0 / 255.0, green: 104.0 / 255.0, blue: 94.0 / 255.0)   // #5C685E
    static let card = Color(red: 46.0 / 255.0, green: 53.0 / 255.0, blue: 48.0 / 255.0)          // #2E3530
    static let cardSoft = Color(red: 58.0 / 255.0, green: 66.0 / 255.0, blue: 60.0 / 255.0)
    static let mint = Color(red: 185.0 / 255.0, green: 216.0 / 255.0, blue: 188.0 / 255.0)       // #B9D8BC
    static let sage = Color(red: 126.0 / 255.0, green: 146.0 / 255.0, blue: 127.0 / 255.0)       // #7E927F
    static let leafDark = Color(red: 38.0 / 255.0, green: 48.0 / 255.0, blue: 40.0 / 255.0)
    static let ink = Color(red: 34.0 / 255.0, green: 44.0 / 255.0, blue: 36.0 / 255.0)
    static let softRed = Color(red: 217.0 / 255.0, green: 154.0 / 255.0, blue: 142.0 / 255.0)
    static let muted = Color.white.opacity(0.68)
    static let faint = Color.white.opacity(0.5)
    static let divider = Color.white.opacity(0.1)
}

private extension View {
    func sageCard(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 28).fill(Palette.card))
    }
}

struct ContentView: View {
    @EnvironmentObject private var vm: IntercomViewModel

    private enum AppTab { case home, talk, profile }
    @State private var selectedTab: AppTab = .home
    @State private var statusExpanded = false

    private var speakerMember: Member? {
        vm.members.first { $0.id == vm.speakerId }
    }

    private var myDisplayName: String {
        if let me = vm.members.first(where: { $0.id == vm.myId }), !me.name.isEmpty {
            return me.name
        }
        let typed = vm.name.trimmingCharacters(in: .whitespaces)
        return typed.isEmpty ? "You" : typed
    }

    private var audioShort: String {
        switch vm.routeKind {
        case .earbuds: return "Earbuds"
        case .wired: return "Wired"
        case .phone: return "Phone"
        }
    }

    private var audioIcon: String {
        vm.routeKind == .phone ? "speaker.wave.2" : "headphones"
    }

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            VStack(spacing: 0) {
                Group {
                    switch selectedTab {
                    case .home: homeTab
                    case .talk: talkTab
                    case .profile: profileTab
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                bottomNav
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        .onChange(of: vm.mode) { newMode in
            if newMode == .hosting || newMode == .client {
                selectedTab = .talk
            }
        }
    }

    // MARK: - Small helpers

    private func initials(of name: String) -> String {
        let parts = name.split(separator: " ").prefix(2)
        let letters = parts.compactMap { $0.first }.map { String($0).uppercased() }
        return letters.isEmpty ? "?" : letters.joined()
    }

    private func thinIcon(_ name: String, size: CGFloat = 18) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .light))
    }

    /// Soft green leaf-like visual with initials — flat shapes only.
    /// With `height` set it becomes the tall Call-card panel.
    private func leafVisual(text: String, size: CGFloat,
                            height: CGFloat? = nil) -> some View {
        ZStack {
            Palette.leafDark
            Ellipse()
                .fill(Palette.sage.opacity(0.5))
                .frame(width: size * 0.95, height: size * 0.45)
                .rotationEffect(.degrees(-38))
                .offset(x: -size * 0.18, y: -size * 0.22)
            Ellipse()
                .fill(Palette.mint.opacity(0.28))
                .frame(width: size * 0.85, height: size * 0.4)
                .rotationEffect(.degrees(24))
                .offset(x: size * 0.22, y: size * 0.26)
            Ellipse()
                .fill(Palette.sage.opacity(0.35))
                .frame(width: size * 0.6, height: size * 0.3)
                .rotationEffect(.degrees(-12))
                .offset(x: size * 0.28, y: -size * 0.3)
            Text(text)
                .font(.system(size: size * 0.3, weight: .light))
                .foregroundColor(Palette.mint)
        }
        .frame(width: size, height: height ?? size)
        .clipShape(RoundedRectangle(
            cornerRadius: height == nil ? size * 0.24 : 0))
    }

    private func pillButton(title: String, fill: Color, textColor: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 16, weight: .medium))
                .foregroundColor(textColor)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(Capsule().fill(fill))
        }
        .buttonStyle(.plain)
    }

    private var namePill: some View {
        HStack(spacing: 10) {
            TextField("Type your name", text: $vm.name)
                .textFieldStyle(.plain)
                .font(.system(size: 16))
                .foregroundColor(.white)
                .autocorrectionDisabled(true)
                .textInputAutocapitalization(.words)
                .submitLabel(.done)
                .disabled(vm.mode != .idle && vm.mode != .scanning)
            Text("Your name")
                .font(.system(size: 12))
                .foregroundColor(Palette.faint)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Capsule().fill(Palette.card))
        .opacity(vm.mode != .idle && vm.mode != .scanning ? 0.65 : 1)
    }

    // MARK: - Bottom navigation (real tabs)

    private var bottomNav: some View {
        HStack(spacing: 4) {
            navItem(tab: .home, icon: "house", label: "Home")
            navItem(tab: .talk, icon: "waveform", label: "Talk")
            navItem(tab: .profile, icon: "person", label: "Profile")
        }
        .padding(8)
        .background(Capsule().fill(Palette.card))
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 10)
    }

    private func navItem(tab: AppTab, icon: String, label: String) -> some View {
        let selected = selectedTab == tab
        return Button(action: { selectedTab = tab }) {
            VStack(spacing: 3) {
                ZStack {
                    Circle()
                        .fill(selected ? Palette.sage : Color.clear)
                        .frame(width: 40, height: 40)
                    thinIcon(icon, size: 17)
                        .foregroundColor(selected ? .white : Palette.muted)
                    if tab == .talk, vm.iAmSpeaking || vm.someoneElseTalking {
                        Circle()
                            .fill(Palette.mint)
                            .frame(width: 7, height: 7)
                            .offset(x: 15, y: -14)
                    }
                }
                Text(label)
                    .font(.system(size: 11, weight: selected ? .medium : .regular))
                    .foregroundColor(selected ? .white : Palette.muted)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Home

    private var homeTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top) {
                    Text("Talk to\nyour group")
                        .font(.system(size: 34, weight: .semibold))
                        .lineSpacing(2)
                    Spacer()
                    Text("v1.6")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Palette.ink)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Palette.mint))
                        .padding(.top, 6)
                }
                .padding(.top, 8)

                namePill

                if vm.inGroup {
                    inGroupCard
                } else if vm.mode == .joining {
                    joiningCard
                } else {
                    pillButton(title: "Create Group", fill: Palette.mint,
                               textColor: Palette.ink) {
                        vm.createGroup()
                    }
                    pillButton(title: vm.mode == .scanning ? "Scanning…" : "Join Group",
                               fill: Palette.sage, textColor: .white) {
                        vm.joinGroupTapped()
                    }
                    .disabled(vm.mode == .scanning)
                    .opacity(vm.mode == .scanning ? 0.6 : 1)
                    Text("One phone taps Create Group. The others tap Join Group and pick the same code.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Palette.muted)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .multilineTextAlignment(.center)
                }

                if vm.mode == .scanning || !vm.foundGroups.isEmpty {
                    nearbySection
                }

                if vm.inGroup, !vm.members.isEmpty {
                    membersCard
                }

                statusGridCard(showTitle: true)
                statusLogCard
                runCheckCard

                Text("Keep the app open and phones within ~10–30 metres. One person talks at a time.")
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
        }
    }

    private var inGroupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(vm.mode == .hosting ? "Your group is open" : "You are in the group")
                .font(.system(size: 13))
                .foregroundColor(Palette.muted)
            Text(vm.groupCode.isEmpty ? "Group" : "Group \(vm.groupCode)")
                .font(.system(size: 28, weight: .semibold))
            Text(vm.members.count <= 1
                 ? "Waiting for others — they tap Join Group and pick code \(vm.groupCode)."
                 : "\(vm.members.count) members · Connected")
                .font(.system(size: 13.5))
                .foregroundColor(Palette.muted)
            pillButton(title: "Open Talk", fill: Palette.mint,
                       textColor: Palette.ink) {
                selectedTab = .talk
            }
            pillButton(title: "Leave Group", fill: Palette.cardSoft,
                       textColor: Palette.softRed) {
                vm.leaveGroup()
            }
        }
        .sageCard()
    }

    private var joiningCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                ProgressView()
                    .progressViewStyle(CircularProgressViewStyle(tint: Palette.mint))
                Text("Connecting to the group…")
                    .font(.system(size: 16, weight: .medium))
            }
            pillButton(title: "Cancel", fill: Palette.cardSoft,
                       textColor: Palette.softRed) {
                vm.leaveGroup()
            }
        }
        .sageCard()
    }

    // MARK: Nearby groups

    private func signalWord(rssi: Int) -> String {
        switch rssi {
        case -60...0: return "Strong"
        case -75..<(-60): return "Good"
        case -90..<(-75): return "Weak"
        default: return "Nearby"
        }
    }

    private var nearbySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Nearby")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Palette.muted)
                Spacer()
                if vm.mode == .scanning {
                    HStack(spacing: 7) {
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: Palette.mint))
                            .scaleEffect(0.75)
                        Text("Scanning · \(vm.devicesSeen) seen")
                            .font(.system(size: 12))
                            .foregroundColor(Palette.muted)
                    }
                }
            }
            if vm.foundGroups.isEmpty {
                Text("Keep the host phone close — its group will appear here with its code.")
                    .font(.system(size: 13))
                    .foregroundColor(Palette.muted)
                    .sageCard()
            }
            ForEach(vm.foundGroups) { group in
                nearbyCard(group)
            }
        }
    }

    private func nearbyCard(_ group: FoundGroup) -> some View {
        HStack(spacing: 14) {
            leafVisual(text: initials(of: group.name), size: 76)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(group.name)'s group")
                    .font(.system(size: 17, weight: .semibold))
                    .lineLimit(1)
                Text(group.code.isEmpty ? "No code — older version" : "Code \(group.code)")
                    .font(.system(size: 13))
                    .foregroundColor(Palette.muted)
                HStack(spacing: 5) {
                    thinIcon("antenna.radiowaves.left.and.right", size: 12)
                    Text("\(signalWord(rssi: group.rssi)) signal · nearby")
                        .font(.system(size: 12.5))
                }
                .foregroundColor(Palette.muted)
            }
            Spacer(minLength: 4)
            Button(action: { vm.join(group) }) {
                Text("JOIN")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Palette.ink)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Palette.mint))
            }
            .buttonStyle(.plain)
        }
        .sageCard(padding: 14)
    }

    // MARK: Members (home list)

    private var membersCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Members (\(vm.members.count)/6)")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Palette.muted)
            ForEach(vm.members) { member in
                memberRow(member)
            }
        }
        .sageCard()
    }

    private func memberRow(_ member: Member) -> some View {
        let isSpeaker = member.id == vm.speakerId
        var tags: [String] = []
        if member.id == 0 { tags.append("Host") }
        if member.id == vm.myId { tags.append("You") }
        if tags.isEmpty { tags.append("Member") }
        return HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(isSpeaker ? Palette.sage : Palette.cardSoft)
                    .frame(width: 44, height: 44)
                if isSpeaker {
                    Circle()
                        .stroke(Palette.mint, lineWidth: 2)
                        .frame(width: 50, height: 50)
                }
                Text(initials(of: member.name))
                    .font(.system(size: 14, weight: .light))
                    .foregroundColor(.white)
            }
            .frame(width: 52, height: 52)
            VStack(alignment: .leading, spacing: 2) {
                Text(member.name)
                    .font(.system(size: 15.5, weight: isSpeaker ? .semibold : .regular))
                    .lineLimit(1)
                Text(tags.joined(separator: " · "))
                    .font(.system(size: 12))
                    .foregroundColor(Palette.muted)
            }
            Spacer(minLength: 4)
            if isSpeaker {
                HStack(spacing: 5) {
                    thinIcon("mic", size: 13)
                    Text("Talking")
                        .font(.system(size: 12.5, weight: .medium))
                }
                .foregroundColor(Palette.mint)
            }
        }
    }

    // MARK: Group status grid (real values only)

    private func statusGridCard(showTitle: Bool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if showTitle {
                Text("Group status")
                    .font(.system(size: 15, weight: .medium))
            }
            HStack(spacing: 0) {
                statusCircle(icon: "person.2", label: "Members",
                             value: "\(vm.members.count) of 6")
                statusDivider
                statusCircle(icon: vm.talkMode == .call ? "phone" : "mic",
                             label: "Mode",
                             value: vm.talkMode == .call ? "Call" : "PTT")
                statusDivider
                statusCircle(icon: audioIcon, label: "Audio", value: audioShort)
                statusDivider
                statusCircle(icon: "chart.bar", label: "Signal",
                             value: vm.signalLabel)
            }
        }
        .sageCard()
    }

    private var statusDivider: some View {
        Rectangle()
            .fill(Palette.divider)
            .frame(width: 1, height: 46)
    }

    private func statusCircle(icon: String, label: String, value: String) -> some View {
        VStack(spacing: 5) {
            ZStack {
                Circle().fill(Palette.sage).frame(width: 44, height: 44)
                thinIcon(icon, size: 18).foregroundColor(.white)
            }
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            Text(value)
                .font(.system(size: 11.5))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: STATUS log (collapsible) + counters

    private var headlineColor: Color {
        if vm.statusHeadline.hasPrefix("ERROR") { return Palette.softRed }
        if vm.statusHeadline.hasPrefix("WARNING") { return Palette.mint }
        return .white
    }

    private var countersText: String {
        "Sent \(vm.txPackets) · Received \(vm.rxPackets)"
            + " · Dropped \(vm.txDropped) · Missed \(vm.rxMissing)"
            + " · Buffer \(vm.audio.jitterTargetMs) ms · MTU \(vm.mtuValue)"
    }

    private var statusLogCard: some View {
        VStack(alignment: .leading, spacing: 9) {
            Button(action: {
                withAnimation(.easeInOut(duration: 0.2)) { statusExpanded.toggle() }
            }) {
                HStack {
                    Text("Status")
                        .font(.system(size: 15, weight: .medium))
                    Spacer()
                    Text(statusExpanded ? "Hide log" : "Show log")
                        .font(.system(size: 12))
                        .foregroundColor(Palette.muted)
                    thinIcon(statusExpanded ? "chevron.up" : "chevron.down", size: 12)
                        .foregroundColor(Palette.muted)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Text(vm.statusHeadline)
                .font(.system(size: 14.5))
                .foregroundColor(headlineColor)
                .fixedSize(horizontal: false, vertical: true)
            Text(countersText)
                .font(.system(size: 11.5))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if statusExpanded {
                Rectangle().fill(Palette.divider).frame(height: 1)
                if vm.statusEvents.isEmpty {
                    Text("No events yet.")
                        .font(.system(size: 12.5))
                        .foregroundColor(Palette.muted)
                }
                ForEach(Array(vm.statusEvents.enumerated()), id: \.offset) { _, event in
                    Text(event)
                        .font(.system(size: 12))
                        .foregroundColor(event.hasPrefix("ERROR")
                                         ? Palette.softRed : Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sageCard()
    }

    // MARK: Run Check

    private var runCheckCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Self test")
                .font(.system(size: 15, weight: .medium))
            Button(action: { vm.runCheck() }) {
                HStack(spacing: 9) {
                    thinIcon("checkmark.shield", size: 17)
                        .foregroundColor(Palette.mint)
                    Text("Run Check")
                        .font(.system(size: 15.5, weight: .medium))
                        .foregroundColor(.white)
                    Spacer()
                    thinIcon("chevron.right", size: 13)
                        .foregroundColor(Palette.muted)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 15)
                .background(Capsule().fill(Palette.cardSoft))
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            ForEach(Array(vm.checkLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 13))
                    .foregroundColor(line.hasPrefix("✗")
                                     ? Palette.softRed : Color.white.opacity(0.88))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .sageCard()
    }

    // MARK: - Talk

    private var talkTab: some View {
        ScrollView {
            VStack(spacing: 16) {
                modeSwitch
                if vm.inGroup {
                    if vm.talkMode == .call {
                        callModeView
                    } else {
                        pttModeView
                    }
                    Text(countersText)
                        .font(.system(size: 11.5))
                        .foregroundColor(Palette.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    statusLogCard
                } else if vm.mode == .joining {
                    joiningCard
                } else {
                    noGroupCard
                }
            }
            .padding(20)
        }
    }

    private var modeSwitch: some View {
        HStack(spacing: 4) {
            modeSwitchButton(mode: .call, title: "Call")
            modeSwitchButton(mode: .ptt, title: "Push to Talk")
        }
        .padding(6)
        .background(Capsule().fill(Palette.card))
    }

    private func modeSwitchButton(mode: TalkMode, title: String) -> some View {
        let selected = vm.talkMode == mode
        return Button(action: { vm.setTalkMode(mode) }) {
            Text(title)
                .font(.system(size: 15, weight: selected ? .semibold : .regular))
                .foregroundColor(selected ? Palette.ink : Palette.muted)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 13)
                .background(Capsule().fill(selected ? Palette.mint : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private var noGroupCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("No group yet")
                .font(.system(size: 24, weight: .semibold))
            Text(vm.talkMode == .call
                 ? "Create or join a group first. In Call mode the mic stays open and you just talk — one person at a time."
                 : "Create or join a group first, then hold the button to talk.")
                .font(.system(size: 14))
                .foregroundColor(Palette.muted)
                .fixedSize(horizontal: false, vertical: true)
            pillButton(title: "Create Group", fill: Palette.mint,
                       textColor: Palette.ink) {
                vm.createGroup()
            }
            pillButton(title: "Join Group", fill: Palette.sage,
                       textColor: .white) {
                selectedTab = .home
                vm.joinGroupTapped()
            }
        }
        .sageCard()
    }

    // MARK: Call Mode

    private var callKicker: String {
        if vm.micMuted { return "MIC MUTED" }
        if vm.iAmSpeaking || vm.someoneElseTalking { return "NOW TALKING" }
        return "CALL MODE"
    }

    private var callTitle: String {
        if vm.micMuted || vm.iAmSpeaking { return myDisplayName }
        if vm.someoneElseTalking { return speakerMember?.name ?? "Someone" }
        if vm.members.count <= 1 { return "Waiting…" }
        return "Just talk"
    }

    private func elapsedText(since start: Date, now: Date) -> String {
        let total = max(0, Int(now.timeIntervalSince(start)))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    @ViewBuilder
    private var connectedLine: some View {
        HStack(spacing: 7) {
            ZStack {
                Circle().fill(Palette.sage).frame(width: 24, height: 24)
                thinIcon(vm.micMuted ? "mic.slash" : "mic", size: 11)
                    .foregroundColor(.white)
            }
            if let since = vm.connectedSince {
                TimelineView(.periodic(from: since, by: 1)) { context in
                    Text("Connected · \(elapsedText(since: since, now: context.date))")
                        .font(.system(size: 13))
                        .foregroundColor(Palette.muted)
                }
            } else {
                Text("Connected")
                    .font(.system(size: 13))
                    .foregroundColor(Palette.muted)
            }
        }
    }

    private func waveBars(active: Bool, level: Double, time: Double) -> some View {
        HStack(alignment: .center, spacing: 3) {
            ForEach(0..<18, id: \.self) { i in
                let base = 0.35 + 0.3 * (0.5 + 0.5 * sin(Double(i) * 0.9 + time * 7))
                let scale = active ? max(0.18, min(1.0, base * (0.45 + level))) : 0.22
                Capsule()
                    .fill(active ? Palette.mint : Palette.sage)
                    .frame(width: 3, height: CGFloat(26 * scale))
            }
        }
        .frame(height: 28, alignment: .center)
    }

    @ViewBuilder
    private var callWave: some View {
        let active = vm.iAmSpeaking || vm.someoneElseTalking
        if active {
            TimelineView(.periodic(from: Date(), by: 0.12)) { context in
                waveBars(active: true,
                         level: vm.iAmSpeaking ? vm.micLevel : 0.55,
                         time: context.date.timeIntervalSince1970)
            }
        } else {
            waveBars(active: false, level: 0, time: 0)
        }
    }

    private var callModeView: some View {
        VStack(spacing: 18) {
            HStack(spacing: 0) {
                leafVisual(text: initials(of: callTitle), size: 132, height: 212)
                VStack(alignment: .leading, spacing: 9) {
                    Text(callKicker)
                        .font(.system(size: 11, weight: .medium))
                        .tracking(1.6)
                        .foregroundColor(Palette.muted)
                    Text(callTitle)
                        .font(.system(size: 29, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                    connectedLine
                    callWave
                    Text(vm.groupCode.isEmpty
                         ? "\(vm.members.count) members"
                         : "Group \(vm.groupCode) · \(vm.members.count) members")
                        .font(.system(size: 13))
                        .foregroundColor(Palette.muted)
                    if vm.micMuted {
                        Text("Unmute to talk")
                            .font(.system(size: 12.5))
                            .foregroundColor(Palette.softRed)
                    } else if vm.members.count <= 1 {
                        Text("Share code \(vm.groupCode) — others tap Join Group.")
                            .font(.system(size: 12.5))
                            .foregroundColor(Palette.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(18)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 28).fill(Palette.card))
            .clipShape(RoundedRectangle(cornerRadius: 28))

            if let hint = vm.waitHint {
                HStack(spacing: 8) {
                    thinIcon("hand.raised", size: 15)
                    Text(hint)
                        .font(.system(size: 14, weight: .medium))
                }
                .foregroundColor(Palette.ink)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(Capsule().fill(Palette.mint))
            }

            memberCircles

            Text(speakingLine)
                .font(.system(size: 14))
                .foregroundColor(Palette.muted)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                dockCircle(icon: vm.micMuted ? "mic.slash" : "mic",
                           label: vm.micMuted ? "Unmute" : "Mute",
                           sub: vm.micMuted ? "Mic off" : "Mic open",
                           fill: vm.micMuted ? Palette.mint : Palette.cardSoft,
                           iconColor: vm.micMuted ? Palette.ink : .white) {
                    vm.toggleMicMute()
                }
                dockCircle(icon: audioIcon, label: "Speaker", sub: audioShort,
                           fill: Palette.cardSoft, iconColor: .white) {
                    vm.cycleAudioRoute()
                }
                dockCircle(icon: "xmark", label: "End", sub: "Leave",
                           fill: Palette.softRed, iconColor: Palette.ink) {
                    vm.leaveGroup()
                    selectedTab = .home
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Capsule().fill(Palette.card))
        }
    }

    private var speakingLine: String {
        if vm.micMuted { return "Your mic is muted" }
        if vm.iAmSpeaking { return "You are talking" }
        if vm.someoneElseTalking {
            return "\(speakerMember?.name ?? "Someone") is speaking"
        }
        if vm.members.count <= 1 { return "Waiting for others to join" }
        return vm.talkMode == .call
            ? "Nobody is talking — just start speaking"
            : "Nobody is talking"
    }

    private var memberRows: [[Member]] {
        stride(from: 0, to: vm.members.count, by: 4).map {
            Array(vm.members[$0..<min($0 + 4, vm.members.count)])
        }
    }

    private var memberCircles: some View {
        VStack(spacing: 14) {
            ForEach(Array(memberRows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 20) {
                    ForEach(row) { member in
                        memberCircle(member)
                    }
                }
            }
        }
    }

    private func memberCircle(_ member: Member) -> some View {
        let isSpeaker = member.id == vm.speakerId
        return VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(isSpeaker ? Palette.sage : Palette.card)
                    .frame(width: 62, height: 62)
                if isSpeaker {
                    Circle()
                        .stroke(Palette.mint, lineWidth: 2.5)
                        .frame(width: 70, height: 70)
                }
                Text(String(initials(of: member.name).prefix(1)))
                    .font(.system(size: 22, weight: .light))
                    .foregroundColor(.white)
            }
            .frame(width: 72, height: 72)
            Text(member.id == vm.myId ? "\(member.name) (you)" : member.name)
                .font(.system(size: 12.5, weight: isSpeaker ? .semibold : .regular))
                .foregroundColor(isSpeaker ? .white : Palette.muted)
                .lineLimit(1)
                .frame(width: 76)
                .multilineTextAlignment(.center)
        }
    }

    private func dockCircle(icon: String, label: String, sub: String,
                            fill: Color, iconColor: Color,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                ZStack {
                    Circle().fill(fill).frame(width: 56, height: 56)
                    thinIcon(icon, size: 20).foregroundColor(iconColor)
                }
                Text(label)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                Text(sub)
                    .font(.system(size: 10.5))
                    .foregroundColor(Palette.muted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Push to Talk

    private var pttModeView: some View {
        VStack(spacing: 18) {
            VStack(spacing: 5) {
                Text(vm.groupCode.isEmpty ? "Group" : "Group \(vm.groupCode)")
                    .font(.system(size: 24, weight: .semibold))
                Text("\(vm.members.count) members · \(vm.members.count <= 1 ? "Waiting" : "Connected")")
                    .font(.system(size: 13.5))
                    .foregroundColor(Palette.muted)
            }
            statusGridCard(showTitle: false)
            pttButton
            Text(speakingLine)
                .font(.system(size: 14))
                .foregroundColor(Palette.muted)
                .multilineTextAlignment(.center)
            if let hint = vm.waitHint {
                Text(hint)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundColor(Palette.mint)
            }
            HStack(spacing: 8) {
                dockCircle(icon: vm.micMuted ? "mic.slash" : "mic",
                           label: vm.micMuted ? "Unmute" : "Mute",
                           sub: vm.micMuted ? "Mic off" : "Mic live",
                           fill: vm.micMuted ? Palette.mint : Palette.card,
                           iconColor: vm.micMuted ? Palette.ink : .white) {
                    vm.toggleMicMute()
                }
                dockCircle(icon: vm.latchLocked ? "lock" : "lock.open",
                           label: "Latch",
                           sub: vm.latchLocked ? "Hands-free on" : "Hands-free",
                           fill: vm.latchLocked ? Palette.mint : Palette.card,
                           iconColor: vm.latchLocked ? Palette.ink : .white) {
                    vm.toggleLatch()
                }
                dockCircle(icon: audioIcon,
                           label: vm.routeKind == .phone ? "Speaker" : "Earbuds",
                           sub: audioShort,
                           fill: Palette.card, iconColor: .white) {
                    vm.cycleAudioRoute()
                }
                dockCircle(icon: "rectangle.portrait.and.arrow.right",
                           label: "Leave", sub: "End group",
                           fill: Palette.card, iconColor: Palette.softRed) {
                    vm.leaveGroup()
                    selectedTab = .home
                }
            }
        }
    }

    private var pttLabel: String {
        if vm.micMuted { return "MIC MUTED" }
        if vm.latchLocked { return "LATCHED — TAP LATCH TO STOP" }
        if vm.iAmSpeaking { return "TALKING…" }
        if vm.pttHeld && vm.mode == .client { return "ASKING…" }
        return "HOLD TO TALK"
    }

    private var pttButton: some View {
        ZStack {
            Circle()
                .stroke(Palette.sage.opacity(0.55), lineWidth: 10)
                .frame(width: 232, height: 232)
            Circle()
                .fill(vm.micMuted ? Palette.card
                      : vm.iAmSpeaking ? Palette.sage : Palette.mint)
                .frame(width: 216, height: 216)
            VStack(spacing: 12) {
                thinIcon(vm.micMuted ? "mic.slash" : "mic", size: 40)
                    .foregroundColor(vm.micMuted ? Palette.softRed
                                     : vm.iAmSpeaking ? .white : Palette.ink)
                Text(pttLabel)
                    .font(.system(size: 13, weight: .semibold))
                    .tracking(1.8)
                    .foregroundColor(vm.micMuted ? Palette.muted
                                     : vm.iAmSpeaking ? .white : Palette.ink)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 26)
            }
        }
        .frame(width: 244, height: 244)
        .scaleEffect(vm.pttHeld && !vm.micMuted ? 0.97 : 1.0)
        .animation(.easeOut(duration: 0.12), value: vm.pttHeld)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { _ in vm.pttPressed() }
                .onEnded { _ in vm.pttReleased() }
        )
        .onDisappear {
            if !vm.latchLocked { vm.pttReleased() }
        }
        .accessibilityLabel("Hold to talk")
    }

    // MARK: - Profile

    private var appVersionText: String {
        let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"]
            as? String) ?? "1.6"
        let build = (Bundle.main.infoDictionary?["CFBundleVersion"]
            as? String) ?? ""
        return build.isEmpty ? "Version \(version)" : "Version \(version) (build \(build))"
    }

    private var profileTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Profile")
                    .font(.system(size: 34, weight: .semibold))
                    .padding(.top, 8)
                namePill
                VStack(spacing: 0) {
                    profileRow(icon: "person", label: "Name",
                               value: myDisplayName)
                    profileDivider
                    profileRow(icon: "antenna.radiowaves.left.and.right",
                               label: "Bluetooth", value: vm.bluetoothStateText)
                    profileDivider
                    profileRow(icon: "person.2", label: "Group",
                               value: vm.inGroup
                                   ? (vm.groupCode.isEmpty
                                      ? "\(vm.members.count) members"
                                      : "Code \(vm.groupCode) · \(vm.members.count) members")
                                   : "Not in a group")
                    profileDivider
                    profileRow(icon: vm.talkMode == .call ? "phone" : "mic",
                               label: "Talk mode", value: vm.talkMode.label)
                    profileDivider
                    profileRow(icon: "info.circle", label: "App",
                               value: appVersionText)
                }
                .sageCard(padding: 6)

                Button(action: { vm.cycleAudioRoute() }) {
                    HStack(spacing: 12) {
                        thinIcon(audioIcon, size: 19)
                            .foregroundColor(Palette.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Audio route")
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundColor(.white)
                            Text("\(audioShort) · \(vm.routeModeLabel) — tap to change")
                                .font(.system(size: 12.5))
                                .foregroundColor(Palette.muted)
                        }
                        Spacer()
                        thinIcon("chevron.right", size: 13)
                            .foregroundColor(Palette.muted)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 28).fill(Palette.card))
                    .contentShape(RoundedRectangle(cornerRadius: 28))
                }
                .buttonStyle(.plain)

                Button(action: { vm.toggleMicMute() }) {
                    HStack(spacing: 12) {
                        thinIcon(vm.micMuted ? "mic.slash" : "mic", size: 19)
                            .foregroundColor(vm.micMuted ? Palette.softRed : Palette.mint)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(vm.micMuted ? "Unmute mic" : "Mute mic")
                                .font(.system(size: 15.5, weight: .medium))
                                .foregroundColor(.white)
                            Text(vm.micMuted
                                 ? "Mic is off"
                                 : vm.talkMode == .call && vm.inGroup
                                     ? "Mic is open (Call mode)"
                                     : "Mic opens when you talk")
                                .font(.system(size: 12.5))
                                .foregroundColor(Palette.muted)
                        }
                        Spacer()
                        thinIcon("chevron.right", size: 13)
                            .foregroundColor(Palette.muted)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 16)
                    .background(RoundedRectangle(cornerRadius: 28).fill(Palette.card))
                    .contentShape(RoundedRectangle(cornerRadius: 28))
                }
                .buttonStyle(.plain)

                runCheckCard

                if vm.inGroup {
                    pillButton(title: "Leave Group", fill: Palette.card,
                               textColor: Palette.softRed) {
                        vm.leaveGroup()
                        selectedTab = .home
                    }
                }
                Text("Install Version 1.6 on both phones so Call Mode and voice match.")
                    .font(.system(size: 12.5))
                    .foregroundColor(Palette.muted)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            .padding(20)
        }
    }

    private var profileDivider: some View {
        Rectangle()
            .fill(Palette.divider)
            .frame(height: 1)
            .padding(.leading, 52)
    }

    private func profileRow(icon: String, label: String, value: String) -> some View {
        HStack(spacing: 14) {
            ZStack {
                Circle().fill(Palette.sage).frame(width: 38, height: 38)
                thinIcon(icon, size: 16).foregroundColor(.white)
            }
            Text(label)
                .font(.system(size: 15.5))
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 14))
                .foregroundColor(Palette.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 13)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(IntercomViewModel())
    }
}
