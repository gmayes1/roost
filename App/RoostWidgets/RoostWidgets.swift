import SwiftUI
import WidgetKit

@main
struct RoostWidgets: WidgetBundle {
    var body: some Widget {
        SessionLiveActivity()
        ConnectWidget()
        ConnectControl()
    }
}

enum Palette {
    static let night = Color(red: 0.043, green: 0.047, blue: 0.188)
    static let deep = Color(red: 0.008, green: 0.012, blue: 0.039)
    static let ice = Color(red: 0.561, green: 0.922, blue: 1)
    static let indigo = Color(red: 0.361, green: 0.471, blue: 1)
    static let violet = Color(red: 0.494, green: 0.333, blue: 0.941)
    static let eye = Color(red: 1, green: 0.239, blue: 0.796)
}

struct PerchMark: View {
    var body: some View {
        Image(systemName: "macstudio.fill")
            .resizable()
            .scaledToFit()
            .padding(8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .foregroundStyle(
                LinearGradient(colors: [Palette.ice, Palette.indigo], startPoint: .top, endPoint: .bottom)
            )
            .background {
                Circle()
                    .inset(by: 1.25)
                    .trim(from: 0.08, to: 0.92)
                    .stroke(
                        AngularGradient(colors: [Palette.violet, Palette.ice, Palette.violet], center: .center),
                        style: StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    )
                    .rotationEffect(.degrees(90))
            }
            .accessibilityHidden(true)
    }
}
