import SwiftUI

private enum MediaHomeSection: String, CaseIterable {
    case library = "Библиотека"
    case discovery = "Дискавери"

    var identifier: String { self == .library ? "media.library" : "media.discovery" }
}

struct MobileMediaHome: View {
    let api: PultraAPI
    @StateObject private var discovery = DiscoveryStore()
    @State private var section: MediaHomeSection = .library
    @Environment(\.horizontalSizeClass) private var sizeClass
    @Environment(\.dynamicTypeSize) private var typeSize

    private var singleRow: Bool { sizeClass == .regular && !typeSize.isAccessibilitySize }

    var body: some View {
        VStack(spacing: 0) {
            if !singleRow {
                sectionTabs.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                Divider()
            }
            switch section {
            case .library: NativeMediaView(api: api)
            case .discovery: NativeDiscoveryView(api: api).environmentObject(discovery)
            }
        }
        .mobileDiscoveryDestinations(api: api, store: discovery)
        .navigationDestination(for: MediaCastMember.self) { member in
            MobilePersonScreen(api: api, member: member)
        }
        .background(MobileTheme.canvas)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { MobileBrand(section: "Медиа") }
            if singleRow {
                ToolbarItem(placement: .principal) { sectionTabs }
            }
            ToolbarItem(placement: .topBarTrailing) { MobileAccountButton() }
        }
    }

    private var sectionTabs: some View {
        HStack(spacing: 4) {
            ForEach(MediaHomeSection.allCases, id: \.self) { item in
                Button { section = item } label: {
                    Text(item.rawValue)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(section == item ? .primary : .secondary)
                        .padding(.horizontal, 10)
                        .frame(minHeight: 44)
                        .overlay(alignment: .bottom) {
                            if section == item {
                                Capsule().fill(MobileTheme.accent).frame(height: 2)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(section == item ? [.isSelected] : [])
                .accessibilityIdentifier(item.identifier)
            }
        }
    }
}
