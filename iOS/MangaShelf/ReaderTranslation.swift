import SwiftUI
import UIKit
import Vision
import NaturalLanguage
import CryptoKit
import ReaderCore
#if canImport(Translation)
import Translation
#endif

@MainActor final class ReaderTranslationCoordinator: ObservableObject {
    @Published private(set) var activePage: Int?
    @Published private(set) var currentResult: PageTranslationResult?
    @Published private(set) var busy = false
    @Published private(set) var batchProgress: (completed: Int, total: Int)?
    @Published var showOverlay = true
    @Published var showOriginalText = false
    @Published var errorMessage: String?

    @AppStorage("translation.targetLanguage") var targetLanguageRaw = TranslationTargetLanguage.arabic.rawValue
    @AppStorage("translation.customEndpointEnabled") var customEndpointEnabled = false
    @AppStorage("translation.customEndpointURL") var customEndpointURL = ""
    @AppStorage("translation.customEndpointConsented") var customEndpointConsented = false

    #if canImport(Translation)
    @Published var appleTranslationConfig: TranslationSession.Configuration?
    #endif
    private var pendingRegionsForSystem: (regions: [RecognizedTextRegion], page: Int, data: Data)?

    private var activeTask: Task<Void, Never>?
    private let cache: TranslationCacheStore = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return TranslationCacheStore(directory: base.appendingPathComponent("MangaShelf/Translations", isDirectory: true))
    }()

    var targetLanguage: TranslationTargetLanguage {
        get { TranslationTargetLanguage(rawValue: targetLanguageRaw) ?? .arabic }
        set { targetLanguageRaw = newValue.rawValue }
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        busy = false
        batchProgress = nil
    }

    func toggleOrTranslate(page: Int, image: UIImage?, dataLoader: @escaping @Sendable () async throws -> Data) {
        if activePage == page, currentResult != nil {
            showOverlay.toggle()
            return
        }
        translatePage(page: page, image: image, dataLoader: dataLoader)
    }

    func translatePage(page: Int, image: UIImage?, dataLoader: @escaping @Sendable () async throws -> Data) {
        cancel()
        errorMessage = nil
        showOverlay = true
        busy = true
        activePage = page

        let target = targetLanguage
        let endpointEnabled = customEndpointEnabled && customEndpointConsented
        let endpointURL = customEndpointURL

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.busy = false }
            do {
                let bytes = try await dataLoader()
                try Task.checkCancellation()

                if let cached = await self.cache.load(pageData: bytes, targetLanguage: target) {
                    self.currentResult = cached
                    return
                }

                let recognized = try await Task.detached(priority: .userInitiated) {
                    try Self.recognizeRegions(image: image, data: bytes)
                }.value
                try Task.checkCancellation()

                guard !recognized.isEmpty else {
                    self.errorMessage = L10n.string("No readable text regions were found on this page.")
                    return
                }

                if endpointEnabled, !endpointURL.isEmpty {
                    let translated = try await Self.translateViaCustomEndpoint(
                        regions: recognized,
                        target: target,
                        endpoint: endpointURL
                    )
                    try Task.checkCancellation()
                    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    let result = PageTranslationResult(pageDigest: digest, targetLanguage: target, regions: translated)
                    try? await self.cache.save(result, pageData: bytes)
                    self.currentResult = result
                    return
                }

                #if canImport(Translation)
                if #available(iOS 18.0, *) {
                    let sourceLangCode = recognized.compactMap(\.detectedLanguage).first ?? "ja"
                    self.pendingRegionsForSystem = (recognized, page, bytes)
                    self.appleTranslationConfig = TranslationSession.Configuration(
                        source: Locale.Language(identifier: sourceLangCode),
                        target: Locale.Language(identifier: target.languageCode)
                    )
                    // Fallback immediate OCR-only display in case system sheet/pack is unavailable until session responds.
                    let ocrPreview = Self.makeOCRRegions(recognized, target: target, providerName: L10n.string("On-device OCR"))
                    let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                    self.currentResult = PageTranslationResult(pageDigest: digest, targetLanguage: target, regions: ocrPreview)
                    return
                }
                #endif

                let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
                let ocrOnly = Self.makeOCRRegions(recognized, target: target, providerName: L10n.string("On-device OCR"))
                let result = PageTranslationResult(pageDigest: digest, targetLanguage: target, regions: ocrOnly)
                try? await self.cache.save(result, pageData: bytes)
                self.currentResult = result
            } catch is CancellationError {
            } catch {
                self.errorMessage = AppError.describe(error)
            }
        }
    }

    func translateBatch(
        pages: Range<Int>,
        pageLoader: @escaping @Sendable (Int) async throws -> (image: UIImage?, data: Data)
    ) {
        cancel()
        errorMessage = nil
        busy = true
        batchProgress = (0, pages.count)

        let target = targetLanguage
        let endpointEnabled = customEndpointEnabled && customEndpointConsented
        let endpointURL = customEndpointURL

        activeTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.busy = false
                self.batchProgress = nil
            }
            var completed = 0
            for index in pages {
                if Task.isCancelled { break }
                do {
                    let payload = try await pageLoader(index)
                    if await self.cache.load(pageData: payload.data, targetLanguage: target) == nil {
                        let regions = try await Task.detached(priority: .utility) {
                            try Self.recognizeRegions(image: payload.image, data: payload.data)
                        }.value
                        if !regions.isEmpty {
                            let translated: [TranslatedRegion]
                            if endpointEnabled, !endpointURL.isEmpty {
                                translated = try await Self.translateViaCustomEndpoint(
                                    regions: regions,
                                    target: target,
                                    endpoint: endpointURL
                                )
                            } else {
                                translated = Self.makeOCRRegions(regions, target: target, providerName: L10n.string("On-device OCR"))
                            }
                            let digest = SHA256.hash(data: payload.data).map { String(format: "%02x", $0) }.joined()
                            let result = PageTranslationResult(pageDigest: digest, targetLanguage: target, regions: translated)
                            try? await self.cache.save(result, pageData: payload.data)
                            if index == self.activePage {
                                self.currentResult = result
                            }
                        }
                    }
                } catch is CancellationError { break }
                catch {
                    self.errorMessage = AppError.describe(error)
                }
                completed += 1
                self.batchProgress = (completed, pages.count)
            }
            StatusBannerCenter.shared.post(
                state: .success,
                title: L10n.string("Batch page scan complete"),
                message: L10n.format("Processed %@ pages.", String(completed))
            )
        }
    }

    #if canImport(Translation)
    @available(iOS 18.0, *)
    func handleAppleTranslationSession(_ session: TranslationSession) async {
        guard let pending = pendingRegionsForSystem else { return }
        pendingRegionsForSystem = nil
        let target = targetLanguage
        do {
            let requests = pending.regions.enumerated().map { idx, region in
                TranslationSession.Request(sourceText: region.sourceText, clientIdentifier: String(idx))
            }
            let responses = try await session.translate(batch: requests)
            var map: [String: String] = [:]
            for response in responses {
                if let id = response.clientIdentifier {
                    map[id] = response.targetText
                }
            }
            let translated = pending.regions.enumerated().map { idx, region in
                TranslatedRegion(
                    region: region,
                    translatedText: map[String(idx)] ?? region.sourceText,
                    targetLanguage: target,
                    providerName: "Apple Translation"
                )
            }
            let digest = SHA256.hash(data: pending.data).map { String(format: "%02x", $0) }.joined()
            let result = PageTranslationResult(pageDigest: digest, targetLanguage: target, regions: translated)
            try? await cache.save(result, pageData: pending.data)
            if activePage == pending.page {
                currentResult = result
            }
        } catch {
            // Keep OCR fallback visible if Apple language pack isn't downloaded yet.
        }
    }
    #endif

    nonisolated private static func recognizeRegions(image: UIImage?, data: Data) throws -> [RecognizedTextRegion] {
        let cgImage: CGImage
        if let provided = image?.cgImage {
            cgImage = provided
        } else {
            let decoded = try ImagePipeline.downsample(data: data, maxPixelDimension: 2048)
            guard let cg = decoded.cgImage else {
                throw ReaderFailure(L10n.string("Could not decode the page image."))
            }
            cgImage = cg
        }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = ["ja-JP", "ko-KR", "zh-Hans", "zh-Hant", "en-US", "ar-SA"]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])

        let observations = request.results ?? []
        let recognizer = NLLanguageRecognizer()
        var regions: [RecognizedTextRegion] = []
        for item in observations {
            guard let candidate = item.topCandidates(1).first else { continue }
            let text = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            recognizer.reset()
            recognizer.processString(text)
            let lang = recognizer.dominantLanguage?.rawValue
            let box = item.boundingBox
            let normalized = NormalizedRectBox.fromVisionNormalized(
                x: box.origin.x,
                y: box.origin.y,
                width: box.size.width,
                height: box.size.height
            )
            regions.append(
                RecognizedTextRegion(
                    bounds: normalized,
                    sourceText: text,
                    confidence: Double(candidate.confidence),
                    detectedLanguage: lang
                )
            )
        }
        return regions
    }

    nonisolated private static func makeOCRRegions(
        _ regions: [RecognizedTextRegion],
        target: TranslationTargetLanguage,
        providerName: String
    ) -> [TranslatedRegion] {
        regions.map { region in
            TranslatedRegion(
                region: region,
                translatedText: region.sourceText,
                targetLanguage: target,
                providerName: providerName
            )
        }
    }

    nonisolated private static func translateViaCustomEndpoint(
        regions: [RecognizedTextRegion],
        target: TranslationTargetLanguage,
        endpoint: String
    ) async throws -> [TranslatedRegion] {
        guard HTTPSPolicy.accepts(endpoint), let url = URL(string: endpoint) else {
            throw ReaderFailure(L10n.string("A HTTPS URL without credentials or a custom port is required."))
        }
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        var output: [TranslatedRegion] = []
        for region in regions {
            try Task.checkCancellation()
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let body: [String: String] = [
                "q": region.sourceText,
                "source": region.detectedLanguage ?? "auto",
                "target": target.languageCode,
                "format": "text"
            ]
            request.httpBody = try JSONEncoder().encode(body)
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode), data.count <= 256 * 1024 else {
                throw ReaderFailure(L10n.string("The translation server returned an invalid response."))
            }
            let decoded = try JSONDecoder().decode(EndpointTranslationPayload.self, from: data)
            output.append(
                TranslatedRegion(
                    region: region,
                    translatedText: decoded.translatedText,
                    targetLanguage: target,
                    providerName: url.host ?? "HTTPS"
                )
            )
        }
        return output
    }

    private struct EndpointTranslationPayload: Decodable {
        let translatedText: String
    }
}

struct PageTranslationOverlayView: View {
    let result: PageTranslationResult
    let showOriginal: Bool

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                ForEach(result.regions) { entry in
                    let bounds = entry.region.bounds
                    let rectW = max(56, CGFloat(bounds.width) * geometry.size.width)
                    let rectH = max(24, CGFloat(bounds.height) * geometry.size.height)
                    let centerX = (CGFloat(bounds.x) + CGFloat(bounds.width) * 0.5) * geometry.size.width
                    let centerY = (CGFloat(bounds.y) + CGFloat(bounds.height) * 0.5) * geometry.size.height
                    let text = showOriginal ? entry.region.sourceText : entry.translatedText

                    Text(text)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Color.black)
                        .multilineTextAlignment(.center)
                        .lineLimit(4)
                        .minimumScaleFactor(0.6)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .frame(maxWidth: max(rectW, 130), minHeight: rectH)
                        .background(Color.white.opacity(0.92), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.black.opacity(0.3), lineWidth: 0.75)
                        )
                        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
                        .position(
                            x: min(max(centerX, 34), max(34, geometry.size.width - 34)),
                            y: min(max(centerY, 16), max(16, geometry.size.height - 16))
                        )
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityIdentifier("reader.translation.overlay")
    }
}

struct ReaderTranslationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var coordinator: ReaderTranslationCoordinator
    let page: Int
    let pageCount: Int
    let translateCurrent: () -> Void
    let translateRange: (Range<Int>) -> Void

    @State private var showingConsentPrompt = false

    var body: some View {
        NavigationStack {
            TachiSettingsPage(title: L10n.string("Page translation")) {
                TachiChoiceRow(
                    title: L10n.string("Target language"),
                    symbol: "globe",
                    selection: $coordinator.targetLanguageRaw,
                    choices: TranslationTargetLanguage.allCases.map { ($0.rawValue, $0.languageCode.uppercased()) }
                )

                if let result = coordinator.currentResult, coordinator.activePage == page {
                    TachiToggleRow(
                        title: L10n.string("Show translation overlay"),
                        symbol: "character.bubble",
                        isOn: $coordinator.showOverlay
                    )
                    TachiToggleRow(
                        title: L10n.string("Show original OCR text"),
                        symbol: "text.viewfinder",
                        isOn: $coordinator.showOriginalText
                    )
                    Text(L10n.format("Detected %@ text regions on this page.", String(result.regions.count)))
                        .shelfFont(.caption)
                        .foregroundStyle(ShelfStyle.secondary)
                        .padding(.horizontal, 18)
                }

                if coordinator.busy {
                    VStack(spacing: 8) {
                        ProgressView(
                            coordinator.batchProgress.map {
                                L10n.format("Translating %@ of %@…", String($0.completed), String($0.total))
                            } ?? L10n.string("Recognizing text on page…")
                        )
                        Button(L10n.string("Cancel"), role: .destructive) {
                            coordinator.cancel()
                        }
                    }
                    .padding(18)
                } else {
                    VStack(spacing: 10) {
                        Button(L10n.string("Translate current page")) {
                            translateCurrent()
                        }
                        .buttonStyle(ShelfPrimaryButtonStyle())
                        .accessibilityIdentifier("translation.run.page")

                        if pageCount > 1 {
                            Button(L10n.string("Scan spread and next 2 pages")) {
                                let upper = min(pageCount, page + 3)
                                translateRange(page..<upper)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .overlay(Capsule().stroke(ShelfStyle.border, lineWidth: 1))
                        }
                    }
                    .padding(18)
                }

                if let error = coordinator.errorMessage {
                    Text(error)
                        .shelfFont(.caption)
                        .foregroundStyle(ShelfStyle.secondary)
                        .padding(.horizontal, 18)
                    Button(L10n.string("Retry")) {
                        translateCurrent()
                    }
                    .padding(.horizontal, 18)
                }

                TachiSectionTitle(L10n.string("Privacy and engine"))
                Text(L10n.string("Text recognition runs on-device via Apple Vision. No page images or text leave your device unless you explicitly enable a custom HTTPS translation server."))
                    .shelfFont(.footnote)
                    .foregroundStyle(ShelfStyle.secondary)
                    .padding(.horizontal, 18)
                    .padding(.bottom, 10)

                TachiToggleRow(
                    title: L10n.string("Use custom HTTPS server"),
                    subtitle: L10n.string("Optional external LibreTranslate-compatible HTTPS endpoint."),
                    symbol: "network",
                    isOn: Binding(
                        get: { coordinator.customEndpointEnabled && coordinator.customEndpointConsented },
                        set: { enabled in
                            if enabled {
                                showingConsentPrompt = true
                            } else {
                                coordinator.customEndpointEnabled = false
                            }
                        }
                    )
                )

                if coordinator.customEndpointEnabled && coordinator.customEndpointConsented {
                    TextField("https://example.invalid/translate", text: $coordinator.customEndpointURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)
                        .padding(.horizontal, 18)
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("Done")) { dismiss() }
                }
            }
            .confirmationDialog(
                L10n.string("Send recognized text externally?"),
                isPresented: $showingConsentPrompt,
                titleVisibility: .visible
            ) {
                Button(L10n.string("Allow HTTPS server")) {
                    coordinator.customEndpointConsented = true
                    coordinator.customEndpointEnabled = true
                }
                Button(L10n.string("Keep on-device only"), role: .cancel) {
                    coordinator.customEndpointEnabled = false
                }
            } message: {
                Text(L10n.string("Only recognized text snippets are sent to the HTTPS URL you configure. Page images are never uploaded."))
            }
        }
        .tachiSheet()
    }
}

struct AppleTranslationTaskHost: ViewModifier {
    @ObservedObject var coordinator: ReaderTranslationCoordinator

    func body(content: Content) -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            content.translationTask(coordinator.appleTranslationConfig) { session in
                await coordinator.handleAppleTranslationSession(session)
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}
