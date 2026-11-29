import SwiftUI
import ReaderCore

struct MigrationHubView: View {
    @EnvironmentObject private var online: OnlineModel
    @EnvironmentObject private var model: AppModel
    @State private var selectedSeriesIDs = Set<String>()
    @State private var targetSeriesForSingle: SavedSeries?
    @State private var queueForMigration: [SavedSeries] = []
    @State private var showingBatch = false

    private var libraryItems: [SavedSeries] {
        online.state.series.filter(\.inLibrary)
    }

    private var groupedBySource: [(sourceID: String, title: String, items: [SavedSeries])] {
        let grouped = Dictionary(grouping: libraryItems, by: { $0.series.sourceID })
        return grouped.keys.sorted().map { sid in
            (sourceID: sid, title: sourceName(for: sid), items: grouped[sid] ?? [])
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            if libraryItems.isEmpty {
                ShelfEmptyState(
                    title: L10n.string("Source migration"),
                    message: L10n.string("Save online titles in your library to migrate chapters and reading progress between sources.")
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(groupedBySource, id: \.sourceID) { group in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(group.title)
                                        .shelfFont(.headline)
                                    Spacer()
                                    Button(L10n.string("Select all")) {
                                        for item in group.items { selectedSeriesIDs.insert(item.id) }
                                    }
                                    .shelfFont(.caption)
                                }
                                .padding(.horizontal, 18)
                                .padding(.top, 8)

                                ForEach(group.items) { saved in
                                    HStack(spacing: 12) {
                                        Button {
                                            if !selectedSeriesIDs.insert(saved.id).inserted {
                                                selectedSeriesIDs.remove(saved.id)
                                            }
                                        } label: {
                                            Image(systemName: selectedSeriesIDs.contains(saved.id) ? "checkmark.circle.fill" : "circle")
                                                .foregroundStyle(selectedSeriesIDs.contains(saved.id) ? ShelfStyle.accent : ShelfStyle.secondary)
                                                .frame(width: 28, height: 28)
                                        }
                                        .buttonStyle(.plain)

                                        RemoteCover(url: saved.series.coverURL)
                                            .frame(width: 44, height: 60)
                                            .clipShape(RoundedRectangle(cornerRadius: 6))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(saved.series.title).shelfFont(.body).lineLimit(1)
                                            Text(L10n.format("%@ chapters", String(saved.chapters.count)))
                                                .shelfFont(.caption)
                                                .foregroundStyle(ShelfStyle.secondary)
                                        }
                                        Spacer()
                                        Button(L10n.string("Migrate")) {
                                            targetSeriesForSingle = saved
                                        }
                                        .shelfFont(.caption)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(ShelfStyle.accent.opacity(0.15), in: Capsule())
                                    }
                                    .padding(.horizontal, 18)
                                    .padding(.vertical, 4)
                                }
                            }
                        }
                    }
                    .padding(.bottom, 18)
                }

                if !selectedSeriesIDs.isEmpty {
                    HStack {
                        Text(L10n.format("%@ selected", String(selectedSeriesIDs.count)))
                            .shelfFont(.subheadline)
                        Spacer()
                        Button(L10n.string("Migrate selected")) {
                            queueForMigration = libraryItems.filter { selectedSeriesIDs.contains($0.id) }
                            showingBatch = true
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(ShelfStyle.accent)
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(ShelfStyle.card)
                }
            }
        }
        .accessibilityIdentifier("browse.migrate")
        .sheet(item: $targetSeriesForSingle) { item in
            MigrationWorkflowSheet(items: [item]) {
                selectedSeriesIDs.remove(item.id)
            }
        }
        .sheet(isPresented: $showingBatch) {
            MigrationWorkflowSheet(items: queueForMigration) {
                selectedSeriesIDs.removeAll()
            }
        }
    }

    private func sourceName(for sourceID: String) -> String {
        if sourceID == "mangadex" { return "MangaDex" }
        for repo in model.state.repositories {
            for ext in repo.index.extensions {
                if let s = ext.sources.first(where: { $0.id == sourceID }) { return s.name }
            }
        }
        return sourceID
    }
}

private struct MigrationWorkflowSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var online: OnlineModel
    @EnvironmentObject private var model: AppModel
    @AppStorage("source.language") private var language = "ar"

    let items: [SavedSeries]
    let onCompleted: () -> Void

    @State private var currentIndex = 0
    @State private var targetSourceID = "mangadex"
    @State private var searchQuery = ""
    @State private var candidates: [MangaSeries] = []
    @State private var preview: SourceMigrationPreview?
    @State private var options = SourceMigrationOptions()
    @State private var searching = false
    @State private var loadingPreview = false
    @State private var migrating = false
    @State private var error: String?

    private var activeSource: SavedSeries? {
        items.indices.contains(currentIndex) ? items[currentIndex] : nil
    }

    private var availableTargets: [(id: String, name: String, language: String)] {
        let dex = [("mangadex", "MangaDex", language)]
        let ext = BrowseSource.available(in: model).map { ($0.id, $0.name, $0.language) }
        return dex + ext
    }

    var body: some View {
        NavigationStack {
            TachiSettingsPage(title: L10n.string("Source migration")) {
                if let current = activeSource {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(current.series.title).shelfFont(.headline)
                        Text(L10n.format("Title %@ of %@", String(currentIndex + 1), String(items.count)))
                            .shelfFont(.caption)
                            .foregroundStyle(ShelfStyle.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 18)

                    TachiChoiceRow(
                        title: L10n.string("Target source"),
                        symbol: "safari",
                        selection: $targetSourceID,
                        choices: availableTargets.map { ($0.id, $0.name) }
                    )

                    HStack(spacing: 8) {
                        TextField(L10n.string("Search target title"), text: $searchQuery)
                            .textFieldStyle(.roundedBorder)
                        Button(L10n.string("Search")) {
                            Task { await searchTargets() }
                        }
                        .disabled(searching)
                    }
                    .padding(.horizontal, 18)

                    TachiToggleRow(
                        title: L10n.string("Keep original in library"),
                        symbol: "square.on.square",
                        isOn: $options.keepOriginalInLibrary
                    )
                    TachiToggleRow(
                        title: L10n.string("Copy reading progress and bookmarks"),
                        symbol: "bookmark.fill",
                        isOn: $options.copyReadProgress
                    )

                    if searching || loadingPreview {
                        ProgressView().padding(18)
                    }
                    if let error {
                        Text(error).shelfFont(.caption).foregroundStyle(ShelfStyle.secondary).padding(.horizontal, 18)
                    }

                    if let preview {
                        TachiSectionTitle(L10n.string("Migration preview"))
                        VStack(alignment: .leading, spacing: 6) {
                            Text(preview.targetSeries.title).shelfFont(.headline)
                            Text(L10n.format("Matched %@ chapters (preserved %@ read).", String(preview.matchedChapters.count), String(preview.preservedReadCount)))
                                .shelfFont(.subheadline)
                            if !preview.unmatchedSourceChapters.isEmpty {
                                Text(L10n.format("%@ source chapters could not be matched.", String(preview.unmatchedSourceChapters.count)))
                                    .shelfFont(.caption)
                                    .foregroundStyle(ShelfStyle.secondary)
                            }
                            Button {
                                Task { await apply(preview: preview) }
                            } label: {
                                Text(L10n.string("Confirm migration"))
                            }
                            .buttonStyle(ShelfPrimaryButtonStyle())
                            .disabled(migrating)
                            .padding(.top, 8)
                        }
                        .padding(.horizontal, 18)
                    }

                    if !candidates.isEmpty {
                        TachiSectionTitle(L10n.string("Matching titles"))
                        ForEach(candidates) { candidate in
                            Button {
                                Task { await loadPreview(for: current, target: candidate) }
                            } label: {
                                HStack(spacing: 12) {
                                    RemoteCover(url: candidate.coverURL)
                                        .frame(width: 44, height: 60)
                                        .clipShape(RoundedRectangle(cornerRadius: 6))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.title).shelfFont(.body).foregroundStyle(ShelfStyle.text).lineLimit(2)
                                        Text(candidate.status).shelfFont(.caption).foregroundStyle(ShelfStyle.secondary)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 18)
                                .padding(.vertical, 6)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.string("Close")) { dismiss() }
                }
            }
            .task(id: currentIndex) {
                if let current = activeSource {
                    searchQuery = current.series.title
                    candidates = []
                    preview = nil
                    if let firstNonSame = availableTargets.first(where: { $0.id != current.series.sourceID }) {
                        targetSourceID = firstNonSame.id
                    }
                    await searchTargets()
                }
            }
        }
        .tachiSheet()
    }

    @MainActor private func searchTargets() async {
        searching = true; error = nil; preview = nil
        defer { searching = false }
        do {
            if targetSourceID == "mangadex" {
                let res = try await online.source.search(query: searchQuery, page: 0, language: language, latest: false)
                candidates = res.items
            } else {
                let lang = availableTargets.first(where: { $0.id == targetSourceID })?.language ?? ""
                let res = try await SourceEngineCoordinator.shared.search(
                    sourceId: targetSourceID,
                    query: searchQuery,
                    page: 1,
                    latest: false,
                    filters: nil
                )
                candidates = res.mangas.map { $0.librarySeries(sourceID: targetSourceID, sourceLanguage: lang) }
            }
        } catch is CancellationError {
        } catch {
            self.error = AppError.describe(error)
        }
    }

    @MainActor private func loadPreview(for current: SavedSeries, target: MangaSeries) async {
        loadingPreview = true; error = nil
        defer { loadingPreview = false }
        do {
            let chapters: [MangaChapter]
            if target.sourceID == "mangadex" {
                chapters = try await online.source.chapters(seriesID: target.id, language: language)
            } else {
                let mangaURL = try target.requireSourceURL()
                let update = try await SourceEngineCoordinator.shared.fetchUpdate(
                    sourceId: target.sourceID,
                    mangaURL: mangaURL,
                    sourceMetadataJSON: target.sourceMetadataJSON
                )
                chapters = update.chapters.map {
                    $0.libraryChapter(seriesID: target.id, language: target.sourceLanguage ?? language)
                }
            }
            preview = SourceMigrationEngine.computePreview(
                sourceSeries: current,
                targetSeries: target,
                targetChapters: chapters
            )
        } catch is CancellationError {
        } catch {
            self.error = AppError.describe(error)
        }
    }

    @MainActor private func apply(preview: SourceMigrationPreview) async {
        migrating = true; error = nil
        defer { migrating = false }
        await online.mutate { store in
            try await store.migrateSeries(preview: preview, options: options)
        }
        StatusBannerCenter.shared.post(
            state: .success,
            title: L10n.string("Title migrated"),
            message: preview.targetSeries.title
        )
        if currentIndex + 1 < items.count {
            currentIndex += 1
        } else {
            onCompleted()
            dismiss()
        }
    }
}
