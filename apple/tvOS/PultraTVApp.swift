import SwiftUI

@main
struct PultraTVApp: App {
    @StateObject private var session = PultraSession()

    var body: some Scene {
        WindowGroup {
            Group {
                if let api = session.api {
                    TVLibraryScreen(api: api)
                } else {
                    TVSignInScreen(session: session)
                }
            }
            .environmentObject(session)
            .preferredColorScheme(.dark)
        }
    }
}

struct TVBrand: View {
    var body: some View {
        HStack(spacing: 14) {
            ZStack {
                ForEach([48, 29, 10], id: \.self) { diameter in
                    Circle().stroke(Color(red: 1, green: 0.31, blue: 0.24), lineWidth: 4)
                        .frame(width: CGFloat(diameter), height: CGFloat(diameter))
                }
            }
            .accessibilityHidden(true)
            Text("Pultra").font(.title3.weight(.bold))
        }
    }
}

private struct TVSignInScreen: View {
    @ObservedObject var session: PultraSession
    @State private var address: String
    @State private var username = ""
    @State private var password = ""
    @State private var busy = false
    @State private var errorMessage: String?

    init(session: PultraSession) {
        self.session = session
        _address = State(initialValue: session.lastOrigin)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            TVBrand()
            Text("Вход в медиатеку").font(.largeTitle.bold())
            TextField("Адрес Pultra, например http://hermes.lan:3000", text: $address)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Логин Pultra", text: $username)
                .textContentType(.username)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("Пароль", text: $password)
                .textContentType(.password)
            if let message = errorMessage ?? session.notice {
                Text(message).font(.callout).foregroundStyle(.secondary)
            }
            Button(busy ? "Подключение…" : "Войти") {
                busy = true
                errorMessage = nil
                Task {
                    defer { busy = false }
                    do {
                        try await session.login(
                            address: address,
                            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
                            password: password
                        )
                        password = ""
                    } catch {
                        errorMessage = error.localizedDescription
                    }
                }
            }
            .disabled(busy || address.isEmpty || username.isEmpty || password.isEmpty)
        }
        .frame(maxWidth: 900)
        .padding(60)
        .disabled(busy)
    }
}
