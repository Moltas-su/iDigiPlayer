import AppKit
import Combine
import Foundation
import Sparkle

/// Coordinates Sparkle 2 software updates and exposes reactive settings state for SwiftUI.
@MainActor
public final class AppUpdateManager: ObservableObject {
    @Published public private(set) var canCheckForUpdates: Bool = false
    @Published public private(set) var lastUpdateCheckDate: Date?
    @Published public private(set) var isUpdaterAvailable: Bool = false

    @Published public var automaticallyChecksForUpdates: Bool {
        didSet {
            guard let updater, updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates else { return }
            updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
        }
    }

    @Published public var automaticallyDownloadsUpdates: Bool {
        didSet {
            guard let updater, updater.automaticallyDownloadsUpdates != automaticallyDownloadsUpdates else { return }
            updater.automaticallyDownloadsUpdates = automaticallyDownloadsUpdates
        }
    }

    private let updaterController: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []

    private var updater: SPUUpdater? {
        updaterController?.updater
    }

    public init(startAutomatically: Bool = true) {
        let canRunInCurrentProcess =
            startAutomatically
            && Bundle.main.bundleURL.pathExtension == "app"
            && NSClassFromString("XCTestCase") == nil

        if canRunInCurrentProcess {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.isUpdaterAvailable = true
            self.canCheckForUpdates = controller.updater.canCheckForUpdates
            self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates
            self.automaticallyDownloadsUpdates = controller.updater.automaticallyDownloadsUpdates
            self.lastUpdateCheckDate = controller.updater.lastUpdateCheckDate
            bindUpdaterObservers(controller.updater)
        } else {
            self.updaterController = nil
            self.isUpdaterAvailable = false
            self.canCheckForUpdates = false
            self.automaticallyChecksForUpdates = UserDefaults.standard.object(forKey: "SUEnableAutomaticChecks") as? Bool ?? true
            self.automaticallyDownloadsUpdates = UserDefaults.standard.object(forKey: "SUAutomaticallyUpdate") as? Bool ?? false
            self.lastUpdateCheckDate = nil
        }
    }

    /// Triggers an interactive Sparkle update check.
    public func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    private func bindUpdaterObservers(_ updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
            .store(in: &cancellables)

        updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.automaticallyChecksForUpdates != value else { return }
                self.automaticallyChecksForUpdates = value
            }
            .store(in: &cancellables)

        updater.publisher(for: \.automaticallyDownloadsUpdates)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                guard let self, self.automaticallyDownloadsUpdates != value else { return }
                self.automaticallyDownloadsUpdates = value
            }
            .store(in: &cancellables)

        updater.publisher(for: \.lastUpdateCheckDate)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] value in
                self?.lastUpdateCheckDate = value
            }
            .store(in: &cancellables)
    }
}
