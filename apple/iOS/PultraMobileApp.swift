import SwiftUI
import UIKit

@main
struct PultraMobileApp: App {
    @UIApplicationDelegateAdaptor(MobileAppDelegate.self) private var appDelegate
    @StateObject private var session = PultraSession()

    var body: some Scene {
        WindowGroup {
            MobileRoot()
                .environmentObject(session)
                .tint(MobileTheme.accent)
                .preferredColorScheme(.dark)
        }
    }
}

@MainActor
private final class MobileAppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        MobileOfflineStore.handleBackgroundEvents(identifier: identifier, completion: completionHandler)
    }
}

private struct MobileRoot: View {
    @EnvironmentObject private var session: PultraSession
    @AppStorage("pultra.nativeLoginInitialized") private var initialized = false
    @State private var checkingPreviousLogin = true

    var body: some View {
        Group {
            if let api = session.api {
                MobileHome(api: api).id(api.offlineAccountKey)
            } else if checkingPreviousLogin && !initialized && !session.lastOrigin.isEmpty {
                ProgressView("Открываем Pultra…")
            } else {
                MobileLogin()
            }
        }
        .task {
            defer { checkingPreviousLogin = false }
            if session.api == nil, !initialized, let origin = try? ServerAddress(session.lastOrigin) {
                initialized = await LegacyWebLogin(server: origin).restore(into: session)
            }
            if session.api != nil { initialized = true }
        }
        .onChange(of: session.api) { _, client in
            if client != nil { initialized = true }
        }
        .onReceive(NotificationCenter.default.publisher(for: .pultraLoginExpired)) { event in
            guard let api = event.object as? PultraAPI, api == session.api else { return }
            session.signOut(message: "Сеанс истёк. Войдите ещё раз.")
        }
    }
}

enum MobileTab: Hashable { case media, music }
enum MobileUtilityRoute: Hashable { case account, player }

@MainActor
final class MobileNavigation: ObservableObject {
    @Published var tab: MobileTab = .media
    @Published var mediaPath = NavigationPath() { didSet { didNavigate(.media, depth: mediaPath.count) } }
    @Published var musicPath = NavigationPath() { didSet { didNavigate(.music, depth: musicPath.count) } }
    @Published private var playerDepth: [MobileTab: Int] = [:]

    var showsPlayer: Bool { playerDepth[tab] != nil }

    func showPlayer() {
        guard !showsPlayer else { return }
        if tab == .media {
            mediaPath.append(MobileUtilityRoute.player)
            playerDepth[.media] = mediaPath.count
        } else {
            musicPath.append(MobileUtilityRoute.player)
            playerDepth[.music] = musicPath.count
        }
    }

    private func didNavigate(_ tab: MobileTab, depth: Int) {
        if let start = playerDepth[tab], depth < start { playerDepth.removeValue(forKey: tab) }
    }
}

private struct MobileHome: View {
    let api: PultraAPI
    @Environment(\.horizontalSizeClass) private var contentSizeClass
    @StateObject private var audio = NativeAudioPlayer()
    @StateObject private var navigation = MobileNavigation()
    @StateObject private var mediaLibrary = MobileLibraryState()

    @StateObject private var downloads: MobileOfflineStore

    init(api: PultraAPI) {
        self.api = api
        _downloads = StateObject(wrappedValue: MobileOfflineStore(api: api))
    }

    var body: some View {
        playerTabs
            .environmentObject(audio)
            .environmentObject(navigation)
            .environmentObject(downloads)
            .onDisappear { audio.stop() }
    }

    @ViewBuilder private var playerTabs: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.1, *) {
            tabs(legacyMini: false)
                .tabViewBottomAccessory(isEnabled: audio.currentTrack != nil && !navigation.showsPlayer) {
                    NativeMiniPlayer(openPlayer: navigation.showPlayer)
                }
        } else {
            tabs(legacyMini: true)
        }
        #else
        tabs(legacyMini: true)
        #endif
    }

    private func tabs(legacyMini: Bool) -> some View {
        TabView(selection: $navigation.tab) {
            NavigationStack(path: $navigation.mediaPath) {
                MobileMediaHome(api: api)
                    .mobileLibraryDetails(api: api)
                    .navigationDestination(for: MobileUtilityRoute.self, destination: utility)
            }
            .mobileVideoPresentation()
            .environmentObject(mediaLibrary)
            .safeAreaInset(edge: .bottom, spacing: 0) { if legacyMini { mini } }
            .environment(\.horizontalSizeClass, contentSizeClass)
            .tabItem { Label("Медиа", systemImage: "film.stack") }
            .tag(MobileTab.media)

            NavigationStack(path: $navigation.musicPath) {
                NativeMusicView(api: api)
                    .navigationDestination(for: MobileUtilityRoute.self, destination: utility)
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { if legacyMini { mini } }
            .environment(\.horizontalSizeClass, contentSizeClass)
            .tabItem { Label("Музыка", systemImage: "music.note") }
            .tag(MobileTab.music)
        }
        // iPadOS places a regular-width tab bar at the top. The two sections share
        // a bottom bar while their contents retain the actual window size class.
        .environment(\.horizontalSizeClass, .compact)
    }

    @ViewBuilder private var mini: some View {
        if audio.currentTrack != nil && !navigation.showsPlayer {
            NativeMiniPlayer(openPlayer: navigation.showPlayer)
        }
    }

    @ViewBuilder private func utility(_ route: MobileUtilityRoute) -> some View {
        switch route {
        case .account: MobileAccount(api: api)
        case .player: NativeNowPlayingView()
        }
    }
}

private struct MobileLogin: View {
    @EnvironmentObject private var session: PultraSession
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var failure: String?
    @FocusState private var focus: Field?
    private enum Field { case address, username, password }

    var body: some View {
        NavigationStack {
            Form {
                Section("Сервер") {
                    TextField("http://hermes.lan:3000", text: $address)
                        .keyboardType(.URL).textContentType(.URL)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .address).submitLabel(.next)
                        .onSubmit { focus = .username }
                        .accessibilityLabel("Адрес сервера Pultra")
                }
                Section("Учётная запись") {
                    TextField("Логин", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                        .focused($focus, equals: .username).submitLabel(.next)
                        .onSubmit { focus = .password }
                    SecureField("Пароль", text: $password)
                        .textContentType(.password)
                        .focused($focus, equals: .password).submitLabel(.go)
                        .onSubmit(signIn)
                }
                if let message = failure ?? session.notice {
                    Text(message).foregroundStyle(.red)
                }
                Section {
                    Button(action: signIn) {
                        HStack {
                            Spacer()
                            if busy { ProgressView() } else { Text("Войти").fontWeight(.semibold) }
                            Spacer()
                        }
                    }
                    .disabled(!canSubmit)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Вход в Pultra")
        }
        .onAppear { if address.isEmpty { address = session.lastOrigin } }
    }

    private var canSubmit: Bool {
        !busy && !address.isEmpty && !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !password.isEmpty
    }

    private func signIn() {
        guard canSubmit else { return }
        focus = nil
        busy = true
        failure = nil
        Task {
            defer { busy = false }
            do {
                try await session.login(address: address, username: username.trimmingCharacters(in: .whitespacesAndNewlines), password: password)
                password = ""
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct MobileIdentity: Decodable {
    let username: String
    let displayName: String?
}

struct MobileAccountButton: View {
    var body: some View {
        NavigationLink(value: MobileUtilityRoute.account) {
            Label("Учётная запись", systemImage: "person.crop.circle")
        }
        .accessibilityIdentifier("mobile.account")
    }
}

private struct MobileAccount: View {
    let api: PultraAPI
    @EnvironmentObject private var session: PultraSession
    @State private var user: MobileIdentity?

    var body: some View {
        List {
            if let user {
                Section {
                    Label(user.displayName ?? user.username, systemImage: "person.circle.fill")
                        .font(.headline)
                    if let name = user.displayName, name != user.username {
                        LabeledContent("Логин", value: user.username)
                    }
                }
            }
            Section { LabeledContent("Сервер", value: api.server.url.absoluteString) }
            Button("Выйти из Pultra", role: .destructive) { session.signOut() }
            if let notice = session.notice { Text(notice).foregroundStyle(.secondary) }
        }
        .navigationTitle("Учётная запись")
        .navigationBarTitleDisplayMode(.inline)
        .task { user = try? await api.get("api/auth/me") }
    }
}
