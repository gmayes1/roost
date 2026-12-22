import AppIntents
import SwiftUI
import TipKit

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(Preferences.defaultTouchMode) private var touchMode = SessionView.Mode.control.rawValue
    @AppStorage(Preferences.pointerSpeed) private var pointerSpeed = 1.0
    @AppStorage(Preferences.naturalScrolling) private var naturalScrolling = true
    @AppStorage(Preferences.scrollSpeed) private var scrollSpeed = 1
    @AppStorage(Preferences.fillWhenOpen) private var fillWhenOpen = true
    @AppStorage(Preferences.matchMacShape) private var matchMacShape = true
    @AppStorage(Preferences.syncClipboard) private var syncClipboard = true
    @AppStorage(Preferences.playAudio) private var playAudio = true
    @AppStorage(Preferences.pipAutomatically) private var pipAutomatically = true
    @AppStorage(Preferences.haptics) private var haptics = true
    @AppStorage(Preferences.showBadge) private var showBadge = true
    @AppStorage(Preferences.showLatency) private var showLatency = true
    @AppStorage(Preferences.sharpenPicture) private var sharpenPicture = true
    @AppStorage(Preferences.requireFaceID) private var requireFaceID = true
    @State private var tipsReset = false
    @State private var reports: [URL] = []
    @State private var changingProtection = false
    @State private var protectionError: SessionError?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker(selection: $touchMode) {
                        ForEach(SessionView.Mode.allCases) { mode in
                            Label(mode.rawValue, systemImage: mode.symbol).tag(mode.rawValue)
                        }
                    } label: {
                        Label("Touch Starts In", systemImage: "hand.tap")
                    }
                    LabeledContent {
                        Slider(value: $pointerSpeed, in: 0.5...2.5, step: 0.25)
                            .frame(maxWidth: 180)
                    } label: {
                        Label("Pointer Speed", systemImage: "cursorarrow.motionlines")
                    }
                    Toggle(isOn: $naturalScrolling) {
                        Label("Natural Scrolling", systemImage: "arrow.up.and.down.text.horizontal")
                    }
                    Picker(selection: $scrollSpeed) {
                        Text("Normal").tag(1)
                        Text("Fast").tag(2)
                        Text("Fastest").tag(3)
                    } label: {
                        Label("Scroll Speed", systemImage: "scroll")
                    }
                } header: {
                    Text("Touch & Trackpad")
                } footer: {
                    Text("Applies to the trackpad, touch scrolling and a mouse wheel.")
                }

                Section {
                    Toggle(isOn: $fillWhenOpen) {
                        Label {
                            Text("Fill the Open Screen")
                            Text("Edge to edge, no black bars")
                        } icon: {
                            Image(systemName: "rectangle.expand.vertical")
                        }
                    }
                    Toggle(isOn: $matchMacShape) {
                        Label {
                            Text("Reshape the Mac's Display")
                            Text("Asks the Mac to match the Duo, then restores it")
                        } icon: {
                            Image(systemName: "aspectratio")
                        }
                    }
                    Toggle(isOn: $sharpenPicture) {
                        Label {
                            Text("Sharpen the Picture")
                            Text("Upscales with MetalFX when the Mac sends fewer pixels than this screen has")
                        } icon: {
                            Image(systemName: "sparkles.rectangle.stack")
                        }
                    }
                    Toggle(isOn: $showBadge) {
                        Label("Show Connection Info on Connect", systemImage: "gauge.with.dots.needle.67percent")
                    }
                    Toggle(isOn: $showLatency) {
                        Label {
                            Text("Show Live Latency")
                            Text("Round trip, frame rate and stream sharpness while connected")
                        } icon: {
                            Image(systemName: "stopwatch")
                        }
                    }
                } header: {
                    Text("Display")
                }

                Section {
                    Toggle(isOn: $playAudio) {
                        Label {
                            Text("Play Mac Sound")
                            Text("High Performance sessions")
                        } icon: {
                            Image(systemName: "speaker.wave.2")
                        }
                    }
                    Toggle(isOn: $syncClipboard) {
                        Label {
                            Text("Copy From Mac Automatically")
                            Text("What you copy on the Mac lands on this iPhone")
                        } icon: {
                            Image(systemName: "doc.on.clipboard")
                        }
                    }
                    Toggle(isOn: $pipAutomatically) {
                        Label {
                            Text("Picture in Picture When Leaving")
                            Text("Keeps the Mac in a floating window")
                        } icon: {
                            Image(systemName: "pip")
                        }
                    }
                    Toggle(isOn: $haptics) {
                        Label("Haptics", systemImage: "hand.tap.fill")
                    }
                } header: {
                    Text("Session")
                }

                Section {
                    Toggle(isOn: protection) {
                        Label {
                            Text("Require Face ID to Connect")
                            Text("Your passcode works too")
                        } icon: {
                            Image(systemName: "faceid")
                        }
                    }
                    .disabled(changingProtection || !PasswordVault.canAuthenticate)
                } header: {
                    Text("Security")
                } footer: {
                    if !PasswordVault.canAuthenticate {
                        Text("Set a passcode on this iPhone to use this.")
                    }
                }

                Section {
                    ShortcutsLink()
                        .shortcutsLinkStyle(.automaticOutline)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } header: {
                    Text("Siri & Shortcuts")
                } footer: {
                    Text("Say “Connect to nest studio with Roost”, or add it to the Home Screen from Shortcuts.")
                }

                Section {
                    Button {
                        try? Tips.resetDatastore()
                        try? Tips.configure([.displayFrequency(.immediate)])
                        tipsReset = true
                    } label: {
                        Label(
                            tipsReset ? "Tips Will Show Again" : "Show Tips Again",
                            systemImage: tipsReset ? "checkmark" : "lightbulb")
                    }
                    .disabled(tipsReset)
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(
                                "On the Mac, open System Settings → General → Sharing and turn on Screen Sharing. For High Performance, the Mac needs Apple silicon and macOS 14 or later."
                            )
                            Text(
                                "To reach the Mac away from home, install Tailscale on both and use the Mac's Tailscale name as its address."
                            )
                        }
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    } label: {
                        Label("Setting Up a Mac", systemImage: "questionmark.circle")
                    }
                    if !reports.isEmpty {
                        ShareLink(items: reports) {
                            Label {
                                Text("Share Performance Reports")
                                Text("^[\(reports.count) file](inflect: true), kept only on this iPhone")
                            } icon: {
                                Image(systemName: "waveform.path.ecg.rectangle")
                            }
                        }
                    }
                    LabeledContent(
                        "Version",
                        value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                            ?? "1.0")
                } header: {
                    Text("Help")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .task { reports = await FieldReports.shared.files() }
            .alert(protectionError?.title ?? "Not Changed", item: $protectionError) { _ in
                Button("OK") {}
            } message: { error in
                Text(error.message)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", role: .confirm) { dismiss() }
                }
            }
        }
    }

    private var protection: Binding<Bool> {
        Binding {
            requireFaceID && PasswordVault.canAuthenticate
        } set: { on in
            changingProtection = true
            Task {
                defer { changingProtection = false }
                do {
                    try await PasswordVault.setRequiresFaceID(on, accounts: MacDirectory.load().map(\.id))
                } catch {
                    guard !PasswordVault.isCancellation(error) else { return }
                    protectionError = SessionError(title: "Not Changed", message: error.localizedDescription)
                }
            }
        }
    }
}
