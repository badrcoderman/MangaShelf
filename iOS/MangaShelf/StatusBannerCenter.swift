import SwiftUI
import Network
import UIKit
import ReaderCore

/// All 11 structured product feedback states surfaced non-blockingly across MangaShelf.
enum StatusBannerState: String, CaseIterable, Sendable {
    case success
    case information
    case processing
    case warning
    case error
    case offline
    case requiresAction
    case permissionRequired
    case authenticationRequired
    case extensionUnavailable
    case sourceUnavailable

    var symbol: String {
        switch self {
        case .success: return "checkmark.circle.fill"
        case .information: return "info.circle.fill"
        case .processing: return "arrow.triangle.2.circlepath"
        case .warning: return "exclamationmark.triangle.fill"
        case .error: return "xmark.octagon.fill"
        case .offline: return "wifi.slash"
        case .requiresAction: return "hand.tap.fill"
        case .permissionRequired: return "lock.shield.fill"
        case .authenticationRequired: return "person.badge.key.fill"
        case .extensionUnavailable: return "puzzlepiece.extension.fill"
        case .sourceUnavailable: return "globe.badge.chevron.backward"
        }
    }

    var tint: Color {
        switch self {
        case .success: return DesignTokens.StatusPalette.success
        case .information: return DesignTokens.StatusPalette.info
        case .processing: return DesignTokens.StatusPalette.processing
        case .warning: return DesignTokens.StatusPalette.warning
        case .error: return DesignTokens.StatusPalette.error
        case .offline: return DesignTokens.StatusPalette.offline
        case .requiresAction, .extensionUnavailable: return DesignTokens.StatusPalette.action
        case .permissionRequired, .authenticationRequired, .sourceUnavailable: return DesignTokens.StatusPalette.warning
        }
    }
}

struct StatusBannerItem: Identifiable {
    let id = UUID()
    let state: StatusBannerState
    let title: String
    let message: String?
    let actionTitle: String?
    let dismissible: Bool
    let action: (@MainActor () -> Void)?
}

@MainActor final class StatusBannerCenter: ObservableObject {
    static let shared = StatusBannerCenter()

    @Published private(set) var items: [StatusBannerItem] = []
    @Published private(set) var isOffline = false

    private var monitor: NWPathMonitor?
    private var autoDismissTasks: [UUID: Task<Void, Never>] = [:]

    private init() {}

    func startMonitoring() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let offline = path.status != .satisfied
            Task { @MainActor [weak self] in
                guard let self else { return }
                let changed = self.isOffline != offline
                self.isOffline = offline
                if changed {
                    if offline {
                        self.post(
                            state: .offline,
                            title: L10n.string("Offline mode"),
                            message: L10n.string("Downloaded books and saved chapters remain available."),
                            dismissible: true,
                            autoDismissAfter: nil
                        )
                    } else {
                        self.dismiss(state: .offline)
                    }
                }
            }
        }
        pathMonitor.start(queue: DispatchQueue(label: "app.mangashelf.network-monitor"))
        monitor = pathMonitor
    }

    func post(
        state: StatusBannerState,
        title: String,
        message: String? = nil,
        actionTitle: String? = nil,
        dismissible: Bool = true,
        autoDismissAfter: TimeInterval? = 4.5,
        action: (@MainActor () -> Void)? = nil
    ) {
        items.removeAll { $0.state == state && $0.title == title }
        if items.count >= 3 {
            if let removed = items.first {
                autoDismissTasks[removed.id]?.cancel()
                autoDismissTasks[removed.id] = nil
                items.removeFirst()
            }
        }
        let item = StatusBannerItem(
            state: state,
            title: title,
            message: message,
            actionTitle: actionTitle,
            dismissible: dismissible,
            action: action
        )
        items.append(item)

        let spoken = [title, message].compactMap { $0 }.joined(separator: ". ")
        UIAccessibility.post(notification: .announcement, argument: spoken)

        if let delay = autoDismissAfter, delay > 0 {
            let id = item.id
            autoDismissTasks[id] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                guard !Task.isCancelled else { return }
                self?.dismiss(id)
            }
        }
    }

    func postError(_ error: Error, title: String, actionTitle: String? = nil, action: (@MainActor () -> Void)? = nil) {
        let description = AppError.describe(error)
        let resolvedState = Self.classify(error: error, isOffline: isOffline)
        post(
            state: resolvedState,
            title: title,
            message: description,
            actionTitle: actionTitle,
            dismissible: true,
            autoDismissAfter: resolvedState == .requiresAction || resolvedState == .authenticationRequired ? 8.0 : 5.5,
            action: action
        )
    }

    func dismiss(_ id: UUID) {
        autoDismissTasks[id]?.cancel()
        autoDismissTasks[id] = nil
        items.removeAll { $0.id == id }
    }

    func dismiss(state: StatusBannerState) {
        let matching = items.filter { $0.state == state }.map(\.id)
        for id in matching { dismiss(id) }
    }

    static func classify(error: Error, isOffline: Bool) -> StatusBannerState {
        if isOffline { return .offline }
        if let failure = error as? SourceRequestFailure {
            switch failure.reason {
            case .browserVerification: return .requiresAction
            case .dependency: return .extensionUnavailable
            case .network, .timeout, .tls: return .sourceUnavailable
            case .http:
                if failure.httpStatus == 401 || failure.httpStatus == 403 { return .authenticationRequired }
                return .sourceUnavailable
            default: return .sourceUnavailable
            }
        }
        if error is StagedExtensionError { return .extensionUnavailable }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain, nsError.code == NSURLErrorNotConnectedToInternet {
            return .offline
        }
        return .error
    }
}

struct StatusBannerOverlay: View {
    @ObservedObject private var center = StatusBannerCenter.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            ForEach(center.items) { item in
                HStack(spacing: DesignTokens.Spacing.sm) {
                    if item.state == .processing {
                        ProgressView()
                            .tint(item.state.tint)
                    } else {
                        Image(systemName: item.state.symbol)
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(item.state.tint)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .shelfFont(.subheadline)
                            .foregroundStyle(ShelfStyle.text)
                            .lineLimit(2)
                        if let message = item.message, !message.isEmpty {
                            Text(message)
                                .shelfFont(.caption)
                                .foregroundStyle(ShelfStyle.secondary)
                                .lineLimit(3)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let actionTitle = item.actionTitle, let action = item.action {
                        Button(actionTitle) {
                            action()
                            center.dismiss(item.id)
                        }
                        .shelfFont(.caption)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(item.state.tint.opacity(0.18), in: Capsule())
                        .foregroundStyle(item.state.tint)
                    }
                    if item.dismissible {
                        Button {
                            center.dismiss(item.id)
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(ShelfStyle.secondary)
                                .frame(width: 28, height: 28)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(L10n.string("Dismiss"))
                    }
                }
                .padding(.horizontal, DesignTokens.Spacing.md)
                .padding(.vertical, DesignTokens.Spacing.sm)
                .background(ShelfStyle.card, in: RoundedRectangle(cornerRadius: DesignTokens.Radius.md))
                .overlay(
                    RoundedRectangle(cornerRadius: DesignTokens.Radius.md)
                        .stroke(item.state.tint.opacity(0.45), lineWidth: 1)
                )
                .shadow(color: DesignTokens.Elevation.cardShadow, radius: 10, y: 4)
                .accessibilityIdentifier("status.banner.\(item.state.rawValue)")
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.md)
        .padding(.top, DesignTokens.Spacing.xs)
        .animation(DesignTokens.Motion.snappy(reduceMotion: reduceMotion), value: center.items.map(\.id))
    }
}
