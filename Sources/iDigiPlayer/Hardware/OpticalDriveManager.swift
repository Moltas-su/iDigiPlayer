import Foundation
import DiscRecording
import AppKit
import Combine

/// Status model for a connected optical drive.
public struct OpticalDriveInfo: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let connectionType: String
    public let isTrayOpen: Bool
    public let isMediaPresent: Bool
    public let isBusy: Bool

    public init(
        id: String,
        displayName: String,
        connectionType: String = "External",
        isTrayOpen: Bool,
        isMediaPresent: Bool,
        isBusy: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.connectionType = connectionType
        self.isTrayOpen = isTrayOpen
        self.isMediaPresent = isMediaPresent
        self.isBusy = isBusy
    }
}

/// Discovers and monitors optical drive hardware state and tray operations without blocking the UI thread.
@MainActor
public final class OpticalDriveManager: NSObject, ObservableObject {
    @Published public private(set) var drives: [OpticalDriveInfo] = []
    @Published public private(set) var primaryDrive: OpticalDriveInfo?
    @Published public private(set) var isEjecting: Bool = false

    public override init() {
        super.init()
        registerNotifications()
        NotificationCenter.default.addObserver(self, selector: #selector(hardwareStatusChanged),
                                               name: OpticalIngestAccess.didBecomeIdle, object: nil)
        refreshDrives()
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        let center = DRNotificationCenter.currentRunLoop()
        center?.removeObserver(self, name: NSNotification.Name.DRDeviceStatusChanged.rawValue, object: nil)
        center?.removeObserver(self, name: NSNotification.Name.DRDeviceAppeared.rawValue, object: nil)
        center?.removeObserver(self, name: NSNotification.Name.DRDeviceDisappeared.rawValue, object: nil)
    }

    /// Scans connected optical drives via DiscRecording off the main thread.
    public func refreshDrives() {
        Task.detached(priority: .utility) { [weak self] in
            guard let foundDrives = OpticalIngestAccess.metadata({ Self.queryConnectedDrives() }) else {
                return
            }
            await MainActor.run { [weak self] in
                guard let self = self else { return }
                if self.drives != foundDrives {
                    self.drives = foundDrives
                }
                if self.primaryDrive != foundDrives.first {
                    self.primaryDrive = foundDrives.first
                }
            }
        }
    }

    nonisolated private static func queryConnectedDrives() -> [OpticalDriveInfo] {
        guard let rawDevices = DRDevice.devices() as? [DRDevice] else {
            return []
        }

        var foundDrives: [OpticalDriveInfo] = []
        foundDrives.reserveCapacity(rawDevices.count)

        for dev in rawDevices {
            let name = dev.displayName() ?? "Optical Drive"
            let infoDict = dev.info() ?? [:]
            let status = dev.status() ?? [:]

            let interconnect = (infoDict[DRDevicePhysicalInterconnectKey] as? String) ?? "USB"
            let isTrayOpen = (status[DRDeviceIsTrayOpenKey] as? NSNumber)?.boolValue ?? false
            let mediaState = status[DRDeviceMediaStateKey] as? String
            let isMediaPresent = (mediaState == DRDeviceMediaStateMediaPresent)
            let isBusy = (status[DRDeviceIsBusyKey] as? NSNumber)?.boolValue ?? false

            let info = OpticalDriveInfo(
                id: name,
                displayName: name,
                connectionType: interconnect,
                isTrayOpen: isTrayOpen,
                isMediaPresent: isMediaPresent,
                isBusy: isBusy
            )
            foundDrives.append(info)
        }

        return foundDrives
    }

    /// Ejects the media or opens the tray of the primary optical drive off the main thread.
    /// If `mountedVolumeURL` is provided, unmounts the filesystem cleanly first so the drive is not busy.
    public func ejectPrimaryDrive(mountedVolumeURL: URL? = nil) {
        guard !isEjecting else { return }
        isEjecting = true

        Task.detached(priority: .userInitiated) { [weak self] in
            if let volumeURL = mountedVolumeURL {
                try? NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
            }

            if let rawDevices = DRDevice.devices() as? [DRDevice], let dev = rawDevices.first {
                let status = dev.status() ?? [:]
                let mediaState = status[DRDeviceMediaStateKey] as? String
                if mediaState == DRDeviceMediaStateMediaPresent {
                    dev.ejectMedia()
                } else {
                    let isOpen = (status[DRDeviceIsTrayOpenKey] as? NSNumber)?.boolValue ?? false
                    if isOpen {
                        dev.closeTray()
                    } else {
                        dev.openTray()
                    }
                }
            }

            try? await Task.sleep(nanoseconds: 350_000_000)

            await MainActor.run { [weak self] in
                guard let self = self else { return }
                self.isEjecting = false
                self.refreshDrives()
            }
        }
    }

    private func registerNotifications() {
        let center = DRNotificationCenter.currentRunLoop()
        center?.addObserver(
            self,
            selector: #selector(hardwareStatusChanged),
            name: NSNotification.Name.DRDeviceStatusChanged.rawValue,
            object: nil
        )
        center?.addObserver(
            self,
            selector: #selector(hardwareStatusChanged),
            name: NSNotification.Name.DRDeviceAppeared.rawValue,
            object: nil
        )
        center?.addObserver(
            self,
            selector: #selector(hardwareStatusChanged),
            name: NSNotification.Name.DRDeviceDisappeared.rawValue,
            object: nil
        )
    }

    @objc private func hardwareStatusChanged() {
        Task { @MainActor [weak self] in
            self?.refreshDrives()
        }
    }
}
