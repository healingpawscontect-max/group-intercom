import SwiftUI

/// Dark, polished English UI mirroring Android v3: name field,
/// Create/Join, found groups, members, STATUS card, Run Check,
/// audio route pill and a big round Hold to Talk button.
struct ContentView: View {
    @EnvironmentObject private var vm: IntercomViewModel

    private let background = Color(red: 0.05, green: 0.07, blue: 0.10)
    private let card = Color(red: 0.10, green: 0.13, blue: 0.18)
    private let accent = Color(red: 0.16, green: 0.78, blue: 0.45)
    private let accentDark = Color(red: 0.0, green: 0.42, blue: 0.36)

    var body: some View {
        ZStack {
            background.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 16) {
                    header
                    banner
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
                    audioPill
                    talkButton
                    footerNote
                }
                .padding(18)
            }
        }
        .foregroundColor(.white)
    }

    // MARK: - Header

    private var header: some View {
        VStack(spacing: 4) {
            Text("Group Intercom")
                .font(.system(size: 30, weight: .bold))
            Text("Version 1.3 · Bluetooth group walkie-talkie")
                .font(.system(size: 13))
                .foregroundColor(.gray)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 8)
    }

    // MARK: - Connection banner

    private var banner: some View {
        let codePart = vm.groupCode.isEmpty ? "" : " · Group code \(vm.groupCode)"
        let text: String
        let color: Color
        switch vm.mode {
        case .idle:
            text = "🔴 NOT CONNECTED — create or join a group"
            color = Color.white.opacity(0.08)
        case .scanning:
            text = "🟡 SCANNING for groups…"
            color = Color(red: 0.72, green: 0.47, blue: 0.12)
        case .joining:
            text = "🟡 CONNECTING…\(codePart)"
            color = Color(red: 0.72, green: 0.47, blue: 0.12)
        case .hosting where vm.members.count <= 1:
            text = "🟡 GROUP CREATED\(codePart)\nWaiting for others to join…"
            color = Color(red: 0.72, green: 0.47, blue: 0.12)
        case .hosting, .client:
            text = "🟢 CONNECTED — \(vm.members.count) members\(codePart)"
                + "\nVoice sent \(vm.txPackets) · received \(vm.rxPackets) packets"
                + (vm.txDropped > 0 ? " · dropped \(vm.txDropped)" : "")
            color = Color(red: 0.15, green: 0.55, blue: 0.28)
        }
        return Text(text)
            .font(.system(size: 16, weight: .bold))
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .padding(.horizontal, 12)
            .background(color)
            .cornerRadius(14)
    }

    // MARK: - Name

    private var nameCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("YOUR NAME")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.gray)
            TextField("Type your name", text: $vm.name)
                .textFieldStyle(.plain)
                .font(.system(size: 17))
                .padding(12)
                .background(Color.white.opacity(0.07))
                .cornerRadius(10)
                .disabled(vm.mode != .idle)
                .autocorrectionDisabled(true)
        }
        .padding(14)
        .background(card)
        .cornerRadius(16)
    }

    // MARK: - Create / Join / Leave

    private var actionButtons: some View {
        VStack(spacing: 10) {
            if vm.inGroup || vm.mode == .joining {
                Button(action: { vm.leaveGroup() }) {
                    Text("Leave Group")
                        .font(.system(size: 17, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color(red: 0.65, green: 0.16, blue: 0.16))
                        .cornerRadius(14)
                }
            } else {
                HStack(spacing: 10) {
                    Button(action: { vm.createGroup() }) {
                        Text("Create Group")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(accentDark)
                            .cornerRadius(14)
                    }
                    Button(action: { vm.joinGroupTapped() }) {
                        Text(vm.mode == .scanning ? "Scanning…" : "Join Group")
                            .font(.system(size: 17, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 16)
                            .background(accent)
                            .foregroundColor(.black)
                            .cornerRadius(14)
                    }
                    .disabled(vm.mode == .scanning)
                    .opacity(vm.mode == .scanning ? 0.6 : 1)
                }
                Text("One phone taps Create Group. The others tap Join Group.")
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }
        }
    }

    // MARK: - Found groups

    private var foundGroupsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("GROUPS NEARBY")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.gray)
            if vm.mode == .scanning {
                Text("Scanning… \(vm.devicesSeen) device(s) seen")
                    .font(.system(size: 13))
                    .foregroundColor(.gray)
            }
            ForEach(vm.foundGroups) { group in
                Button(action: { vm.join(group) }) {
                    Text("Join \(group.name)'s group"
                         + (group.code.isEmpty ? "" : " · Code \(group.code)"))
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                        .background(accentDark)
                        .cornerRadius(12)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card)
        .cornerRadius(16)
    }

    // MARK: - Members

    private var membersCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("MEMBERS (\(vm.members.count)/6)")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.gray)
            if vm.members.isEmpty {
                Text("Waiting for members…")
                    .font(.system(size: 14))
                    .foregroundColor(.gray)
            }
            ForEach(vm.members) { member in
                HStack {
                    Circle()
                        .fill(member.id == vm.speakerId ? accent : Color.gray.opacity(0.5))
                        .frame(width: 10, height: 10)
                    Text(member.name + (member.id == vm.myId ? " (you)" : "")
                         + (member.id == 0 ? " · host" : ""))
                        .font(.system(size: 16,
                                      weight: member.id == vm.speakerId ? .bold : .regular))
                    Spacer()
                    if member.id == vm.speakerId {
                        Text("🎙 talking")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(accent)
                    }
                }
                .padding(.vertical, 8)
                .padding(.horizontal, 10)
                .background(member.id == vm.speakerId
                            ? accent.opacity(0.15) : Color.white.opacity(0.04))
                .cornerRadius(10)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card)
        .cornerRadius(16)
    }

    // MARK: - Status

    private var statusCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("STATUS")
                .font(.system(size: 11, weight: .semibold))
                .foregroundColor(.gray)
            Text(vm.statusHeadline)
                .font(.system(size: 16, weight: .semibold))
            ForEach(Array(vm.statusEvents.enumerated()), id: \.offset) { _, event in
                Text(event)
                    .font(.system(size: 12))
                    .foregroundColor(.gray)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card)
        .cornerRadius(16)
    }

    // MARK: - Run Check

    private var runCheckCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: { vm.runCheck() }) {
                Text("Run Check")
                    .font(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(Color.white.opacity(0.10))
                    .cornerRadius(12)
            }
            ForEach(Array(vm.checkLines.enumerated()), id: \.offset) { _, line in
                Text(line)
                    .font(.system(size: 13))
                    .foregroundColor(line.hasPrefix("✗") ? .red : .white.opacity(0.85))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(card)
        .cornerRadius(16)
    }

    // MARK: - Audio pill

    private var audioPill: some View {
        Button(action: { vm.cycleAudioRoute() }) {
            Text("Audio: \(vm.routeKind.label) (\(vm.routeModeLabel)) — tap to change")
                .font(.system(size: 14, weight: .semibold))
                .padding(.vertical, 10)
                .padding(.horizontal, 18)
                .background(Color.white.opacity(0.10))
                .cornerRadius(999)
        }
    }

    // MARK: - Talk button

    private var talkButtonColor: Color {
        if vm.iAmSpeaking { return Color(red: 0.85, green: 0.20, blue: 0.20) }
        if vm.someoneElseTalking { return Color(red: 0.90, green: 0.62, blue: 0.10) }
        if vm.inGroup { return accent }
        return Color.gray.opacity(0.45)
    }

    private var talkButtonLabel: String {
        if vm.iAmSpeaking { return "You are\ntalking" }
        if vm.someoneElseTalking { return "Someone else\nis talking" }
        if vm.pttHeld && vm.mode == .client { return "Asking\nhost…" }
        return "Hold\nto Talk"
    }

    private var talkButton: some View {
        Text(talkButtonLabel)
            .font(.system(size: 24, weight: .bold))
            .multilineTextAlignment(.center)
            .foregroundColor(vm.iAmSpeaking || vm.someoneElseTalking ? .white : .black)
            .frame(width: 190, height: 190)
            .background(Circle().fill(talkButtonColor))
            .shadow(color: talkButtonColor.opacity(0.45), radius: vm.iAmSpeaking ? 24 : 10)
            .scaleEffect(vm.pttHeld ? 0.96 : 1.0)
            .animation(.easeInOut(duration: 0.12), value: vm.pttHeld)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in vm.pttPressed() }
                    .onEnded { _ in vm.pttReleased() }
            )
            .onDisappear { vm.pttReleased() }
            .padding(.vertical, 6)
    }

    private var footerNote: some View {
        Text("Keep the app open and phones within ~10–30 metres. One person talks at a time.")
            .font(.system(size: 12))
            .foregroundColor(.gray)
            .multilineTextAlignment(.center)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
            .environmentObject(IntercomViewModel())
    }
}
