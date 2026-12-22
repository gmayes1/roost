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
    @State private var showSettings = false
    @State private var sessionAccount: String?
    @State private var unlocking = false
    @State private var vaultError: SessionError?
    private let requests = ConnectionRequests.shared

    var body: some View {
        NavigationStack {
            List {
                ForEach(hosts) { host in
                    Button {
                        Task { await connect(host) }
                    } label: {
                        HostRow(host: host)
                    }
                    .contextMenu {
                        Button("Edit", systemImage: "pencil") { editing = HostDraft(host) }
                        Button("Delete", systemImage: "trash", role: .destructive) { hostToDelete = host }
                    }
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) {
                            hostToDelete = host
                        }
                        Button("Edit", systemImage: "pencil") {
                            editing = HostDraft(host)
                        }
                        .tint(.orange)
                    }
                }
                let unsaved = nearby.macs.filter { mac in !hosts.contains { $0.name == mac.name } }
                if !unsaved.isEmpty {
                    Section("Nearby") {
                        ForEach(unsaved) { mac in
                            Button {
                                Task { await add(mac) }
                            } label: {
                                Label {
                                    Text(mac.name)
                                } icon: {
                                    Image(systemName: "wifi").foregroundStyle(.tint)
                                }
                            }
                        }
                    }
                }
            }
            .animation(.spring(duration: 0.3, bounce: 0), value: nearby.macs)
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
            .overlay {
                if hosts.isEmpty, nearby.macs.isEmpty {
                    ContentUnavailableView {
                        Label("No Macs Yet", systemImage: "desktopcomputer")
                    } description: {
                        Text("Add a Mac with Screen Sharing turned on to control it from here.")
                    } actions: {
                        Button("Add Mac") { editing = HostDraft() }
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .navigationTitle("Roost")
            .toolbar {
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button("Add Mac", systemImage: "plus") { editing = HostDraft() }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button("Settings", systemImage: "gearshape") { showSettings = true }
                }
            }
            .sheet(isPresented: $showSettings) { SettingsView() }
            .sheet(item: $editing) { draft in
                HostEditor(draft: draft) { saved in
                    Task { await save(saved) }
                }
            }
            .alert(vaultError?.title ?? "Password Unavailable", item: $vaultError) { _ in
                Button("OK") {}
            } message: { error in
                Text(error.message)
            }
            .confirmationDialog("Remove this Mac?", item: $hostToDelete) { host in
                Button("Remove \(host.name)", role: .destructive) {
                    Keychain.removePassword(for: host.keychainAccount)
                    context.delete(host)
                    saveAndPublish()
                }
            } message: { host in
                Text("\(host.name) and its saved password will be removed from this iPhone.")
            }
            .fullScreenCover(item: $session) { model in
                SessionView(model: model)
                    #if DEBUG
                        .visualizeTouches()
                    #endif
            }
        }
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

private struct HostRow: View {
    let host: SavedHost

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(host.name).font(.headline)
                    if host.highPerformance {
                        Image(systemName: "bolt.fill")
                            .font(.caption)
                            .foregroundStyle(.yellow)
                            .accessibilityLabel("High Performance")
                    }
                    Spacer(minLength: 8)
                    if let last = host.lastConnected {
                        Text(last, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(host.address)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        } icon: {
            Image(systemName: "macstudio").foregroundStyle(.tint)
        }
        .contentShape(.rect)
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
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $draft.name, prompt: Text("Mac Studio"))
                    TextField("Address", text: $draft.address, prompt: Text("my-mac.tailnet.ts.net"))
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Mac")
                } footer: {
                    Text("Its Tailscale name works from anywhere.")
                }
                Section {
                    TextField("Username", text: $draft.username, prompt: Text("Mac account name"))
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField(
                        "Password", text: $draft.password,
                        prompt: Text(draft.hasSavedPassword ? "Saved. Type to replace it" : "Password")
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
                                Image(systemName: "bolt.fill").foregroundStyle(.yellow)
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
            }
            .navigationTitle(draft.existing == nil ? "Add Mac" : "Edit Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", role: .confirm) {
                        var saved = draft
                        saved.address = saved.address.trimmingCharacters(in: .whitespaces)
                        if saved.name.isEmpty { saved.name = saved.address }
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(!draft.isValid)
                }
            }
        }
    }
}
