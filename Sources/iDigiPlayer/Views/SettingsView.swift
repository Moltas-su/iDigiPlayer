import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// Top-level categories shown in the Settings window sidebar.
private enum SettingsCategory: String, CaseIterable, Identifiable {
    case general
    case localLibrary
    case navidrome
    case opticalCD

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return "General"
        case .localLibrary: return "Local Files & SMB"
        case .navidrome: return "Navidrome"
        case .opticalCD: return "Optical CD"
        }
    }

    var sidebarSubtitle: String {
        switch self {
        case .general: return "Updates, artwork & paths"
        case .localLibrary: return "Folders, imports & NAS"
        case .navidrome: return "Streaming & offline"
        case .opticalCD: return "Engine & drive control"
        }
    }

    var pageSubtitle: String {
        switch self {
        case .general:
            return "Manage software updates, digital artwork behavior, online CD lookup, and library paths."
        case .localLibrary:
            return "Index local folders in place, mount SMB shares from a NAS, or copy files onto this Mac."
        case .navidrome:
            return "Connect your Navidrome server, choose metadata rules, and manage offline downloads."
        case .opticalCD:
            return "Select CD reading speed, RAM caching behavior, direct drive access, and live drive status."
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "slider.horizontal.3"
        case .localLibrary: return "externaldrive.connected.to.line.below"
        case .navidrome: return "server.rack"
        case .opticalCD: return "opticaldisc"
        }
    }
}

/// Native macOS Settings window (`iDigiPlayer > Settings...` / `Cmd + ,`)
/// organized into a clear sidebar navigation layout across General, Local Files & SMB,
/// Navidrome, and Optical CD preferences.
public struct SettingsView: View {
    @AppStorage("com.iDigiPlayer.spinDiscInDigitalMode") private var spinDiscInDigitalMode: Bool = true
    @AppStorage(CoreAudioSampleRateController.autoMatchPreferenceKey) private var matchOutputSampleRate: Bool = true
    @AppStorage(OpticalBackdropDefaults.presetKey) private var opticalBackdropPreset: OpticalDeckBackgroundPreset = .default
    @AppStorage(OpticalBackdropDefaults.customModeKey) private var opticalCustomMode: OpticalCustomBackgroundMode = .color
    @AppStorage(OpticalBackdropDefaults.customColorRedKey) private var opticalCustomRed: Double = OpticalBackdropColor.defaultCustom.red
    @AppStorage(OpticalBackdropDefaults.customColorGreenKey) private var opticalCustomGreen: Double = OpticalBackdropColor.defaultCustom.green
    @AppStorage(OpticalBackdropDefaults.customColorBlueKey) private var opticalCustomBlue: Double = OpticalBackdropColor.defaultCustom.blue
    @AppStorage(OpticalBackdropDefaults.customImageFitKey) private var opticalCustomImageFit: OpticalCustomImageFitMode = .fill
    @AppStorage(OpticalBackdropDefaults.customImageDimmingKey) private var opticalCustomImageDimming: Double = 0.25
    @AppStorage(OpticalBackdropDefaults.customImageRevisionKey) private var opticalCustomImageRevision: Int = 0
    @AppStorage(AppThemeDefaults.christmasThemeKey) private var christmasThemeEnabled: Bool = false

    @ObservedObject var driveManager: OpticalDriveManager
    @ObservedObject var detector: AudioCDDetector
    @ObservedObject var playback: AudioPlaybackController
    @ObservedObject var localLibrary: LocalMusicLibraryManager
    @ObservedObject var digitalEngine: DigitalAudioPlayerEngine
    @ObservedObject var navidrome: NavidromeServerManager
    @ObservedObject var offlineDownloads: OfflineDownloadManager
    @ObservedObject var updateManager: AppUpdateManager
    private let onReplayTutorial: (() -> Void)?

    @State private var selectedCategory: SettingsCategory = .general

    // Navidrome server connection UI state
    @State private var isEditingNavidromeConnection: Bool = false
    @State private var formServerName: String = "Navidrome"
    @State private var formServerURL: String = ""
    @State private var formUsername: String = ""
    @State private var formPassword: String = ""
    @State private var formStreamFormat: NavidromeStreamFormat = .raw
    @State private var formMaxBitRate: Int = 0
    @State private var navidromeAlbumFilter: String = ""
    @State private var isOfflineBrowserExpanded: Bool = false
    @State private var didClearNavidromeCache: Bool = false

    // SMB share form state
    @State private var isAddSMBShareExpanded: Bool = false
    @State private var smbDisplayName: String = ""
    @State private var smbServerURL: String = ""
    @State private var smbSubfolder: String = ""
    @State private var smbUsername: String = ""
    @State private var smbPassword: String = ""
    @State private var smbCopyToComputer: Bool = false

    // Optical diagnostics disclosure & custom backdrop preview state
    @State private var showHardwareDiagnostics: Bool = false
    @State private var customBackdropPreviewImage: NSImage?
    @State private var customBackdropError: String?
    @State private var isBackdropDropTargeted: Bool = false

    public init(
        driveManager: OpticalDriveManager,
        detector: AudioCDDetector,
        playback: AudioPlaybackController,
        localLibrary: LocalMusicLibraryManager,
        digitalEngine: DigitalAudioPlayerEngine,
        navidrome: NavidromeServerManager,
        offlineDownloads: OfflineDownloadManager? = nil,
        updateManager: AppUpdateManager,
        onReplayTutorial: (() -> Void)? = nil
    ) {
        self.driveManager = driveManager
        self.detector = detector
        self.playback = playback
        self.localLibrary = localLibrary
        self.digitalEngine = digitalEngine
        self.navidrome = navidrome
        self.offlineDownloads = offlineDownloads ?? navidrome.offlineDownloads
        self.updateManager = updateManager
        self.onReplayTutorial = onReplayTutorial
    }

    public var body: some View {
        HStack(spacing: 0) {
            sidebarPane
            Divider()
            detailPane
        }
        .frame(minWidth: 740, idealWidth: 780, maxWidth: 960, minHeight: 540, idealHeight: 620, maxHeight: 840)
        .onAppear {
            populateNavidromeFormFromConfig()
            isEditingNavidromeConnection = (navidrome.serverConfig == nil)
            isAddSMBShareExpanded = localLibrary.savedSMBShares.isEmpty
        }
        .onChange(of: isEditingNavidromeConnection) { _, editing in
            if editing {
                populateNavidromeFormFromConfig()
            }
        }
        .onChange(of: navidrome.serverConfig) { _, cfg in
            if cfg == nil {
                isEditingNavidromeConnection = true
            } else {
                populateNavidromeFormFromConfig()
            }
        }
    }

    // MARK: - Sidebar & Detail Chrome

    private var sidebarPane: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Settings")
                .font(.caption)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 14)
                .padding(.bottom, 4)

            ForEach(SettingsCategory.allCases) { category in
                sidebarRow(for: category)
            }

            Spacer()

            VStack(alignment: .leading, spacing: 4) {
                Divider()
                    .padding(.bottom, 6)
                sidebarStatusFooter
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 8)
        .frame(width: 212)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
    }

    @ViewBuilder
    private func sidebarRow(for category: SettingsCategory) -> some View {
        let isSelected = (selectedCategory == category)
        Button {
            withAnimation(.easeInOut(duration: 0.14)) {
                selectedCategory = category
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: category.systemImage)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .frame(width: 20)

                VStack(alignment: .leading, spacing: 1) {
                    Text(category.title)
                        .font(.subheadline)
                        .fontWeight(isSelected ? .semibold : .medium)
                        .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.88))
                    Text(category.sidebarSubtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                sidebarBadge(for: category)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.clear)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.28) : Color.clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func sidebarBadge(for category: SettingsCategory) -> some View {
        switch category {
        case .general:
            EmptyView()
        case .localLibrary:
            let count = localLibrary.watchedFolderURLs.count
            if count > 0 {
                Text("\(count)")
                    .font(.caption2)
                    .fontWeight(.semibold)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
            }
        case .navidrome:
            Circle()
                .fill(navidrome.isConnected ? Color.green : (navidrome.isConnecting ? Color.orange : Color.secondary.opacity(0.35)))
                .frame(width: 7, height: 7)
                .help(navidrome.isConnected ? "Navidrome connected" : "Navidrome disconnected")
        case .opticalCD:
            if playback.needsHardwareAuthorization {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 7, height: 7)
                    .help("Direct drive control authorization needed")
            } else if playback.isHardwareControlAuthorized {
                Circle()
                    .fill(Color.green)
                    .frame(width: 7, height: 7)
                    .help("Direct drive control authorized")
            }
        }
    }

    private var sidebarStatusFooter: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Library Summary")
                .font(.caption2)
                .fontWeight(.semibold)
                .foregroundStyle(.secondary)
            Text("\(localLibrary.albums.count) local · \(navidrome.albums.count) Navidrome")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .lineLimit(1)
            if detector.isDiscDetected {
                Label(detector.discTitle, systemImage: "opticaldisc")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private var detailPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(selectedCategory.title)
                    .font(.title2)
                    .fontWeight(.semibold)
                Text(selectedCategory.pageSubtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    switch selectedCategory {
                    case .general:
                        generalSettingsContent
                    case .localLibrary:
                        localAndSMBSettingsContent
                    case .navidrome:
                        navidromeSettingsContent
                    case .opticalCD:
                        opticalCDSettingsContent
                    }
                }
                .padding(24)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    // MARK: - 1. General & Artwork

    private var appVersionBadge: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        if let build = info?["CFBundleVersion"] as? String, !build.isEmpty {
            return "v\(shortVersion) (\(build))"
        }
        return "v\(shortVersion)"
    }

    private var lastUpdateCheckSummary: String {
        guard let date = updateManager.lastUpdateCheckDate else {
            return "Not checked yet"
        }
        return "Last checked \(date.formatted(date: .abbreviated, time: .shortened))"
    }

    private var generalSettingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(
                title: "Software Updates",
                systemImage: "arrow.triangle.2.circlepath",
                trailing: {
                    statusPill(text: appVersionBadge, color: .secondary)
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Check GitHub Releases for Updates")
                                .font(.body.weight(.medium))
                            Text(lastUpdateCheckSummary)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Check for Updates…") {
                            updateManager.checkForUpdates()
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!updateManager.canCheckForUpdates)
                    }

                    Divider()

                    settingsToggleRow(
                        title: "Automatically Check for Updates",
                        description: "Periodically checks GitHub Releases in the background via Sparkle and notifies you when a new version of iDigiPlayer is available.",
                        isOn: $updateManager.automaticallyChecksForUpdates
                    )

                    Divider()

                    settingsToggleRow(
                        title: "Automatically Download Updates",
                        description: "Downloads verified updates silently in the background so they are ready to install.",
                        isOn: $updateManager.automaticallyDownloadsUpdates
                    )
                    .disabled(!updateManager.automaticallyChecksForUpdates)
                    .opacity(updateManager.automaticallyChecksForUpdates ? 1.0 : 0.55)
                }
            }

            SettingsCard(title: "Digital Playback & Display", systemImage: "sparkles") {
                VStack(alignment: .leading, spacing: 12) {
                    settingsToggleRow(
                        title: "Automatically Match Output DAC Sample Rate",
                        description: "Switches your CoreAudio output device's hardware sample rate to match each track (e.g., 44.1 kHz, 96 kHz, 192 kHz) without macOS mixer resampling.",
                        isOn: $matchOutputSampleRate
                    )

                    Divider()

                    settingsToggleRow(
                        title: "Spin Disc Artwork in Digital Mode",
                        description: "Continuously rotates the aligned disc artwork during Digital Library playback. Turn off to reduce GPU and CPU redraws while listening in the background.",
                        isOn: $spinDiscInDigitalMode
                    )
                }
            }

            SettingsCard(title: "Audio CD Metadata & Artwork", systemImage: "opticaldisc") {
                settingsToggleRow(
                    title: "Look Up Track Titles & Artwork Online",
                    description: "Queries MusicBrainz and Cover Art Archive using the physical CD's Table of Contents to load track titles, album cover backdrops, and aligned disc scans.",
                    isOn: $detector.fetchOnlineMetadata
                )
            }

            if let onReplayTutorial {
                SettingsCard(title: "Guided Walkthrough", systemImage: "questionmark.circle") {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("App Tutorial")
                                .font(.body.weight(.medium))
                            Text("Step through the Digital Library and CD Deck introduction again.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Replay Tutorial") {
                            onReplayTutorial()
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }

            SettingsCard(title: "Storage Locations", systemImage: "internaldrive") {
                VStack(alignment: .leading, spacing: 12) {
                    storagePathRow(
                        title: "Managed Mac Music Folder",
                        subtitle: "Used when importing files onto this Mac or copying albums from SMB shares.",
                        url: localLibrary.managedComputerStorageURL,
                        createIfMissing: false
                    )

                    Divider()

                    storagePathRow(
                        title: "Metadata & Artwork Cache",
                        subtitle: "Stores album info, tracklists, front covers, and aligned disc scans.",
                        url: MetadataArchiveStore.shared.rootDirectory,
                        createIfMissing: true
                    )

                    Divider()

                    storagePathRow(
                        title: "Navidrome Offline Downloads",
                        subtitle: "Managed audio downloads stored locally for offline playback.",
                        url: offlineDownloads.storageRootURL,
                        createIfMissing: true
                    )
                }
            }

            SettingsCard(
                title: "Themes",
                systemImage: "paintbrush",
                trailing: {
                    if christmasThemeEnabled {
                        statusPill(text: "Christmas Mode", color: .green)
                    }
                }
            ) {
                settingsToggleRow(
                    title: "Christmas Theme (Red Aluminum, Green LCDs & Snow)",
                    description: "Automatically turns on during December. Tints brushed aluminum festive red, shifts LCDs and CD bay lights to green, and adds snowdrifts and lightweight snowfall. More themes may be added here in the future.",
                    isOn: Binding(
                        get: { christmasThemeEnabled },
                        set: { AppThemeDefaults.setChristmasThemeEnabled($0) }
                    )
                )
            }
        }
    }

    // MARK: - 2. Local Files & SMB

    private var localAndSMBSettingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            SettingsCard(
                title: "Watched Music Folders",
                systemImage: "folder.badge.plus",
                trailing: {
                    HStack(spacing: 8) {
                        Text("\(localLibrary.albums.count) albums · \(localLibrary.tracks.count) tracks")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()

                        Button {
                            localLibrary.rescanLibrary(forceFullReindex: false)
                        } label: {
                            Label(
                                localLibrary.isScanning ? "Scanning (\(localLibrary.scanProgressCount))…" : "Rescan",
                                systemImage: "arrow.clockwise"
                            )
                        }
                        .controlSize(.small)
                        .disabled(localLibrary.watchedFolderURLs.isEmpty || localLibrary.isScanning)

                        Button {
                            chooseLocalMusicFolder()
                        } label: {
                            Label("Add Folder…", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Folders here are indexed in place without moving or copying your files (FLAC, ALAC, WAV, AIFF, M4A, MP3).")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if localLibrary.watchedFolderURLs.isEmpty {
                        settingsEmptyState(
                            icon: "folder",
                            title: "No Watched Folders",
                            subtitle: "Click \"Add Folder…\" above to scan music already stored on your Mac or external drives."
                        )
                    } else {
                        Divider()
                        VStack(spacing: 8) {
                            ForEach(localLibrary.watchedFolderURLs, id: \.self) { folderURL in
                                let isNetwork = localLibrary.isURLOnNetworkMount(folderURL)
                                HStack(spacing: 10) {
                                    Image(systemName: isNetwork ? "externaldrive.fill.badge.wifi" : "folder.fill")
                                        .font(.system(size: 15))
                                        .foregroundStyle(isNetwork ? Color.blue : Color.secondary)
                                        .frame(width: 20)

                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: 6) {
                                            Text(folderURL.lastPathComponent)
                                                .font(.subheadline)
                                                .fontWeight(.medium)
                                            if isNetwork {
                                                statusPill(text: "Network Mount", color: .blue)
                                            }
                                        }
                                        Text(folderURL.path)
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    Button {
                                        NSWorkspace.shared.activateFileViewerSelecting([folderURL])
                                    } label: {
                                        Image(systemName: "folder")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Reveal folder in Finder")

                                    Button(role: .destructive) {
                                        localLibrary.removeMusicFolder(folderURL)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove folder from library")
                                }
                                .padding(.vertical, 2)

                                if folderURL != localLibrary.watchedFolderURLs.last {
                                    Divider()
                                }
                            }
                        }
                    }
                }
            }

            SettingsCard(
                title: "SMB Network Shares (NAS)",
                systemImage: "network",
                trailing: {
                    if !localLibrary.savedSMBShares.isEmpty {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isAddSMBShareExpanded.toggle()
                            }
                        } label: {
                            Label(isAddSMBShareExpanded ? "Hide Form" : "Add Share…", systemImage: isAddSMBShareExpanded ? "chevron.up" : "plus")
                        }
                        .controlSize(.small)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    if !localLibrary.savedSMBShares.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(localLibrary.savedSMBShares) { share in
                                HStack(spacing: 10) {
                                    Image(systemName: "externaldrive.connected.to.line.below")
                                        .foregroundStyle(Color.accentColor)
                                        .frame(width: 20)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(share.displayName)
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                        Text(share.serverURLString + (share.subfolderRelativePath.isEmpty ? "" : "/\(share.subfolderRelativePath)"))
                                            .font(.system(.caption2, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }

                                    Spacer()

                                    Button {
                                        Task { await localLibrary.reconnectSMBShare(share) }
                                    } label: {
                                        Label("Reconnect", systemImage: "arrow.clockwise")
                                    }
                                    .controlSize(.small)
                                    .disabled(localLibrary.isMountingSMB)

                                    Button(role: .destructive) {
                                        localLibrary.removeSMBShare(share)
                                    } label: {
                                        Image(systemName: "trash")
                                    }
                                    .buttonStyle(.borderless)
                                    .help("Remove saved SMB share")
                                }
                                .padding(.vertical, 2)

                                if share.id != localLibrary.savedSMBShares.last?.id {
                                    Divider()
                                }
                            }
                        }
                    }

                    if isAddSMBShareExpanded || localLibrary.savedSMBShares.isEmpty {
                        if !localLibrary.savedSMBShares.isEmpty {
                            Divider()
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Connect New SMB Share")
                                .font(.subheadline)
                                .fontWeight(.semibold)

                            HStack(spacing: 10) {
                                settingsField("Share URL") {
                                    TextField("smb://nas.local/Music", text: $smbServerURL)
                                        .textFieldStyle(.roundedBorder)
                                }
                                settingsField("Display Name (Optional)") {
                                    TextField("Home NAS", text: $smbDisplayName)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            settingsField("Subfolder Inside Share (Optional)") {
                                TextField("e.g. Audio/Lossless (leave blank for entire share)", text: $smbSubfolder)
                                    .textFieldStyle(.roundedBorder)
                            }

                            HStack(spacing: 10) {
                                settingsField("Username (Blank = Guest)") {
                                    TextField("Username", text: $smbUsername)
                                        .textFieldStyle(.roundedBorder)
                                }
                                settingsField("Password") {
                                    SecureField("Saved in encrypted local vault", text: $smbPassword)
                                        .textFieldStyle(.roundedBorder)
                                }
                            }

                            settingsToggleRow(
                                title: "Copy files onto this Mac instead of streaming over SMB",
                                description: "When off, tracks stream directly from your NAS share. When on, files are copied into your Managed Mac Music folder.",
                                isOn: $smbCopyToComputer
                            )

                            HStack(spacing: 10) {
                                Button {
                                    Task {
                                        let mounted = await localLibrary.connectSMBShare(
                                            displayName: smbDisplayName,
                                            serverURLString: smbServerURL,
                                            subfolderRelativePath: smbSubfolder,
                                            username: smbUsername,
                                            password: smbPassword,
                                            copyToComputer: smbCopyToComputer
                                        )
                                        if mounted != nil {
                                            smbPassword = ""
                                            smbDisplayName = ""
                                            smbServerURL = ""
                                            smbSubfolder = ""
                                            isAddSMBShareExpanded = false
                                        }
                                    }
                                } label: {
                                    if localLibrary.isMountingSMB {
                                        ProgressView()
                                            .controlSize(.small)
                                    } else {
                                        Label("Connect & Add SMB Share", systemImage: "externaldrive.badge.plus")
                                    }
                                }
                                .buttonStyle(.borderedProminent)
                                .disabled(localLibrary.isMountingSMB || smbServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                if let status = localLibrary.smbStatusMessage {
                                    Text(status)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                        }
                    } else if let status = localLibrary.smbStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsCard(title: "Import & Store Files on This Mac", systemImage: "square.and.arrow.down.on.square") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Copies selected files or album folders into your Managed Mac Music folder so they play without external drives attached.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    HStack(spacing: 10) {
                        Button {
                            importAudioToComputerStorage()
                        } label: {
                            Label("Import Files or Folders…", systemImage: "square.and.arrow.down.on.square")
                        }
                        .buttonStyle(.bordered)
                        .disabled(localLibrary.isImportingFiles)

                        if localLibrary.isImportingFiles {
                            ProgressView()
                                .controlSize(.small)
                        }

                        Spacer()

                        Button("Reveal Folder") {
                            NSWorkspace.shared.selectFile(
                                nil,
                                inFileViewerRootedAtPath: localLibrary.managedComputerStorageURL.path
                            )
                        }
                        .controlSize(.small)
                    }

                    if let status = localLibrary.storageStatusMessage {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: - 3. Navidrome

    private var navidromeSettingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            navidromeConnectionCard
            navidromeMetadataCard
            navidromeOfflineDownloadsCard
        }
    }

    private var navidromeConnectionCard: some View {
        SettingsCard(
            title: "Server Connection",
            systemImage: "server.rack",
            trailing: {
                HStack(spacing: 8) {
                    statusPill(
                        text: navidrome.isConnected ? "Connected" : (navidrome.isConnecting ? "Connecting…" : "Disconnected"),
                        color: navidrome.isConnected ? .green : (navidrome.isConnecting ? .orange : .secondary)
                    )

                    if navidrome.serverConfig != nil, !isEditingNavidromeConnection {
                        Button {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                isEditingNavidromeConnection = true
                            }
                        } label: {
                            Label("Edit…", systemImage: "pencil")
                        }
                        .controlSize(.small)
                        .help("Edit server URL, credentials, or streaming format")
                    }
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                if let cfg = navidrome.serverConfig, !isEditingNavidromeConnection {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 8) {
                                Text(cfg.name)
                                    .font(.headline)
                                statusPill(text: cfg.streamFormat.displayName, color: .accentColor)
                                if cfg.streamFormat != .raw, cfg.maxBitRateKbps > 0 {
                                    statusPill(text: "\(cfg.maxBitRateKbps) kbps", color: .secondary)
                                }
                            }

                            Text("\(cfg.username) · \(cfg.baseURL.absoluteString)")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)

                            Text(navidrome.serverStatusMessage)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()
                    }

                    if let err = navidrome.errorMessage {
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    Divider()

                    HStack(spacing: 10) {
                        if navidrome.isConnected {
                            Button {
                                Task { await navidrome.refreshCatalog() }
                            } label: {
                                Label(navidrome.isLoadingCatalog ? "Syncing…" : "Sync Now", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(navidrome.isLoadingCatalog)
                        } else {
                            Button("Reconnect & Sync") {
                                Task {
                                    await navidrome.connectAndSave(
                                        name: cfg.name,
                                        baseURLString: cfg.baseURL.absoluteString,
                                        username: cfg.username,
                                        password: "",
                                        streamFormat: cfg.streamFormat,
                                        maxBitRateKbps: cfg.maxBitRateKbps,
                                        engine: digitalEngine
                                    )
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(navidrome.isConnecting)
                        }

                        Spacer()

                        Button("Disconnect & Forget", role: .destructive) {
                            navidrome.disconnect(clearCredentials: true)
                            formServerName = "Navidrome"
                            formServerURL = ""
                            formUsername = ""
                            formPassword = ""
                            isEditingNavidromeConnection = true
                        }
                        .controlSize(.small)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            settingsField("Server Name") {
                                TextField("Home Navidrome", text: $formServerName)
                                    .textFieldStyle(.roundedBorder)
                            }
                            settingsField("Server URL") {
                                TextField("https://music.example.com", text: $formServerURL)
                                    .textFieldStyle(.roundedBorder)
                            }
                        }

                        HStack(spacing: 10) {
                            settingsField("Username") {
                                TextField("Username", text: $formUsername)
                                    .textFieldStyle(.roundedBorder)
                            }
                            settingsField("Password") {
                                SecureField(
                                    navidrome.serverConfig != nil ? "Saved locally (leave blank to keep)" : "Password",
                                    text: $formPassword
                                )
                                .textFieldStyle(.roundedBorder)
                            }
                        }

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text("Stream Format")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("Stream Format", selection: $formStreamFormat) {
                                    ForEach(NavidromeStreamFormat.allCases) { fmt in
                                        Text(fmt.displayName).tag(fmt)
                                    }
                                }
                                .labelsHidden()
                            }

                            if formStreamFormat != .raw {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Max Bitrate")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Picker("Max Bitrate", selection: $formMaxBitRate) {
                                        Text("Unlimited").tag(0)
                                        Text("320 kbps").tag(320)
                                        Text("256 kbps").tag(256)
                                        Text("192 kbps").tag(192)
                                        Text("128 kbps").tag(128)
                                    }
                                    .labelsHidden()
                                }
                            }
                        }

                        if let err = navidrome.errorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }

                        HStack(spacing: 10) {
                            Button {
                                Task {
                                    await navidrome.connectAndSave(
                                        name: formServerName,
                                        baseURLString: formServerURL,
                                        username: formUsername,
                                        password: formPassword,
                                        streamFormat: formStreamFormat,
                                        maxBitRateKbps: formMaxBitRate,
                                        engine: digitalEngine
                                    )
                                    if navidrome.isConnected {
                                        formPassword = ""
                                        isEditingNavidromeConnection = false
                                    }
                                }
                            } label: {
                                if navidrome.isConnecting {
                                    ProgressView()
                                        .controlSize(.small)
                                } else {
                                    Text("Connect & Sync")
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(navidrome.isConnecting)

                            if navidrome.serverConfig != nil {
                                Button("Cancel") {
                                    populateNavidromeFormFromConfig()
                                    isEditingNavidromeConnection = false
                                }

                                Spacer()

                                Button("Disconnect & Forget", role: .destructive) {
                                    navidrome.disconnect(clearCredentials: true)
                                    formServerName = "Navidrome"
                                    formServerURL = ""
                                    formUsername = ""
                                    formPassword = ""
                                }
                                .controlSize(.small)
                            }
                        }
                    }
                }
            }
        }
    }

    private var navidromeMetadataCard: some View {
        SettingsCard(title: "Metadata & Artwork Source", systemImage: "tag.circle") {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(NavidromeMetadataSource.allCases) { source in
                    SettingsRadioCard(
                        title: source.title,
                        description: source.summaryDescription,
                        isSelected: navidrome.metadataSource == source,
                        action: {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                navidrome.metadataSource = source
                            }
                        },
                        footer: { EmptyView() }
                    )
                }

                if navidrome.metadataSource == .navidrome {
                    VStack(alignment: .leading, spacing: 12) {
                        settingsToggleRow(
                            title: "Download CD disc artwork from MusicBrainz",
                            description: "Fetches only the aligned CD disc scan while keeping your Navidrome album info, track titles, and front cover untouched.",
                            isOn: $navidrome.downloadDiscArtworkInNavidromeMode
                        )

                        Divider()

                        settingsToggleRow(
                            title: "Cache Navidrome metadata & covers on this Mac",
                            description: "Keeps local copies for instant startup. Turn off to read metadata and cover art straight from your NAS with zero local cache files.",
                            isOn: $navidrome.cacheNavidromeMetadataToDisk
                        )

                        Divider()

                        HStack(spacing: 10) {
                            if didClearNavidromeCache {
                                Label("Local Navidrome cache cleared", systemImage: "checkmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Text("Remove cached Navidrome snapshots and covers from this Mac (keeps Local and Audio CD archives).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }

                            Spacer()

                            Button("Clear Cache", role: .destructive) {
                                navidrome.clearNavidromeDiskCache()
                                withAnimation {
                                    didClearNavidromeCache = true
                                }
                                Task {
                                    try? await Task.sleep(for: .seconds(2.5))
                                    await MainActor.run {
                                        withAnimation {
                                            didClearNavidromeCache = false
                                        }
                                    }
                                }
                            }
                            .controlSize(.small)
                        }
                    }
                    .padding(12)
                    .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
                    )
                    .padding(.top, 2)
                }
            }
        }
    }

    private var navidromeOfflineDownloadsCard: some View {
        let totalBytes = offlineDownloads.totalDownloadedBytes
        let formattedTotal = ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file)

        return SettingsCard(
            title: "Offline Downloads",
            systemImage: "arrow.down.circle.fill",
            trailing: {
                HStack(spacing: 8) {
                    Text("\(offlineDownloads.downloadedAlbums.count) albums · \(formattedTotal)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()

                    Button("Reveal") {
                        try? FileManager.default.createDirectory(
                            at: offlineDownloads.storageRootURL,
                            withIntermediateDirectories: true
                        )
                        NSWorkspace.shared.activateFileViewerSelecting([offlineDownloads.storageRootURL])
                    }
                    .controlSize(.small)

                    Button("Remove All", role: .destructive) {
                        offlineDownloads.removeAllDownloads()
                    }
                    .controlSize(.small)
                    .disabled(
                        offlineDownloads.downloadedTrackCount == 0
                            && offlineDownloads.activeTrackIDs.isEmpty
                            && offlineDownloads.queuedTrackIDs.isEmpty
                    )
                }
            }
        ) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Download Navidrome albums to this Mac for offline listening without modifying your server.")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                if let dlStatus = offlineDownloads.lastStatusMessage {
                    Text(dlStatus)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let dlError = offlineDownloads.lastErrorMessage {
                    Text(dlError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                if !offlineDownloads.downloadedAlbums.isEmpty {
                    Divider()
                    Text("Downloaded Albums (\(offlineDownloads.downloadedAlbums.count))")
                        .font(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(.secondary)

                    ScrollView {
                        VStack(spacing: 6) {
                            ForEach(offlineDownloads.downloadedAlbums) { summary in
                                let albumBytes = ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file)
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(summary.albumTitle)
                                            .font(.subheadline)
                                            .fontWeight(.medium)
                                            .lineLimit(1)
                                        Text("\(summary.albumArtist) · \(summary.trackCount) songs · \(albumBytes)")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }
                                    Spacer()
                                    Button("Remove", role: .destructive) {
                                        navidrome.removeAlbumDownload(summary.id)
                                    }
                                    .controlSize(.small)
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                    .frame(maxHeight: 160)
                }

                if !navidrome.albums.isEmpty {
                    Divider()
                    DisclosureGroup(
                        "Browse Server Albums to Download (\(navidrome.albums.count))",
                        isExpanded: $isOfflineBrowserExpanded
                    ) {
                        VStack(alignment: .leading, spacing: 8) {
                            TextField("Search albums or artists…", text: $navidromeAlbumFilter)
                                .textFieldStyle(.roundedBorder)

                            let filteredAlbums: [DigitalAlbum] = {
                                let q = navidromeAlbumFilter.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !q.isEmpty else { return navidrome.albums }
                                return navidrome.albums.filter {
                                    $0.title.localizedCaseInsensitiveContains(q) || $0.artist.localizedCaseInsensitiveContains(q)
                                }
                            }()

                            ScrollView {
                                LazyVStack(spacing: 6) {
                                    ForEach(filteredAlbums.prefix(100)) { album in
                                        offlineBrowserRow(for: album)
                                    }
                                }
                            }
                            .frame(height: 220)
                        }
                        .padding(.top, 8)
                    }
                } else if !navidrome.isConnected {
                    settingsEmptyState(
                        icon: "arrow.down.circle",
                        title: "Connect to Browse Server Albums",
                        subtitle: "Once connected above, you can pick albums here to store offline."
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func offlineBrowserRow(for album: DigitalAlbum) -> some View {
        let albumState = offlineDownloads.state(forAlbumID: album.id, tracks: album.tracks)
        HStack(spacing: 10) {
            if let img = navidrome.albumFrontCovers[album.id]
                ?? album.coverArtID.flatMap({ navidrome.coverArtImages[$0] })
            {
                Image(nsImage: img)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 32, height: 32)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                RoundedRectangle(cornerRadius: 4)
                    .fill(Color.secondary.opacity(0.15))
                    .frame(width: 32, height: 32)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(album.title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text("\(album.artist) · \(album.trackCount) tracks")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            switch albumState {
            case .downloaded(let bytes):
                Text(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Button("Remove", role: .destructive) {
                    navidrome.removeAlbumDownload(album.id)
                }
                .controlSize(.small)

            case .downloading(let completed, let total, _):
                Text("\(completed)/\(total)")
                    .font(.caption2)
                    .monospacedDigit()
                Button("Cancel") {
                    navidrome.cancelAlbumDownload(album)
                }
                .controlSize(.small)

            case .partiallyDownloaded(let count, let total, _):
                Button("Resume (\(count)/\(total))") {
                    navidrome.downloadAlbum(album)
                }
                .controlSize(.small)
                .disabled(!navidrome.isConnected)
                Button("Remove", role: .destructive) {
                    navidrome.removeAlbumDownload(album.id)
                }
                .controlSize(.small)

            case .notDownloaded:
                Button {
                    navidrome.downloadAlbum(album)
                } label: {
                    Label("Download", systemImage: "arrow.down.circle")
                }
                .controlSize(.small)
                .disabled(!navidrome.isConnected)
            }
        }
        .padding(.vertical, 2)
    }

    // MARK: - 4. Optical CD

    private var opticalCDSettingsContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            opticalDeckBackgroundCard

            SettingsCard(title: "Audio Engine Mode", systemImage: "memorychip") {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(OpticalEngineMode.allCases) { mode in
                        SettingsRadioCard(
                            title: mode.title,
                            description: mode.summaryDescription,
                            isSelected: playback.engineMode == mode,
                            action: {
                                withAnimation(.easeInOut(duration: 0.14)) {
                                    playback.engineMode = mode
                                }
                            },
                            footer: {
                                HStack(spacing: 14) {
                                    Label(mode.acousticProfileLabel, systemImage: "speaker.wave.2")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                    Label(mode.memoryFootprintLabel, systemImage: "memorychip")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        )
                    }
                }
            }

            SettingsCard(title: "Memory & Switching", systemImage: "arrow.left.arrow.right") {
                settingsToggleRow(
                    title: "Keep CD Cached in RAM While Playing Digital Library",
                    description: "Retains the cached Audio CD in Unified Memory (~650–750 MB) when switching to Local or Navidrome playback so returning to the CD Deck is instant.",
                    isOn: $playback.keepCDInRAMDuringDigital
                )
            }

            SettingsCard(
                title: "Direct Drive Hardware Control",
                systemImage: "opticaldiscdrive",
                trailing: {
                    statusPill(
                        text: playback.isHardwareControlAuthorized ? "Authorized" : "Setup Needed",
                        color: playback.isHardwareControlAuthorized ? .green : .orange
                    )
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        Image(systemName: playback.isHardwareControlAuthorized ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                            .font(.system(size: 18))
                            .foregroundStyle(playback.isHardwareControlAuthorized ? Color.green : Color.orange)

                        VStack(alignment: .leading, spacing: 2) {
                            Text(playback.isHardwareControlAuthorized
                                 ? "Direct /dev/rdiskX RPM & Raw Sector Access Active"
                                 : "One-Time Administrator Setup Required")
                                .font(.subheadline)
                                .fontWeight(.semibold)
                            Text("Allows iDigiPlayer to set drive spin speed (DKIOCCDSETSPEED) and spin the motor down to 0 RPM once RAM caching completes.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button {
                            playback.authorizeDirectDriveHardwareControl()
                        } label: {
                            Label(
                                playback.isHardwareControlAuthorized ? "Re-authorize…" : "Authorize…",
                                systemImage: "lock.open.rotation"
                            )
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(playback.isHardwareControlAuthorized ? .secondary : .accentColor)
                        .controlSize(.small)
                    }

                    DisclosureGroup("Kernel Hardware Diagnostics", isExpanded: $showHardwareDiagnostics) {
                        Text(playback.hardwareSpeedControlStatus)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(playback.needsHardwareAuthorization ? Color.orange : Color.primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                            .padding(.top, 4)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            SettingsCard(
                title: "Live Drive Telemetry",
                systemImage: "gauge.with.dots.needle.67percent",
                trailing: {
                    let isSilentCached = playback.isDriveSpunDown && playback.ramCacheProgress >= 1.0 && detector.isDiscDetected
                    statusPill(
                        text: isSilentCached
                            ? "0 RPM • Playing from RAM"
                            : (playback.isDriveSpunDown ? "Spun Down (0 RPM)" : "Spinning"),
                        color: playback.isDriveSpunDown ? .green : .orange
                    )
                }
            ) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("RAM Cache Progress")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Spacer()
                            Text("\(Int((playback.ramCacheProgress * 100.0).rounded()))% (\(playback.cachedTrackIDs.count) / \(detector.tracks.count) tracks)")
                                .font(.subheadline)
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        ProgressView(value: playback.ramCacheProgress, total: 1.0)
                            .progressViewStyle(.linear)
                    }

                    Divider()

                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 12) {
                        GridRow {
                            telemetryMetric(
                                label: "Active Disc",
                                value: detector.isDiscDetected ? detector.discTitle : "None"
                            )
                            telemetryMetric(
                                label: "Unified Memory Allocated",
                                value: playback.formattedRAMAllocatedMB
                            )
                        }
                        GridRow {
                            telemetryMetric(
                                label: "Current Read Throughput",
                                value: playback.formattedReadSpeed
                            )
                            telemetryMetric(
                                label: "Session Read Total",
                                value: String(
                                    format: "%.2f MB (%.1fx avg)",
                                    playback.totalDiscMBReadThisSession,
                                    playback.averageSessionSpeedX
                                )
                            )
                        }
                        if !playback.isDriveSpunDown {
                            GridRow {
                                telemetryMetric(
                                    label: "Drive Target Speed",
                                    value: playback.reportedHardwareSpeedKBps > 0
                                        ? String(format: "%.1fx", playback.reportedHardwareSpeedX)
                                        : "Unavailable"
                                )
                                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                            }
                        }
                    }
                }
            }
        }
        .task(id: opticalCustomImageRevision) {
            let rev = opticalCustomImageRevision
            customBackdropPreviewImage = await Task.detached(priority: .utility) {
                CustomBackdropImageStore.shared.loadImage(revision: rev, maxPixelSize: 600)
            }.value
        }
    }

    private var currentCustomBackdropColor: OpticalBackdropColor {
        OpticalBackdropColor(red: opticalCustomRed, green: opticalCustomGreen, blue: opticalCustomBlue)
    }

    private var customColorWheelBinding: Binding<Color> {
        Binding(
            get: { currentCustomBackdropColor.color },
            set: { newColor in
                let converted = OpticalBackdropColor(nsColor: NSColor(newColor))
                opticalCustomRed = converted.red
                opticalCustomGreen = converted.green
                opticalCustomBlue = converted.blue
            }
        )
    }

    private var opticalDeckBackgroundCard: some View {
        SettingsCard(
            title: "Deck Background",
            systemImage: "photo.on.rectangle.angled",
            trailing: {
                statusPill(text: opticalBackdropPreset.title, color: .accentColor)
            }
        ) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Customize the studio backdrop behind the Optical CD Deck. Animated themes use Core Animation layers and automatically pause when hidden or minimized.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                LazyVGrid(
                    columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4),
                    spacing: 10
                ) {
                    ForEach(OpticalDeckBackgroundPreset.allCases) { preset in
                        opticalBackgroundPreviewButton(for: preset)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: opticalBackdropPreset.systemImage)
                        .font(.caption)
                        .foregroundStyle(Color.accentColor)
                    Text(opticalBackdropPreset.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if opticalBackdropPreset == .albumRainfall {
                    let knownCoverCount = localLibrary.albums.count + navidrome.albums.count
                    if knownCoverCount == 0 && detector.albumFrontCover == nil && detector.discArtwork == nil {
                        settingsEmptyState(
                            icon: "square.stack.3d.down.right",
                            title: "No Library Artwork Found Yet",
                            subtitle: "Insert an Audio CD with online lookup enabled or add folders / Navidrome in Digital settings to populate falling covers."
                        )
                    }
                }

                if opticalBackdropPreset == .custom {
                    opticalCustomBackgroundControls
                }
            }
        }
    }

    @ViewBuilder
    private func opticalBackgroundPreviewButton(for preset: OpticalDeckBackgroundPreset) -> some View {
        let isSelected = (opticalBackdropPreset == preset)
        Button {
            withAnimation(.easeInOut(duration: 0.16)) {
                opticalBackdropPreset = preset
            }
        } label: {
            VStack(spacing: 6) {
                OpticalBackdropPresetPreviewTile(
                    preset: preset,
                    customMode: opticalCustomMode,
                    customColor: currentCustomBackdropColor,
                    customImage: customBackdropPreviewImage,
                    customImageFit: opticalCustomImageFit,
                    customImageDimming: opticalCustomImageDimming,
                    isChristmasTheme: christmasThemeEnabled
                )
                .frame(height: 86)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isSelected ? Color.accentColor : Color.primary.opacity(0.14),
                            lineWidth: isSelected ? 2 : 1
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.white, Color.accentColor)
                            .padding(5)
                    }
                }

                Text(preset.shortLabel)
                    .font(.caption2)
                    .fontWeight(isSelected ? .semibold : .medium)
                    .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var opticalCustomBackgroundControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("Custom Backdrop Type", selection: $opticalCustomMode) {
                ForEach(OpticalCustomBackgroundMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            if opticalCustomMode == .color {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ColorPicker(
                            "Background Color",
                            selection: customColorWheelBinding,
                            supportsOpacity: false
                        )
                        .font(.subheadline.weight(.medium))

                        Spacer()

                        Text(currentCustomBackdropColor.hexString)
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))

                        Button("Reset") {
                            let def = OpticalBackdropColor.defaultCustom
                            opticalCustomRed = def.red
                            opticalCustomGreen = def.green
                            opticalCustomBlue = def.blue
                        }
                        .controlSize(.small)
                    }

                    HStack(spacing: 8) {
                        Text("Quick Swatches:")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        ForEach(OpticalBackdropColor.curatedSwatches, id: \.name) { swatch in
                            let isCurrent = currentCustomBackdropColor == swatch.color
                            Button {
                                opticalCustomRed = swatch.color.red
                                opticalCustomGreen = swatch.color.green
                                opticalCustomBlue = swatch.color.blue
                            } label: {
                                Circle()
                                    .fill(swatch.color.color)
                                    .frame(width: 18, height: 18)
                                    .overlay(
                                        Circle()
                                            .strokeBorder(
                                                isCurrent ? Color.white : Color.primary.opacity(0.25),
                                                lineWidth: isCurrent ? 2 : 1
                                            )
                                    )
                            }
                            .buttonStyle(.plain)
                            .help(swatch.name)
                        }
                    }
                }
            } else {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        ZStack {
                            if let preview = customBackdropPreviewImage {
                                Image(nsImage: preview)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 84, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.15), lineWidth: 1)
                                    )
                            } else {
                                RoundedRectangle(cornerRadius: 6, style: .continuous)
                                    .fill(Color.secondary.opacity(0.08))
                                    .frame(width: 84, height: 56)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                                            .strokeBorder(
                                                isBackdropDropTargeted ? Color.accentColor : Color.secondary.opacity(0.35),
                                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                                            )
                                    )
                                    .overlay {
                                        Image(systemName: "photo.badge.plus")
                                            .font(.system(size: 18))
                                            .foregroundStyle(.secondary)
                                    }
                            }
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text(customBackdropPreviewImage != nil ? "Custom Backdrop Image Active" : "Upload or Drop an Image")
                                .font(.subheadline)
                                .fontWeight(.medium)
                            Text("Optimized and cached locally up to 2560 px (PNG, JPEG, HEIC, TIFF).")
                                .font(.caption2)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 8) {
                                Button("Choose Image…") {
                                    chooseCustomBackdropImage()
                                }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)

                                if customBackdropPreviewImage != nil {
                                    Button("Remove", role: .destructive) {
                                        CustomBackdropImageStore.shared.clearImage()
                                        customBackdropPreviewImage = nil
                                        customBackdropError = nil
                                    }
                                    .controlSize(.small)
                                }
                            }
                            .padding(.top, 2)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(isBackdropDropTargeted ? Color.accentColor.opacity(0.10) : Color.clear)
                    )
                    .onDrop(of: [.fileURL], isTargeted: $isBackdropDropTargeted) { providers in
                        handleDroppedBackdropProviders(providers)
                    }

                    if customBackdropPreviewImage != nil {
                        Divider()

                        HStack(spacing: 16) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("Scaling")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                Picker("Scaling", selection: $opticalCustomImageFit) {
                                    ForEach(OpticalCustomImageFitMode.allCases) { fit in
                                        Text(fit.title).tag(fit)
                                    }
                                }
                                .pickerStyle(.segmented)
                                .labelsHidden()
                                .frame(width: 130)
                            }

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text("Backdrop Dimming")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Text("\(Int((opticalCustomImageDimming * 100).rounded()))%")
                                        .font(.caption)
                                        .monospacedDigit()
                                        .foregroundStyle(.secondary)
                                }
                                Slider(value: $opticalCustomImageDimming, in: 0.0...0.85, step: 0.05)
                            }
                        }
                    }

                    if let customBackdropError {
                        Text(customBackdropError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .padding(12)
        .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.14), lineWidth: 1)
        )
    }

    private func chooseCustomBackdropImage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image]
        panel.prompt = "Use Backdrop"

        if panel.runModal() == .OK, let url = panel.url {
            importCustomBackdropImage(from: url)
        }
    }

    private func handleDroppedBackdropProviders(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
            let url: URL? = {
                if let data = item as? Data {
                    return URL(dataRepresentation: data, relativeTo: nil)
                }
                return item as? URL
            }()
            guard let url else { return }
            Task { @MainActor in
                importCustomBackdropImage(from: url)
            }
        }
        return true
    }

    private func importCustomBackdropImage(from url: URL) {
        customBackdropError = nil
        Task {
            let imported = await Task.detached(priority: .userInitiated) {
                CustomBackdropImageStore.shared.importImage(from: url)
            }.value

            await MainActor.run {
                if imported != nil {
                    opticalBackdropPreset = .custom
                    opticalCustomMode = .image
                } else {
                    customBackdropError = "Could not decode image from \"\(url.lastPathComponent)\". Try a PNG, JPEG, or HEIC file."
                }
            }
        }
    }

    // MARK: - Reusable Layout Helpers

    @ViewBuilder
    private func settingsToggleRow(title: String, description: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
    }

    @ViewBuilder
    private func storagePathRow(title: String, subtitle: String, url: URL, createIfMissing: Bool) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(url.path)
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }

            Spacer()

            Button("Reveal in Finder") {
                if createIfMissing {
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                }
                NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
            }
            .controlSize(.small)
        }
    }

    @ViewBuilder
    private func telemetryMetric(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func settingsEmptyState(icon: String, title: String, subtitle: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 18))
                .foregroundStyle(.secondary)
                .frame(width: 28, height: 28)
                .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline)
                    .fontWeight(.medium)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()
        }
        .padding(10)
        .background(Color.secondary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }

    @ViewBuilder
    private func statusPill(text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2)
            .fontWeight(.semibold)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    @ViewBuilder
    private func settingsField<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: - Actions

    private func chooseLocalMusicFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Music Folder"

        if panel.runModal() == .OK, let url = panel.url {
            localLibrary.addMusicFolder(url)
        }
    }

    private func importAudioToComputerStorage() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.prompt = "Store on This Mac"

        if panel.runModal() == .OK, !panel.urls.isEmpty {
            let selectedURLs = panel.urls
            Task {
                await localLibrary.importFilesToComputerStorage(from: selectedURLs)
            }
        }
    }

    private func populateNavidromeFormFromConfig() {
        guard let cfg = navidrome.serverConfig else { return }
        formServerName = cfg.name
        formServerURL = cfg.baseURL.absoluteString
        formUsername = cfg.username
        formStreamFormat = cfg.streamFormat
        formMaxBitRate = cfg.maxBitRateKbps
    }
}

// MARK: - Modular Settings Cards

private struct SettingsCard<Trailing: View, Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let trailing: () -> Trailing
    @ViewBuilder let content: () -> Content

    init(
        title: String,
        systemImage: String,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(title, systemImage: systemImage)
                    .font(.headline)
                Spacer()
                trailing()
            }

            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct SettingsRadioCard<Footer: View>: View {
    let title: String
    let description: String
    let isSelected: Bool
    let action: () -> Void
    @ViewBuilder let footer: () -> Footer

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? Color.accentColor : Color.secondary)
                    .font(.system(size: 14))
                    .padding(.top, 2)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title)
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.primary)
                        Spacer()
                        if isSelected {
                            Text("Active")
                                .font(.caption2)
                                .fontWeight(.semibold)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                    }

                    Text(description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)

                    footer()
                        .padding(.top, 2)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.08) : Color.secondary.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.35) : Color.primary.opacity(0.07), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

struct VisualizerSettingsView: View {
    @AppStorage("iDigiPlayer.visualizer.latencyMilliseconds") private var latency = 0.0
    @AppStorage("iDigiPlayer.rightWing.scopeGainDB") private var gain = 0.0
    @AppStorage("iDigiPlayer.rightWing.scopeWindowSeconds") private var windowSeconds = 0.04

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            Text("Visualizer Settings").font(.title2.bold())
            Text("Open from View → Visualizer Settings, or press ⌘? while the visualizer is open.")
                .font(.callout).foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                settingLabel("Latency adjustment", value: String(format: "%+.0f ms", latency))
                Slider(value: $latency, in: -100...250, step: 5)
                    .accessibilityLabel("Latency adjustment in milliseconds")
                Text("0 ms keeps automatic timing. Negative values show the wave earlier; positive values delay it. Advancing digital audio too far can make the trace stutter.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                settingLabel("Scope volume (gain)", value: String(format: "%+.1f dB", gain))
                Slider(value: $gain, in: -6...12, step: 0.5)
                    .accessibilityLabel("Scope gain in decibels")
                Text("Adjusts wave height without changing listening volume.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 8) {
                settingLabel("Time window", value: String(format: "%.0f ms", windowSeconds * 1000))
                Slider(value: $windowSeconds, in: 0.005...0.250, step: 0.005)
                    .accessibilityLabel("Oscilloscope time window")
                Text("How much audio is visible. Window and gain are shared with the CD deck scope.")
                    .font(.caption).foregroundStyle(.secondary)
            }

            HStack {
                Text("Changes apply live and are saved automatically.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Reset") {
                    latency = 0
                    gain = 0
                    windowSeconds = 0.04
                }
            }
        }
        .padding(24)
        .frame(width: 440)
    }

    private func settingLabel(_ label: String, value: String) -> some View {
        HStack {
            Text(label).fontWeight(.medium)
            Spacer()
            Text(value).monospacedDigit().foregroundStyle(.secondary)
        }
    }
}
