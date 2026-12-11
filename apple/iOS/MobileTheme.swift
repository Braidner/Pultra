import SwiftUI

enum MobileTheme {
    static let accent = Color(red: 1, green: 0.32, blue: 0.26)
    static let canvas = Color(red: 0.035, green: 0.035, blue: 0.052)

    static func display(_ size: CGFloat, relativeTo style: Font.TextStyle = .largeTitle) -> Font {
        .custom("Oswald-Regular_Bold", size: size, relativeTo: style)
    }
}

struct MobileBrand: View {
    let section: String
    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                ForEach([21, 13, 5], id: \.self) { diameter in
                    Circle().stroke(MobileTheme.accent, lineWidth: 1.7)
                        .frame(width: CGFloat(diameter), height: CGFloat(diameter))
                }
            }
            Text("Pultra").font(.custom("Syne-ExtraBold", size: 19, relativeTo: .headline)).tracking(-0.9)
            Text("/ " + section).font(.caption.weight(.medium)).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Pultra, " + section)
    }
}
