import SwiftData
import SwiftUI

#if DEBUG
    import VisualizeTouches
#endif

struct HostListView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \SavedHost.name) private var hosts: [SavedHost]
    @State private var editing: HostDraft?
    @State private var hostToDelete: SavedHost?
    @State private var session: SessionModel?
    @State private var nearby = NearbyMacs()
    @State private var watch = HostWatch()
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var sessionAccount: String?
    @State private var unlocking = false
    @State private var vaultError: SessionError?
    private let requests = ConnectionRequests.shared

    var body: some View {
        NavigationStack {
            MacWall {
                ForEach(hosts) { host in box(for: host) }
                ForEach(unsaved) { mac in
                    Button {
                        Task { await add(mac) }
                    } label: {
                        EmptyBox(name: mac.name)
                    }
                    .buttonStyle(KnockButtonStyle())
                    .accessibilityLabel("Add \(mac.name)")
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
                }
            }
            .overlay {
                if hosts.isEmpty, nearby.macs.isEmpty {
                    ClearOfFold { VacantWall { editing = HostDraft() } }
                }
            }
            .background { Wall().ignoresSafeArea() }
            .signed("Roost")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Settings", systemImage: "gearshape.fill") { showSettings = true }
                        .buttonStyle(PegButtonStyle())
                }
                .sharedBackgroundVisibility(.hidden)
                .axisBehavior(.verticalPreferred)
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Add Mac", systemImage: "plus") { editing = HostDraft() }
                        .buttonStyle(PegButtonStyle())
                }
                .sharedBackgroundVisibility(.hidden)
                .axisBehavior(.verticalPreferred)
                .visibilityPriority(.high)
            }
        }
        .animation(Motion.arrive, value: nearby.macs)
        .task(id: watched) { await keepWatch() }
        .onAppear {
            nearby.start()
            if let bench = BenchMode.current, session == nil,
                let host = hosts.first(where: { bench.host == nil || $0.name == bench.host })
            {
                Task { await connect(host, bench: bench) }
            }
        }
        .onDisappear { nearby.stop() }
        .onChange(of: requests.pending, initial: true) { _, id in
            guard let id else { return }
            requests.pending = nil
            guard let host = hosts.first(where: { $0.keychainAccount == id }) else { return }
            guard session == nil || sessionAccount != id else { return }
            Task { await connect(host) }
        }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .sheet(item: $editing) { draft in
            HostEditor(draft: draft) { saved in
                Task { await save(saved) }
            }
        }
        .notice(error: $vaultError)
        .notice(
            item: $hostToDelete, asleep: true, title: { "Remove \($0.name)?" },
            message: { _ in "The Mac and its saved password will be removed from this iPhone." }
        ) { host in
            Button("Keep") { hostToDelete = nil }
                .buttonStyle(PlankButtonStyle(fill: Palette.sand))
            Button("Remove", role: .destructive) {
                hostToDelete = nil
                Keychain.removePassword(for: host.keychainAccount)
                context.delete(host)
                saveAndPublish()
            }
            .buttonStyle(PlankButtonStyle(fill: Palette.roof))
        }
        .fullScreenCover(item: $session) { model in
            SessionView(model: model)
                #if DEBUG
                    .visualizeTouches()
                #endif
        }
    }

    private var unsaved: [NearbyMacs.Mac] {
        nearby.macs.filter { mac in !hosts.contains { isSame($0, mac) } }
    }

    private func isSame(_ host: SavedHost, _ mac: NearbyMacs.Mac) -> Bool {
        host.name.caseInsensitiveCompare(mac.name) == .orderedSame
    }

    private var watched: [HostWatch.Target] {
        guard scenePhase == .active, session == nil, BenchMode.current == nil else { return [] }
        return hosts.map { HostWatch.Target(id: $0.keychainAccount, address: $0.address, port: $0.port) }
    }

    private func keepWatch() async {
        while !Task.isCancelled, !watched.isEmpty {
            await watch.check(watched)
            try? await Task.sleep(for: .seconds(30))
        }
    }

    private func box(for host: SavedHost) -> some View {
        let heard = nearby.macs.contains { isSame(host, $0) }
        let presence = heard ? .awake : watch.presence(of: host.keychainAccount)
        return Button {
            Task { await connect(host) }
        } label: {
            MacBox(
                name: host.name, highPerformance: host.highPerformance, lastConnected: host.lastConnected,
                presence: presence)
        }
        .buttonStyle(KnockButtonStyle())
        .accessibilityValue(Text(presence.label))
        .accessibilityHint("Connects")
        .overlay(alignment: .topTrailing) {
            PegMenu(
                title: "Options for \(host.name)", symbol: "ellipsis", fill: Palette.moss, ink: Palette.cream
            ) {
                MenuPlank(title: "Edit", symbol: "pencil", waits: true) { editing = HostDraft(host) }
                MenuPlank(title: "Remove", symbol: "trash", destructive: true, waits: true) { hostToDelete = host }
            }
            .offset(x: Space.xs, y: -Space.s)
        }
        .transition(.scale(scale: 0.9).combined(with: .opacity))
    }

    private func connect(_ host: SavedHost, bench: BenchMode? = nil) async {
        guard !unlocking else { return }
        unlocking = true
        defer { unlocking = false }
        if let bench { BenchMode.trace("connect \(bench.path) to \(host.name)") }
        let password: String?
        do {
            password = try await PasswordVault.password(
                for: host.keychainAccount, reason: "Unlock the password for \(host.name)")
        } catch {
            if bench != nil { BenchMode.trace("password locked: \(error.localizedDescription)") }
            report(error, title: "Password Locked")
            return
        }
        guard let password else {
            if bench != nil { BenchMode.trace("no saved password") }
            editing = HostDraft(host)
            return
        }
        host.lastConnected = .now
        session?.close()
        let model = SessionModel(
            title: host.name, address: host.address, port: UInt16(clamping: host.port),
            username: host.username, password: password,
            highPerformance: bench.map { $0.path == "hp" } ?? host.highPerformance, bench: bench
        )
        if bench == nil { model.onHighPerformanceChange = { host.highPerformance = $0 } }
        model.onClose = {
            session = nil
            sessionAccount = nil
        }
        requests.disconnect = { [weak model] in model?.close() }
        sessionAccount = host.keychainAccount
        session = model
        model.connect()
    }

    private func add(_ mac: NearbyMacs.Mac) async {
        var draft = HostDraft()
        draft.name = mac.name
        draft.address = await NearbyMacs.address(of: mac) ?? ""
        editing = draft
    }

    private func report(_ error: any Error, title: String) {
        guard !PasswordVault.isCancellation(error) else { return }
        vaultError = SessionError(title: title, message: error.localizedDescription)
    }

    private func save(_ draft: HostDraft) async {
        do {
            if draft.password.isEmpty, let existing = draft.existing {
                try await PasswordVault.move(from: existing.keychainAccount, to: draft.keychainAccount)
            } else {
                try PasswordVault.store(draft.password, for: draft.keychainAccount)
                if let old = draft.existing?.keychainAccount, old != draft.keychainAccount {
                    Keychain.removePassword(for: old)
                }
            }
        } catch {
            report(error, title: "Not Saved")
            return
        }
        if let existing = draft.existing {
            existing.name = draft.name
            existing.address = draft.address
            existing.port = draft.port
            existing.username = draft.username
            existing.highPerformance = draft.highPerformance
        } else {
            let host = SavedHost(name: draft.name, address: draft.address, port: draft.port, username: draft.username)
            host.highPerformance = draft.highPerformance
            context.insert(host)
        }
        saveAndPublish()
    }

    private func saveAndPublish() {
        do {
            try context.save()
        } catch {
            report(error, title: "Not Saved")
        }
        RoostApp.publishMacs()
    }
}

struct HostDraft: Identifiable {
    let id = UUID()
    var existing: SavedHost?
    var name = ""
    var address = ""
    var port = 5900
    var username = ""
    var password = ""
    var hasSavedPassword = false
    var highPerformance = true

    init() {}

    init(_ host: SavedHost) {
        existing = host
        name = host.name
        address = host.address
        port = host.port
        username = host.username
        hasSavedPassword = PasswordVault.contains(host.keychainAccount)
        highPerformance = host.highPerformance
    }

    var keychainAccount: String { SavedHost.keychainAccount(username: username, address: address, port: port) }

    var isValid: Bool {
        !address.trimmingCharacters(in: .whitespaces).isEmpty && !username.isEmpty
            && (!password.isEmpty || hasSavedPassword) && (1...65535).contains(port)
    }
}

private struct HostEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: HostDraft
    @State private var showOptions = false
    let onSave: (HostDraft) -> Void

    init(draft: HostDraft, onSave: @escaping (HostDraft) -> Void) {
        self.draft = draft
        self.onSave = onSave
    }

    var body: some View {
        BoardScreen(title: draft.existing == nil ? "Add Mac" : "Edit Mac") {
            Section {
                TextField("Name", text: $draft.name, prompt: hint("Mac Studio"))
                TextField("Address", text: $draft.address, prompt: hint("my-mac.tailnet.ts.net"))
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } header: {
                Text("Mac")
            } footer: {
                Text("Its Tailscale name works from anywhere.")
            }
            Section {
                TextField("Username", text: $draft.username, prompt: hint("Mac account name"))
                    .textContentType(.username)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                SecureField(
                    "Password", text: $draft.password,
                    prompt: hint(draft.hasSavedPassword ? "Saved. Type to replace it" : "Password")
                )
                .textContentType(.password)
            } header: {
                Text("Mac Login")
            } footer: {
                Text("Kept in this iPhone's Keychain.")
            }
            Section {
                DisclosureGroup("Options", isExpanded: $showOptions) {
                    Toggle(isOn: $draft.highPerformance) {
                        Label {
                            Text("High Performance")
                            Text("Smooth HEVC video and sound. Apple silicon Mac, macOS 14 or later.")
                        } icon: {
                            Image(systemName: "bolt.fill")
                        }
                    }
                    LabeledContent("Port") {
                        TextField("Port", value: $draft.port, format: .number.grouping(.never))
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                    }
                }
            } footer: {
                if showOptions {
                    Text("Screen Sharing must be on in System Settings → General → Sharing.")
                }
            }
        } bar: {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                    .buttonStyle(PegButtonStyle())
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
            ToolbarItem(placement: .topBarPinnedTrailing) {
                Button("Save", systemImage: "checkmark") {
                    var saved = draft
                    saved.address = saved.address.trimmingCharacters(in: .whitespaces)
                    if saved.name.isEmpty { saved.name = saved.address }
                    onSave(saved)
                    dismiss()
                }
                .buttonStyle(PegButtonStyle(fill: Palette.yolk))
                .disabled(!draft.isValid)
            }
            .sharedBackgroundVisibility(.hidden)
            .axisBehavior(.verticalPreferred)
        }
    }

    private func hint(_ text: LocalizedStringKey) -> Text { Text(text).foregroundStyle(Palette.bark) }
}

private struct VacantWall: View {
    let add: () -> Void

    var body: some View {
        VStack(spacing: Space.xl) {
            Button(action: add) {
                BoxFrame(seed: 5, lift: 0) {
                    NestHole(empty: true)
                } plate: {
                    Text("Vacant").font(.title2.weight(.black).width(.condensed)).textCase(.uppercase)
                        .foregroundStyle(Palette.ink)
                }
                .frame(width: 230)
            }
            .buttonStyle(KnockButtonStyle())
            .accessibilityHidden(true)
            Text("Add a Mac with Screen Sharing turned on to control it from here.")
                .font(.body.weight(.medium))
                .foregroundStyle(Palette.cream)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 300)
            Button("Add Mac", action: add).buttonStyle(PlankButtonStyle())
        }
        .padding(Space.xl)
    }
}
