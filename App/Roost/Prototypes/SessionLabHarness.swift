import RoostKit
import SwiftUI

struct SessionLabHarness: View {
    @State private var posture: DuoPosture
    private let pinned: Bool
    private let variant: SessionLayoutVariant?
    @State private var model = SessionModel(title: "Studio", address: "studio.local", port: 5900, username: "", password: "", highPerformance: true)
    @State private var mode: SessionView.Mode = .control
    @State private var softKeyboard = false

    init(posture: DuoPosture? = nil, variant: SessionLayoutVariant? = nil) {
        self.variant = variant
        let argument = UserDefaults.standard.string(forKey: "labPosture")
        let resolved = posture ?? (argument == "closed" ? .closed : argument == "half" ? .partiallyOpen : nil)
        _posture = State(initialValue: resolved ?? .unknown)
        pinned = resolved != nil
    }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let insets = geometry.safeAreaInsets
                let content = CGRect(x: insets.leading, y: insets.top, width: geometry.size.width, height: geometry.size.height)
                let window = CGSize(
                    width: geometry.size.width + insets.leading + insets.trailing,
                    height: geometry.size.height + insets.top + insets.bottom
                )
                switch DuoLayout.make(posture: posture, content: content, window: window, remoteAspect: 16 / 10) {
                case .display:
                    StandInScreen()
                        .ignoresSafeArea(edges: .vertical)
                case .split(let screen, let deck):
                    SessionLayoutLab(
                        model: model,
                        posture: posture,
                        screen: screen,
                        deck: deck,
                        mode: $mode,
                        softKeyboard: $softKeyboard,
                        disconnect: {},
                        pinned: variant
                    ) { size in
                        StandInScreen()
                            .frame(width: size.width, height: size.height)
                            .clipped()
                    } pad: { size in
                        StandInPad(size: size)
                    } more: {
                        Button("Connection Info", systemImage: "gauge.with.dots.needle.67percent") {}
                        Button("Settings", systemImage: "gearshape") {}
                        Menu("Clipboard", systemImage: "doc.on.clipboard") {
                            Button("Paste to Mac", systemImage: "doc.on.clipboard") {}
                        }
                    } performance: {
                        Button("Performance", systemImage: "bolt.fill") {}
                    }
                }
            }
            .background {
                if !pinned { HingeObserver { posture = $0 } }
            }
            .navigationTitle("Studio")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackgroundVisibility(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Touch Mode", systemImage: mode.symbol) {}
                }
                ToolbarItem {
                    Button("Keyboard", systemImage: "keyboard") {}
                }
                ToolbarItem {
                    Button("Performance", systemImage: "bolt.fill") {}
                }
                ToolbarItem(placement: .topBarPinnedTrailing) {
                    Button("Disconnect", systemImage: "xmark", role: .close) {}
                }
            }
            .toolbarVisibility(.hidden, for: .statusBar)
        }
        .preferredColorScheme(.dark)
    }
}

private struct StandInScreen: View {
    var body: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(colors: [Color(red: 0.16, green: 0.22, blue: 0.42), Color(red: 0.55, green: 0.34, blue: 0.52)], startPoint: .topLeading, endPoint: .bottomTrailing)
            VStack(spacing: 0) {
                HStack(spacing: 14) {
                    Image(systemName: "apple.logo")
                    Text("Finder").bold()
                    Text("File")
                    Text("Edit")
                    Text("View")
                    Spacer()
                    Text("Thu 11 Dec  21:52")
                }
                .font(.system(size: 9))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 16)
                .background(.black.opacity(0.25))
                GeometryReader { area in
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(white: 0.14))
                        .overlay(alignment: .top) {
                            HStack(spacing: 4) {
                                Circle().fill(.red).frame(width: 6)
                                Circle().fill(.yellow).frame(width: 6)
                                Circle().fill(.green).frame(width: 6)
                                Spacer()
                            }
                            .padding(6)
                        }
                        .frame(width: area.size.width * 0.55, height: area.size.height * 0.6)
                        .offset(x: area.size.width * 0.08, y: area.size.height * 0.12)
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color(white: 0.92))
                        .frame(width: area.size.width * 0.4, height: area.size.height * 0.5)
                        .offset(x: area.size.width * 0.5, y: area.size.height * 0.3)
                }
            }
            Image(systemName: "cursorarrow")
                .foregroundStyle(.white)
                .shadow(radius: 1)
                .offset(x: 120, y: 90)
        }
    }
}

private struct StandInPad: View {
    let size: CGSize

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(.white.opacity(0.07))
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .strokeBorder(.white.opacity(0.12), lineWidth: 1)
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
        .frame(width: size.width, height: size.height)
    }
}

#Preview("Current") {
    SessionLabHarness(posture: .partiallyOpen, variant: .current)
}

#Preview("Laptop") {
    SessionLabHarness(posture: .partiallyOpen, variant: .laptop)
}

#Preview("Bare") {
    SessionLabHarness(posture: .partiallyOpen, variant: .bare)
}

#Preview("Rail") {
    SessionLabHarness(posture: .partiallyOpen, variant: .rail)
}

#Preview("Rail, closed") {
    SessionLabHarness(posture: .closed, variant: .rail)
}
