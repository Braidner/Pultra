import SwiftUI
import WebKit

@main
struct PultraMobileApp: App {
    var body: some Scene {
        WindowGroup { MobileRoot() }
    }
}

private struct MobileRoot: View {
    @AppStorage("pultra.server") private var savedAddress = ""

    var body: some View {
        if let server = try? ServerAddress(savedAddress) {
            Dashboard(server: server) { savedAddress = $0.url.absoluteString }
                .id(server.url)
        } else {
            ServerForm(initialAddress: savedAddress) { savedAddress = $0.url.absoluteString }
        }
    }
}

private struct ServerForm: View {
    @State private var address: String
    @State private var problem: String?
    var cancel: (() -> Void)?
    let connect: (ServerAddress) -> Void

    init(initialAddress: String, cancel: (() -> Void)? = nil, connect: @escaping (ServerAddress) -> Void) {
        _address = State(initialValue: initialAddress)
        self.cancel = cancel
        self.connect = connect
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("http://192.168.88.17:3000", text: $address)
                        .accessibilityLabel("Адрес сервера Pultra")
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit(submit)
                        .onChange(of: address) { problem = nil }
                } header: {
                    Text("Адрес сервера")
                } footer: {
                    Text(problem ?? "Введите адрес, по которому открываете Pultra в браузере.")
                        .foregroundStyle(problem == nil ? Color.secondary : Color.red)
                }
                Button("Подключиться", action: submit)
                    .disabled(address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .navigationTitle("Сервер Pultra")
            .toolbar {
                if let cancel {
                    ToolbarItem(placement: .cancellationAction) { Button("Отмена", action: cancel) }
                }
            }
        }
    }

    private func submit() {
        do {
            connect(try ServerAddress(address))
        } catch {
            problem = error.localizedDescription
        }
    }
}

private struct Dashboard: View {
    @StateObject private var browser: DashboardBrowser
    @State private var changingServer = false
    let connect: (ServerAddress) -> Void

    init(server: ServerAddress, connect: @escaping (ServerAddress) -> Void) {
        _browser = StateObject(wrappedValue: DashboardBrowser(server: server))
        self.connect = connect
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                DashboardWebView(browser: browser)
                if let failure = browser.failure {
                    ContentUnavailableView {
                        Label("Не удалось открыть Pultra", systemImage: "network.slash")
                    } description: {
                        Text(failure)
                    } actions: {
                        Button("Повторить") { browser.retry() }
                            .buttonStyle(.borderedProminent)
                    }
                    .background(Color(uiColor: .systemBackground))
                } else if browser.opening {
                    ProgressView("Подключаемся…")
                        .padding()
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
                }
            }
            Divider()
            HStack {
                Button { browser.webView.goBack() } label: {
                    Label("Назад", systemImage: "chevron.backward").labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .disabled(!browser.canGoBack)
                Spacer()
                Button { changingServer = true } label: {
                    Label(browser.server.url.host() ?? "Сервер", systemImage: "server.rack")
                        .lineLimit(1)
                }
                .accessibilityLabel("Изменить сервер Pultra")
                .accessibilityValue(browser.server.url.host() ?? "")
                .frame(minHeight: 44)
                Spacer()
                Button { browser.retry() } label: {
                    Label("Обновить", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
            .padding(.horizontal, 8)
            .background(.bar)
        }
        .sheet(isPresented: $changingServer) {
            ServerForm(initialAddress: browser.server.url.absoluteString, cancel: { changingServer = false }) { server in
                changingServer = false
                connect(server)
            }
        }
        .alert(item: $browser.notice) { notice in
            Alert(title: Text(notice.title), message: Text(notice.message), dismissButton: .default(Text("OK")))
        }
    }
}

private struct DashboardWebView: UIViewRepresentable {
    let browser: DashboardBrowser

    func makeCoordinator() -> DashboardBrowser { browser }

    func makeUIView(context: Context) -> WKWebView {
        browser.webView.load(URLRequest(url: browser.server.url))
        return browser.webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {}

    static func dismantleUIView(_ webView: WKWebView, coordinator: DashboardBrowser) {
        coordinator.disconnect()
    }
}
