import SwiftUI

/// Settings: the home server's address and sign-in.
struct ServerSettingsView: View {
    @Environment(ServerSession.self) private var server
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var status: String?
    @State private var isWorking = false

    var body: some View {
        Form {
            if server.isSignedIn {
                Section {
                    LabeledContent("Server", value: server.serverURL?.absoluteString ?? "")
                    LabeledContent("Signed in as", value: server.username ?? "")
                    LabeledContent("Books", value: "\(server.books.count)")
                    Button("Sign Out", role: .destructive) {
                        Task { await server.signOut() }
                    }
                    .accessibilityIdentifier("server-sign-out")
                }
            } else {
                Section {
                    TextField("Address, like 192.168.1.57:7080", text: $address)
                        .textContentType(.URL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server-address")
                    TextField("Username", text: $username)
                        .textContentType(.username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("server-username")
                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .accessibilityIdentifier("server-password")
                } footer: {
                    Text("Your password is sent once to get a session; only the session is kept, in the Keychain.")
                }

                Section {
                    Button("Sign In") { Task { await signIn() } }
                        .disabled(isWorking || address.isEmpty || username.isEmpty || password.isEmpty)
                        .accessibilityIdentifier("server-sign-in")
                    Button("Test Connection") { Task { await test() } }
                        .disabled(isWorking || address.isEmpty)
                }
            }

            if let status {
                Section {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .accessibilityIdentifier("server-status")
                }
            }
        }
        .navigationTitle("Home Library")
        .onAppear { if address.isEmpty { address = server.lastServerAddress } }
    }

    private func test() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let health = try await server.checkServer(address: address)
            status = "Connected. Server version \(health.version)."
        } catch {
            status = error.localizedDescription
        }
    }

    private func signIn() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await server.signIn(address: address, username: username, password: password)
            password = ""
            status = nil
        } catch {
            status = error.localizedDescription
        }
    }
}

/// "Home library": the server's books. Tapping one downloads it if needed and opens the reader.
struct ServerBooksSection: View {
    enum Layout { case grid, rail }

    let layout: Layout
    @Environment(ServerSession.self) private var server
    @Environment(ReaderSettings.self) private var settings
    @State private var openDocument: ReaderDocument?
    @State private var openError: String?

    var body: some View {
        if server.isSignedIn {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Home library")
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                    Spacer()
                    if server.isLoading {
                        ProgressView()
                    } else {
                        Button {
                            Task { await server.refresh() }
                        } label: {
                            Label("Refresh", systemImage: "arrow.clockwise")
                        }
                        .labelStyle(.iconOnly)
                    }
                }

                if let error = openError ?? server.loadError {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }

                if server.books.isEmpty, !server.isLoading {
                    Text("No books on the server yet.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else if layout == .grid {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 210), spacing: 24, alignment: .top)],
                              alignment: .leading, spacing: 28) {
                        tiles
                    }
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) {
                            tiles.frame(width: 120)
                        }
                        .padding(.horizontal, 1)
                    }
                }
            }
            .task {
                if server.books.isEmpty { await server.refresh() }
                await server.pushPendingPositions()
            }
            .fullScreenCover(item: $openDocument) { document in
                ReaderView(document: document, settings: settings)
                    .onDisappear { Task { await server.refresh() } }
            }
        }
    }

    private var tiles: some View {
        ForEach(server.books) { remote in
            Button {
                Task { await open(remote) }
            } label: {
                ServerBookTile(remote: remote, isDownloaded: server.isDownloaded(remote),
                               isDownloading: server.downloading.contains(remote.serverID),
                               format: server.format(of: remote))
            }
            .buttonStyle(.plain)
            .hoverEffect(.lift)
            .disabled(server.downloading.contains(remote.serverID))
            .contextMenu {
                if server.isDownloaded(remote) {
                    Button(role: .destructive) {
                        server.removeDownload(remote)
                    } label: {
                        Label("Remove Download", systemImage: "trash")
                    }
                }
            }
            .accessibilityIdentifier("server-book-\(remote.serverID)")
        }
    }

    private func open(_ remote: RemoteBook) async {
        do {
            openError = nil
            openDocument = try await server.prepareToRead(remote)
        } catch {
            openError = error.localizedDescription
        }
    }
}

private struct ServerBookTile: View {
    let remote: RemoteBook
    let isDownloaded: Bool
    let isDownloading: Bool
    let format: ReadableBook.Format

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CoverImageContent(url: remote.book.coverURL, pixels: 480)
                .equatable()
                .aspectRatio(2 / 3, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .shadow(color: .black.opacity(0.12), radius: 8, y: 4)
                .overlay {
                    if isDownloading {
                        RoundedRectangle(cornerRadius: 10).fill(.black.opacity(0.35))
                        ProgressView().tint(.white)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    HStack(spacing: 4) {
                        if !isDownloaded { Image(systemName: "icloud.and.arrow.down") }
                        Text(format.rawValue.uppercased())
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(6)
                }

            Text(remote.book.title)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            if !remote.book.authorLine.isEmpty {
                Text(remote.book.authorLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let progress = remote.progress {
                if progress.completed {
                    Text("Finished")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color.bookflowGreen)
                } else if progress.totalProgression > 0 {
                    ProgressView(value: progress.totalProgression)
                        .tint(Color.bookflowGreen)
                }
            }
        }
        .contentShape(Rectangle())
    }
}
