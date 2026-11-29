import SwiftUI
import UIKit
import ReaderCore

@MainActor final class RemoteServerModel: ObservableObject {
    static let shared = RemoteServerModel()

    @Published private(set) var servers: [SavedRemoteServer] = []
    @Published private(set) var ready = false
    @Published var errorMessage: String?

    private var store: RemoteServerStore?
    private let client = RemoteServerClient()

    private init() {}

    func start() async {
        guard store == nil else { return }
        do {
            let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            let root = support.appendingPathComponent("MangaShelf", isDirectory: true)
            let opened = try RemoteServerStore(root: root)
            store = opened
            servers = await opened.list()
            ready = true
        } catch {
            errorMessage = AppError.describe(error)
        }
    }

    func save(_ server: SavedRemoteServer, secret: String) async throws {
        await start()
        guard let store else { throw ReaderFailure(L10n.string("The library is not ready.")) }
        try await store.save(server, credentials: RemoteServerCredentials(apiKeyOrPassword: secret))
        servers = await store.list()
    }

    func remove(id: UUID) async throws {
        guard let store else { return }
        try await store.remove(id: id)
        servers = await store.list()
    }

    func credentials(for id: UUID) async -> RemoteServerCredentials {
        await start()
        guard let store else { return RemoteServerCredentials() }
        return await store.credentials(for: id)
    }

    func testConnection(server: SavedRemoteServer, secret: String) async throws {
        try await client.testConnection(server: server, credentials: RemoteServerCredentials(apiKeyOrPassword: secret))
    }

    func listSeries(server: SavedRemoteServer, query: String, page: Int) async throws -> [RemoteServerManga] {
        let creds = await credentials(for: server.id)
        return try await client.listSeries(server: server, credentials: creds, query: query, page: page)
    }

    func listChapters(server: SavedRemoteServer, seriesID: String) async throws -> [RemoteServerChapter] {
        let creds = await credentials(for: server.id)
        return try await client.listChapters(server: server, credentials: creds, seriesID: seriesID)
    }

    func listPages(server: SavedRemoteServer, chapter: RemoteServerChapter) async throws -> [RemoteServerPage] {
        let creds = await credentials(for: server.id)
        return try await client.listPages(server: server, credentials: creds, chapter: chapter)
    }

    func authHeaders(server: SavedRemoteServer) async throws -> [String: String] {
        let creds = await credentials(for: server.id)
        return try await client.authHeaders(server: server, credentials: creds)
    }

    func fetchPageData(server: SavedRemoteServer, url: String) async throws -> Data {
        let creds = await credentials(for: server.id)
        return try await client.fetchImage(server: server, credentials: creds, pageURL: url)
    }
}

struct RemoteServersHubView: View {
    @ObservedObject private var model = RemoteServerModel.shared
    @State private var addingServer = false
    @State private var editingServer: SavedRemoteServer?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                if model.servers.isEmpty {
                    ShelfEmptyState(
                        title: L10n.string("Self-hosted servers"),
                        message: L10n.string("Connect Komga, Kavita, or Suwayomi libraries on your local network or private domain.")
                    )
                    Button(L10n.string("Add server")) { addingServer = true }
                        .buttonStyle(ShelfPrimaryButtonStyle())
                        .padding(.horizontal, 18)
                        .accessibilityIdentifier("servers.add")
                } else {
                    ForEach(model.servers) { server in
                        HStack(spacing: 12) {
                            NavigationLink {
                                RemoteServerCatalogView(server: server)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: "server.rack")
                                        .font(.system(size: 22))
                                        .foregroundStyle(ShelfStyle.accent)
                                        .frame(width: 40, height: 40)
                                        .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: 8))
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(server.name).shelfFont(.body).foregroundStyle(ShelfStyle.text)
                                        Text("\(server.kind.displayName) · \(server.baseURL)")
                                            .shelfFont(.caption)
                                            .foregroundStyle(ShelfStyle.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                }
                                .padding(.vertical, 8)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button { editingServer = server } label: {
                                ShelfIcon(symbol: "slider.horizontal.3")
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(L10n.string("Edit server"))
                        }
                        .padding(.horizontal, 18)
                        TachiDivider().padding(.horizontal, 18)
                    }
                    Button(L10n.string("Add server")) { addingServer = true }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .overlay(Capsule().stroke(ShelfStyle.border, lineWidth: 1))
                        .padding(.horizontal, 18)
                        .padding(.top, 8)
                }
            }
            .padding(.vertical, 16)
        }
        .tachiPage(L10n.string("Remote servers"), backIdentifier: "servers.back")
        .task { await model.start() }
        .sheet(isPresented: $addingServer) {
            RemoteServerEditorSheet(existing: nil)
        }
        .sheet(item: $editingServer) { server in
            RemoteServerEditorSheet(existing: server)
        }
    }
}

private struct RemoteServerEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model = RemoteServerModel.shared
    let existing: SavedRemoteServer?

    @State private var kind: RemoteServerKind
    @State private var name: String
    @State private var baseURL: String
    @State private var username: String
    @State private var secret = ""
    @State private var testing = false
    @State private var saving = false
    @State private var statusMessage: String?
    @State private var testSucceeded = false

    init(existing: SavedRemoteServer?) {
        self.existing = existing
        _kind = State(initialValue: existing?.kind ?? .komga)
        _name = State(initialValue: existing?.name ?? "")
        _baseURL = State(initialValue: existing?.baseURL ?? "http://")
        _username = State(initialValue: existing?.username ?? "")
    }

    var body: some View {
        NavigationStack {
            TachiSettingsPage(title: existing == nil ? L10n.string("Add server") : L10n.string("Edit server")) {
                TachiChoiceRow(
                    title: L10n.string("Server type"),
                    symbol: "server.rack",
                    selection: $kind,
                    choices: RemoteServerKind.allCases.map { ($0, $0.displayName) }
                )
                VStack(spacing: 12) {
                    TextField(L10n.string("Display name"), text: $name)
                        .textFieldStyle(.roundedBorder)
                    TextField("http://192.168.1.10:25600", text: $baseURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .textFieldStyle(.roundedBorder)
                    TextField(L10n.string("Username (optional)"), text: $username)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                    SecureField(L10n.string("API key or password"), text: $secret)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                }
                .padding(.horizontal, 18)

                if let statusMessage {
                    Text(statusMessage)
                        .shelfFont(.subheadline)
                        .foregroundStyle(testSucceeded ? DesignTokens.StatusPalette.success : ShelfStyle.secondary)
                        .padding(.horizontal, 18)
                }

                VStack(spacing: 10) {
                    Button {
                        Task { await test() }
                    } label: {
                        if testing {
                            ProgressView()
                        } else {
                            Text(L10n.string("Test connection"))
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .overlay(Capsule().stroke(ShelfStyle.border, lineWidth: 1))
                    .disabled(testing || saving)

                    Button(L10n.string("Save")) {
                        Task { await save() }
                    }
                    .buttonStyle(ShelfPrimaryButtonStyle())
                    .disabled(testing || saving)

                    if let existing {
                        Button(L10n.string("Delete server"), role: .destructive) {
                            Task {
                                try? await model.remove(id: existing.id)
                                dismiss()
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                    }
                }
                .padding(18)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("Cancel")) { dismiss() }
                }
            }
            .task {
                if let existing {
                    secret = await model.credentials(for: existing.id).apiKeyOrPassword
                }
            }
        }
        .tachiSheet()
    }

    private func buildServer() -> SavedRemoteServer {
        SavedRemoteServer(
            id: existing?.id ?? UUID(),
            kind: kind,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines),
            baseURL: baseURL,
            username: username.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    @MainActor private func test() async {
        testing = true; statusMessage = nil; testSucceeded = false
        defer { testing = false }
        do {
            try await model.testConnection(server: buildServer(), secret: secret)
            testSucceeded = true
            statusMessage = L10n.string("Connected to server successfully.")
        } catch {
            testSucceeded = false
            statusMessage = AppError.describe(error)
        }
    }

    @MainActor private func save() async {
        saving = true; statusMessage = nil
        defer { saving = false }
        do {
            try await model.save(buildServer(), secret: secret)
            StatusBannerCenter.shared.post(state: .success, title: L10n.string("Server saved"))
            dismiss()
        } catch {
            statusMessage = AppError.describe(error)
        }
    }
}

struct RemoteServerCatalogView: View {
    let server: SavedRemoteServer
    @ObservedObject private var model = RemoteServerModel.shared
    @State private var query = ""
    @State private var items: [RemoteServerManga] = []
    @State private var headers: [String: String] = [:]
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                ShelfSearchField(text: $query, prompt: L10n.string("Search library"))
                    .padding(.horizontal, 8)
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: ShelfStyle.gridSpacing) {
                    ForEach(items) { item in
                        NavigationLink {
                            RemoteServerSeriesDetailView(server: server, manga: item)
                        } label: {
                            RemoteServerCoverCard(manga: item, headers: headers)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, ShelfStyle.pageInset)

                if loading { ProgressView().padding() }
                if let error {
                    Text(error).foregroundStyle(.secondary).padding()
                    Button(L10n.string("Retry")) { Task { await load() } }
                }
            }
            .padding(.vertical, 8)
        }
        .tachiPage(server.name, backIdentifier: "servers.catalog.back")
        .task(id: query) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            await load()
        }
    }

    @MainActor private func load() async {
        loading = true; error = nil
        defer { loading = false }
        do {
            headers = try await model.authHeaders(server: server)
            items = try await model.listSeries(server: server, query: query, page: 0)
        } catch is CancellationError {
        } catch {
            self.error = AppError.describe(error)
        }
    }
}

private struct RemoteServerCoverCard: View {
    let manga: RemoteServerManga
    let headers: [String: String]
    @State private var cover: UIImage?

    var body: some View {
        Rectangle()
            .fill(ShelfStyle.card)
            .overlay {
                if let cover {
                    Image(uiImage: cover).resizable().scaledToFill()
                } else {
                    Image(systemName: "book.closed").foregroundStyle(ShelfStyle.secondary)
                }
            }
            .aspectRatio(ShelfStyle.coverRatio, contentMode: .fit)
            .clipped()
            .modifier(ShelfCoverLabel(title: manga.title, badge: nil))
            .task(id: manga.coverURL ?? manga.id) {
                guard let url = manga.coverURL else { return }
                cover = try? await ImagePipeline.shared.image(url: url, maxPixelDimension: 480, headers: headers)
            }
    }
}

private struct RemoteServerSeriesDetailView: View {
    let server: SavedRemoteServer
    let manga: RemoteServerManga
    @ObservedObject private var model = RemoteServerModel.shared
    @State private var chapters: [RemoteServerChapter] = []
    @State private var headers: [String: String] = [:]
    @State private var reading: RemoteServerChapter?
    @State private var loading = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(manga.title).shelfFont(.title2).padding(.horizontal, 16)
                if !manga.synopsis.isEmpty {
                    Text(manga.synopsis).shelfFont(.subheadline).foregroundStyle(ShelfStyle.secondary).padding(.horizontal, 16)
                }
                if loading { ProgressView().padding(16) }
                if let error {
                    Text(error).foregroundStyle(.secondary).padding(.horizontal, 16)
                }
                ForEach(chapters) { chapter in
                    Button {
                        reading = chapter
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(chapter.title).shelfFont(.body).foregroundStyle(ShelfStyle.text)
                                if let num = chapter.number {
                                    Text(L10n.format("Chapter %@", num)).shelfFont(.caption).foregroundStyle(ShelfStyle.secondary)
                                }
                            }
                            Spacer()
                            Image(systemName: "chevron.forward").foregroundStyle(ShelfStyle.secondary)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    TachiDivider().padding(.horizontal, 16)
                }
            }
            .padding(.vertical, 14)
        }
        .tachiPage(server.name, backIdentifier: "servers.detail.back")
        .task {
            loading = true; error = nil
            defer { loading = false }
            do {
                headers = try await model.authHeaders(server: server)
                chapters = try await model.listChapters(server: server, seriesID: manga.id)
            } catch {
                self.error = AppError.describe(error)
            }
        }
        .fullScreenCover(item: $reading) { ch in
            RemoteServerReaderView(server: server, mangaTitle: manga.title, chapter: ch)
        }
    }
}

private struct RemoteServerReaderView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var local: AppModel
    @ObservedObject private var model = RemoteServerModel.shared
    let server: SavedRemoteServer
    let mangaTitle: String
    let chapter: RemoteServerChapter

    @State private var pages: [RemoteServerPage] = []
    @State private var page = 0
    @State private var jumpID = 0
    @State private var controls = true
    @State private var failure: String?

    private var settings: ReaderSettings { local.state.settings }

    var body: some View {
        ZStack {
            Color(settings.background.uiColor).ignoresSafeArea()
            if let failure {
                ContentUnavailableView(L10n.string("Could not open the chapter"), systemImage: "wifi.exclamationmark", description: Text(failure))
                    .foregroundStyle(.white)
                    .onTapGesture { controls.toggle() }
            } else if !pages.isEmpty {
                ReaderCanvas(
                    contentID: chapter.id,
                    pageCount: pages.count,
                    page: page,
                    initialOffset: 0,
                    jumpID: jumpID,
                    settings: settings,
                    autoScrolling: false,
                    suspended: false,
                    load: { index in
                        guard pages.indices.contains(index) else {
                            throw ReaderFailure(L10n.string("The page does not exist."))
                        }
                        let data = try await model.fetchPageData(server: server, url: pages[index].url)
                        return try ImagePipeline.downsample(data: data, maxPixelDimension: 2048)
                    },
                    onPosition: { pos in page = pos.page },
                    onNavigate: jump,
                    onControls: { controls.toggle() },
                    onTouch: {},
                    onPreview: { _ in }
                )
                .ignoresSafeArea()
            } else {
                ProgressView(L10n.string("Loading chapter pages…")).tint(ShelfStyle.accent)
            }

            if controls {
                ReaderChrome(
                    title: mangaTitle,
                    subtitle: chapter.title,
                    page: page,
                    pageCount: pages.count,
                    direction: settings.direction,
                    onClose: { dismiss() },
                    onJump: jump
                ) {
                    EmptyView()
                }
            }
        }
        .preferredColorScheme(.dark)
        .task {
            do {
                pages = try await model.listPages(server: server, chapter: chapter)
            } catch {
                failure = AppError.describe(error)
            }
        }
    }

    private func jump(_ index: Int) {
        guard !pages.isEmpty else { return }
        page = max(0, min(pages.count - 1, index))
        jumpID += 1
    }
}
