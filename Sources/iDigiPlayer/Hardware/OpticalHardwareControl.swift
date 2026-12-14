import Foundation
import AppKit
import IOKit
import Darwin

/// Result of attempting to open the raw optical BSD device node (`/dev/rdiskX`) and configure hardware spindle speed (`DKIOCCDSETSPEED`).
public struct OpticalHardwareSpeedResult: Equatable, Sendable {
    public let rawDeviceFD: Int32
    public let bsdMountFromPath: String
    public let rawDevicePath: String
    public let requestedSpeedKBps: UInt16
    public let reportedSpeedKBps: UInt16
    public let ioctlReturnCode: Int32
    public let ioctlErrno: Int32
    public let needsAuthorization: Bool
    public let statusDescription: String

    public static let idle = OpticalHardwareSpeedResult(
        rawDeviceFD: -1,
        bsdMountFromPath: "",
        rawDevicePath: "",
        requestedSpeedKBps: 0,
        reportedSpeedKBps: 0,
        ioctlReturnCode: 0,
        ioctlErrno: 0,
        needsAuthorization: !OpticalHardwareControl.isHelperInstalled(),
        statusDescription: OpticalHardwareControl.isHelperInstalled()
            ? "Direct hardware control authorized (waiting for disc)."
            : "Direct /dev/rdiskX hardware control not yet authorized (using standard cddafs speed)."
    )
}

/// Manages direct communication with the optical drive's raw BSD character device (`/dev/rdiskX`)
/// for `DKIOCCDSETSPEED`, `DKIOCCDGETSPEED`, raw `DKIOCCDREAD` sector extraction, and one-time authorization setup.
public enum OpticalHardwareControl {

    /// Path to the root-owned setuid helper installed by the One-Time Setup button.
    public static let helperInstallPath = "/Library/Application Support/iDigiPlayer/iDigiOpticalHelper"

    // MARK: - Darwin IOCDMediaBSDClient Constants

    /// `_IOWR('d', 96, dk_cd_read_t)` on 64-bit macOS (`sizeof(dk_cd_read_t) == 32`).
    public static let dkioccdread: UInt = 0xC0206460
    /// `_IOR('d', 99, UInt16)`
    public static let dkioccdgetspeed: UInt = 0x40026463
    /// `_IOW('d', 99, UInt16)`
    public static let dkioccdsetspeed: UInt = 0x80026463

    public static let kCDSectorAreaUser: UInt8 = 0x10
    public static let kCDSectorTypeCDDA: UInt8 = 0x01
    public static let kCDSectorSizeCDDA: Int = 2352
    public static let kCDSpeedMax: UInt16 = 0xFFFF

    /// Exact 64-bit Darwin layout of `dk_cd_read_t` from `<IOKit/storage/IOCDMediaBSDClient.h>`.
    private struct DKCDReadRequest {
        var offset: UInt64
        var sectorArea: UInt8
        var sectorType: UInt8
        var reserved0080: (UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var bufferLength: UInt32
        var buffer: UnsafeMutableRawPointer?
    }

    // MARK: - Helper Status & Device Node Resolution

    /// Returns `true` if the one-time privileged optical helper is installed with root setuid permissions (`04755`).
    public static func isHelperInstalled() -> Bool {
        var st = Darwin.stat()
        guard lstat(helperInstallPath, &st) == 0 else { return false }
        let isRootOwned = (st.st_uid == 0)
        let isSetuid = (st.st_mode & S_ISUID) != 0
        let isExecutable = (st.st_mode & S_IXOTH) != 0
        return isRootOwned && isSetuid && isExecutable
    }

    /// Resolves `statfs` -> `f_mntfromname` (e.g. `"/dev/disk4"`) and the corresponding raw character device
    /// path (`"/dev/rdisk4"`) and short BSD name (`"disk4"`) for a mounted `cddafs` track URL.
    public static func resolveCDDeviceNodes(forFileURL fileURL: URL) -> (mntFromPath: String, rawDevPath: String, shortBSDName: String)? {
        var st = statfs()
        guard statfs(fileURL.path, &st) == 0 else {
            return nil
        }
        let fstype = withUnsafePointer(to: &st.f_fstypename.0) { String(cString: $0) }
        guard fstype == "cddafs" else {
            return nil
        }

        let mntFrom = withUnsafePointer(to: &st.f_mntfromname.0) { String(cString: $0) }
        guard mntFrom.hasPrefix("/dev/") else {
            return nil
        }

        let shortName: String
        let rawDevPath: String
        if mntFrom.hasPrefix("/dev/rdisk") {
            rawDevPath = mntFrom
            shortName = String(mntFrom.dropFirst("/dev/r".count))
        } else if mntFrom.hasPrefix("/dev/disk") {
            let suffix = String(mntFrom.dropFirst("/dev/".count))
            shortName = suffix
            rawDevPath = "/dev/r" + suffix
        } else {
            return nil
        }

        return (mntFrom, rawDevPath, shortName)
    }

    /// Returns target speed in KB/s for the given optical engine mode.
    public static func targetSpeedKBps(for mode: OpticalEngineMode) -> UInt16 {
        switch mode {
        case .standard:
            return 706   // ~4x live stream
        case .hiFi:
            return 1764  // Request the discrete 10x tier; 1411 can round down to 4x.
        case .ultraHiFi:
            return kCDSpeedMax // 0xFFFF (65,535 KB/s) uncapped maximum physical RPM
        }
    }

    // MARK: - Open Raw Device & Apply DKIOCCDSETSPEED

    /// Opens the raw `/dev/rdiskX` node, applies `F_NOCACHE`, issues `DKIOCCDSETSPEED`, reads back `DKIOCCDGETSPEED`,
    /// logs every detail to the Xcode console, and returns the open `rawDeviceFD` so the caller can keep it open
    /// (preventing `IOCDStorageFamily` from reverting the speed on close) and perform raw `DKIOCCDREAD` sector reads.
    public static func openRawDeviceAndApplySpeed(
        forFileURL fileURL: URL,
        mode: OpticalEngineMode,
        existingRawFD: Int32 = -1,
        overrideSpeedKBps: UInt16? = nil,
        cachedDeviceNodes: (mntFromPath: String, rawDevPath: String, shortBSDName: String)? = nil
    ) -> OpticalHardwareSpeedResult {
        guard let nodes = cachedDeviceNodes ?? resolveCDDeviceNodes(forFileURL: fileURL) else {
            let msg = "Non-cddafs source (\(fileURL.lastPathComponent)) — hardware speed control bypassed."
            #if DEBUG
            print("[OpticalHardwareControl] \(msg)")
            #endif
            return OpticalHardwareSpeedResult(
                rawDeviceFD: -1,
                bsdMountFromPath: "",
                rawDevicePath: "",
                requestedSpeedKBps: 0,
                reportedSpeedKBps: 0,
                ioctlReturnCode: -1,
                ioctlErrno: 0,
                needsAuthorization: false,
                statusDescription: msg
            )
        }

        let requestedKBps = overrideSpeedKBps ?? targetSpeedKBps(for: mode)

        // If our setuid helper is installed, invoke it first so `/dev/rdiskX` permissions (0644) are unlocked
        // even when a CD was just ejected and re-inserted.
        // Existing descriptors already have access; never run the helper on a speed change.

        var fd = existingRawFD
        var openErrno: Int32 = 0
        if fd < 0 {
            fd = Darwin.open(nodes.rawDevPath, O_RDONLY | O_NONBLOCK)
            if fd < 0, Darwin.errno == EACCES, isHelperInstalled() {
                runInstalledHelper(shortBSDName: nodes.shortBSDName, speedKBps: requestedKBps)
                fd = Darwin.open(nodes.rawDevPath, O_RDONLY | O_NONBLOCK)
            }
            if fd < 0 {
                openErrno = Darwin.errno
            } else {
                _ = Darwin.fcntl(fd, F_NOCACHE, 1)
            }
        }

        if fd < 0 {
            let errName = errnoSymbolName(openErrno)
            let errDesc = String(cString: Darwin.strerror(openErrno))
            let needsAuth = (openErrno == EACCES || openErrno == EPERM)
            #if DEBUG
            let logMsg = "f_mntfromname=\(nodes.mntFromPath) -> raw=\(nodes.rawDevPath) | open() FAILED fd=-1 errno=\(openErrno) (\(errName): \(errDesc))"
            print("[OpticalHardwareControl] \(logMsg)")
            #endif

            let uiMsg: String
            if needsAuth {
                uiMsg = "Rejected on \(nodes.rawDevPath): open() failed with \(errName) (errno \(openErrno): \(errDesc)). Click 'Authorize Direct Drive Hardware Control' below."
            } else {
                uiMsg = "Failed on \(nodes.rawDevPath): open() returned errno \(openErrno) (\(errName): \(errDesc))."
            }

            return OpticalHardwareSpeedResult(
                rawDeviceFD: -1,
                bsdMountFromPath: nodes.mntFromPath,
                rawDevicePath: nodes.rawDevPath,
                requestedSpeedKBps: requestedKBps,
                reportedSpeedKBps: 0,
                ioctlReturnCode: -1,
                ioctlErrno: openErrno,
                needsAuthorization: needsAuth,
                statusDescription: uiMsg
            )
        }

        // Issue DKIOCCDSETSPEED on the raw character device (/dev/rdiskX)
        var setSpeedVal: UInt16 = requestedKBps
        let setRet = withUnsafeMutablePointer(to: &setSpeedVal) { ptr in
            Darwin.ioctl(fd, dkioccdsetspeed, ptr)
        }
        let setErrno: Int32 = (setRet == 0) ? 0 : Darwin.errno

        // Query DKIOCCDGETSPEED from the kernel / drive
        var getSpeedVal: UInt16 = 0
        let getRet = withUnsafeMutablePointer(to: &getSpeedVal) { ptr in
            Darwin.ioctl(fd, dkioccdgetspeed, ptr)
        }
        let getErrno: Int32 = (getRet == 0) ? 0 : Darwin.errno

        let reqLabel = requestedKBps == kCDSpeedMax
            ? "kCDSpeedMax (65535 KB/s)"
            : "\(requestedKBps) KB/s (\(String(format: "%.1fx", Double(requestedKBps) / 176.4)))"
        let repMult = Double(getSpeedVal) / 176.4

        if setRet == 0 {
            #if DEBUG
            let logMsg = "f_mntfromname=\(nodes.mntFromPath) -> raw=\(nodes.rawDevPath) | \(existingRawFD >= 0 ? "reuse" : "open()") fd=\(fd) OK | ioctl(DKIOCCDSETSPEED, \(reqLabel)) = 0 (OK) | ioctl(DKIOCCDGETSPEED) = \(getSpeedVal) KB/s (\(String(format: "%.1fx", repMult)), ret=\(getRet), errno=\(getErrno))"
            print("[OpticalHardwareControl] \(logMsg)")
            #else
            _ = getErrno
            #endif

            let uiMsg = String(
                format: "Accepted on %@ (fd %d): Set %@ — Drive reported %u KB/s (%.1fx)",
                nodes.rawDevPath,
                fd,
                reqLabel,
                getSpeedVal,
                repMult
            )
            return OpticalHardwareSpeedResult(
                rawDeviceFD: fd,
                bsdMountFromPath: nodes.mntFromPath,
                rawDevicePath: nodes.rawDevPath,
                requestedSpeedKBps: requestedKBps,
                reportedSpeedKBps: getSpeedVal,
                ioctlReturnCode: setRet,
                ioctlErrno: 0,
                needsAuthorization: false,
                statusDescription: uiMsg
            )
        } else {
            let errName = errnoSymbolName(setErrno)
            let errDesc = String(cString: Darwin.strerror(setErrno))
            #if DEBUG
            let logMsg = "f_mntfromname=\(nodes.mntFromPath) -> raw=\(nodes.rawDevPath) | \(existingRawFD >= 0 ? "reuse" : "open()") fd=\(fd) OK | ioctl(DKIOCCDSETSPEED, \(reqLabel)) FAILED ret=\(setRet) errno=\(setErrno) (\(errName): \(errDesc)) | DKIOCCDGETSPEED=\(getSpeedVal) KB/s"
            print("[OpticalHardwareControl] \(logMsg)")
            #endif

            let uiMsg = "Opened \(nodes.rawDevPath) (fd \(fd)), but ioctl(DKIOCCDSETSPEED) returned \(setRet) (errno \(setErrno) \(errName): \(errDesc)). Drive speed: \(getSpeedVal) KB/s (\(String(format: "%.1fx", repMult)))."
            return OpticalHardwareSpeedResult(
                rawDeviceFD: fd,
                bsdMountFromPath: nodes.mntFromPath,
                rawDevicePath: nodes.rawDevPath,
                requestedSpeedKBps: requestedKBps,
                reportedSpeedKBps: getSpeedVal,
                ioctlReturnCode: setRet,
                ioctlErrno: setErrno,
                needsAuthorization: (setErrno == EACCES || setErrno == EPERM),
                statusDescription: uiMsg
            )
        }
    }

    // MARK: - Direct Raw CD-DA Sector Burst Read (DKIOCCDREAD)

    /// Queries the IOKit `IOCDMedia` registry entry for `shortBSDName` (e.g. `"disk4"`) and extracts
    /// the exact hardware LBA start sector (`CDConvertMSFToLBA(p)`) for each audio track number.
    public static func readIOCDMediaTrackStartLBAs(shortBSDName: String) -> [Int: Int] {
        guard !shortBSDName.isEmpty,
              let match = IOBSDNameMatching(kIOMainPortDefault, 0, shortBSDName)
        else {
            return [:]
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, match)
        guard service != 0 else { return [:] }
        defer { IOObjectRelease(service) }

        guard let cfProp = IORegistryEntryCreateCFProperty(service, "TOC" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue(),
              let tocData = cfProp as? Data,
              tocData.count >= 4
        else {
            return [:]
        }

        // CDTOC header: UInt16 length (big-endian), UInt8 sessionFirst, UInt8 sessionLast, followed by 11-byte CDTOCDescriptors
        var trackLBAs: [Int: Int] = [:]
        tocData.withUnsafeBytes { rawBuf in
            guard let bytes = rawBuf.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            let descriptorBytes = tocData.count - 4
            let descriptorCount = descriptorBytes / 11
            for i in 0..<descriptorCount {
                let offset = 4 + (i * 11)
                let adrAndControl = bytes[offset + 1]
                let adr = (adrAndControl >> 4) & 0x0F
                let point = Int(bytes[offset + 3])
                // Track descriptors have ADR == 1 and point in 1...99
                if adr == 1 && (1...99).contains(point) {
                    let pMin = Int(bytes[offset + 8])
                    let pSec = Int(bytes[offset + 9])
                    let pFrm = Int(bytes[offset + 10])
                    let lba = (((pMin * 60) + pSec) * 75) + pFrm - 150
                    if lba >= 0 {
                        trackLBAs[point] = lba
                    }
                }
            }
        }
        return trackLBAs
    }

    /// Reads `sectorCount` Red Book CD-DA sectors (`2352` bytes/sector = `588` stereo frames/sector)
    /// starting at `startSector` directly from `/dev/rdiskX` via `DKIOCCDREAD`, bypassing `cddafs` VFS overhead.
    public static let maximumRawReadSectors = 25

    public static func readRawCDDASectors(
        rawFD: Int32,
        startSector: Int,
        sectorCount: Int
    ) -> (data: Data, framesRead: Int)? {
        guard rawFD >= 0, startSector >= 0, sectorCount > 0, sectorCount <= maximumRawReadSectors else { return nil }
        let byteLength = sectorCount * kCDSectorSizeCDDA
        var bufferData = Data(count: byteLength)

        let ioctlResult: (ret: Int32, actualBytes: Int) = bufferData.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return (-1, 0) }
            var req = DKCDReadRequest(
                offset: UInt64(startSector) * UInt64(kCDSectorSizeCDDA),
                sectorArea: kCDSectorAreaUser,
                sectorType: kCDSectorTypeCDDA,
                bufferLength: UInt32(byteLength),
                buffer: baseAddress
            )
            let ret = withUnsafeMutablePointer(to: &req) { ptr in
                Darwin.ioctl(rawFD, dkioccdread, ptr)
            }
            return (ret, Int(req.bufferLength))
        }

        guard ioctlResult.ret == 0, ioctlResult.actualBytes > 0 else {
            return nil
        }

        let validBytes = min(byteLength, ioctlResult.actualBytes)
        let framesRead = validBytes / 4
        guard framesRead > 0 else { return nil }
        if validBytes < bufferData.count {
            bufferData.removeSubrange(validBytes..<bufferData.count)
        }
        return (bufferData, framesRead)
    }

    // MARK: - One-Time Password Authorization Setup

    /// Locates the precompiled universal `iDigiOpticalHelper` binary bundled inside `iDigiPlayer.app`
    /// so end users never need Xcode or Command Line Tools installed to authorize direct drive access.
    public static func bundledHelperBinaryURL() -> URL? {
        let fm = FileManager.default
        let candidates: [URL?] = [
            Bundle.main.url(forAuxiliaryExecutable: "iDigiOpticalHelper"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/iDigiOpticalHelper", isDirectory: false),
            Bundle.main.resourceURL?.appendingPathComponent("iDigiOpticalHelper", isDirectory: false)
        ]
        for candidate in candidates.compactMap({ $0 }) {
            if fm.isExecutableFile(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    private static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Prompts the user once for macOS administrator credentials to:
    /// 1. Add the local user to the `operator` group, and
    /// 2. Install `/Library/Application Support/iDigiPlayer/iDigiOpticalHelper` (`root:wheel`, mode `04755`)
    ///    using the precompiled universal helper bundled in the app (falling back to runtime compilation
    ///    only in unbundled development builds), which validates `IOCDMedia` nodes via `IOKit` and unlocks
    ///    `/dev/rdiskX` on any future CD insertion without ever prompting for a password again.
    @MainActor
    public static func authorizeDirectHardwareControl(activeTrackURL: URL?, mode: OpticalEngineMode) -> (success: Bool, message: String) {
        let fm = FileManager.default
        var tempDir: URL?
        let helperSourceURL: URL

        if let bundledURL = bundledHelperBinaryURL() {
            helperSourceURL = bundledURL
        } else {
            let dir = fm.temporaryDirectory.appendingPathComponent("iDigiOpticalSetup-\(UUID().uuidString)", isDirectory: true)
            do {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            } catch {
                return (false, "Failed to prepare temporary build directory: \(error.localizedDescription)")
            }
            tempDir = dir

            let cSourceURL = dir.appendingPathComponent("iDigiOpticalHelper.c")
            let compiledBinURL = dir.appendingPathComponent("iDigiOpticalHelper")
            if let compileError = compileHelperBinary(cSourceURL: cSourceURL, outputBinaryURL: compiledBinURL) {
                try? fm.removeItem(at: dir)
                return (false, compileError)
            }
            helperSourceURL = compiledBinURL
        }
        defer {
            if let tempDir {
                try? fm.removeItem(at: tempDir)
            }
        }

        // Determine if an optical disc is currently mounted so we can unlock it in the same one-time command
        var immediateUnlockCmd = ""
        if let activeURL = activeTrackURL,
           let nodes = resolveCDDeviceNodes(forFileURL: activeURL) {
            immediateUnlockCmd = " && \(shellSingleQuoted(helperInstallPath)) \(shellSingleQuoted(nodes.shortBSDName))"
        }

        let userName = NSUserName()
        guard !userName.isEmpty else {
            return (false, "Unable to determine local macOS username for hardware authorization.")
        }
        let shellCmd = [
            "/bin/mkdir -p '/Library/Application Support/iDigiPlayer'",
            "/usr/bin/install -o root -g wheel -m 4755 \(shellSingleQuoted(helperSourceURL.path)) \(shellSingleQuoted(helperInstallPath))",
            "/usr/sbin/dseditgroup -o edit -a \(shellSingleQuoted(userName)) -t user operator"
        ].joined(separator: " && ") + immediateUnlockCmd

        let escapedForAppleScript = shellCmd
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        let appleScriptSource = "do shell script \"\(escapedForAppleScript)\" with administrator privileges"
        var errorDict: NSDictionary?
        if let script = NSAppleScript(source: appleScriptSource) {
            _ = script.executeAndReturnError(&errorDict)
        } else {
            return (false, "Failed to initialize NSAppleScript authorization prompt.")
        }

        if let err = errorDict {
            #if DEBUG
            let errNum = err[NSAppleScript.errorNumber] as? Int ?? -1
            let errMsg = err[NSAppleScript.errorMessage] as? String ?? "Authorization canceled."
            print("[OpticalHardwareControl] Authorization failed (\(errNum)): \(errMsg)")
            #else
            let errMsg = err[NSAppleScript.errorMessage] as? String ?? "Authorization canceled."
            #endif
            return (false, "Authorization was not completed (\(errMsg)).")
        }

        let installed = isHelperInstalled()
        #if DEBUG
        print("[OpticalHardwareControl] One-Time Hardware Authorization succeeded (helper installed=\(installed)).")
        #endif
        return (
            installed,
            installed
                ? "Direct hardware control authorized permanently. /dev/rdiskX access and DKIOCCDSETSPEED are now unlocked."
                : "Command completed, but helper binary was not verified at \(helperInstallPath)."
        )
    }

    // MARK: - Internal Helper Invocation & C Source

    /// Compiles `iDigiOpticalHelper` from its embedded C source using `/usr/bin/clang`.
    /// Returns `nil` on success, or an error description on failure.
    public static func compileHelperBinary(cSourceURL: URL, outputBinaryURL: URL) -> String? {
        do {
            try helperCSourceCode.write(to: cSourceURL, atomically: true, encoding: .utf8)
        } catch {
            return "Failed to write helper source: \(error.localizedDescription)"
        }

        let compileProc = Process()
        compileProc.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        compileProc.arguments = [
            "-O2",
            "-Wall",
            "-Werror",
            "-framework", "IOKit",
            "-framework", "CoreFoundation",
            cSourceURL.path,
            "-o", outputBinaryURL.path
        ]
        let compileErrPipe = Pipe()
        compileProc.standardError = compileErrPipe
        do {
            try compileProc.run()
            compileProc.waitUntilExit()
            if compileProc.terminationStatus != 0 {
                let errData = compileErrPipe.fileHandleForReading.readDataToEndOfFile()
                let errStr = String(data: errData, encoding: .utf8) ?? "clang exit \(compileProc.terminationStatus)"
                return "Helper compilation failed: \(errStr)"
            }
            return nil
        } catch {
            return "Failed to run /usr/bin/clang: \(error.localizedDescription)"
        }
    }

    private static func runInstalledHelper(shortBSDName: String, speedKBps: UInt16) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: helperInstallPath)
        proc.arguments = [shortBSDName] // Unlock only; the owning descriptor sets speed once.
        let outPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = outPipe
        do {
            try proc.run()
            proc.waitUntilExit()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            #if DEBUG
            if let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               !text.isEmpty {
                print("[iDigiOpticalHelper] \(text)")
            }
            #else
            _ = data
            #endif
        } catch {
            #if DEBUG
            print("[OpticalHardwareControl] Failed to run iDigiOpticalHelper: \(error.localizedDescription)")
            #endif
        }
    }

    private static func errnoSymbolName(_ code: Int32) -> String {
        switch code {
        case EACCES: return "EACCES"
        case EPERM: return "EPERM"
        case EBUSY: return "EBUSY"
        case ENOTTY: return "ENOTTY"
        case ENOENT: return "ENOENT"
        case EINVAL: return "EINVAL"
        case EIO: return "EIO"
        default: return "ERRNO_\(code)"
        }
    }

    /// Minimal, zero-telemetry C source for `iDigiOpticalHelper`.
    /// Verifies via IOKit that the target `diskN` is strictly an `IOCDMedia` optical disc before unlocking `/dev/rdiskN`
    /// and applying `DKIOCCDSETSPEED`.
    private static let helperCSourceCode: String = """
    #include <stdio.h>
    #include <stdlib.h>
    #include <stdint.h>
    #include <string.h>
    #include <ctype.h>
    #include <unistd.h>
    #include <fcntl.h>
    #include <errno.h>
    #include <sys/stat.h>
    #include <sys/ioctl.h>
    #include <CoreFoundation/CoreFoundation.h>
    #include <IOKit/IOKitLib.h>
    #include <IOKit/storage/IOCDMedia.h>
    #include <IOKit/storage/IOCDMediaBSDClient.h>

    static int is_valid_disk_name(const char *name) {
        if (!name || strncmp(name, "disk", 4) != 0) return 0;
        const char *p = name + 4;
        if (*p == '\\0') return 0;
        while (*p) {
            if (!isdigit((unsigned char)*p)) return 0;
            p++;
        }
        return 1;
    }

    static int is_optical_cd_media(const char *bsd_name) {
        CFMutableDictionaryRef match = IOBSDNameMatching(kIOMainPortDefault, 0, bsd_name);
        if (!match) return 0;
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, match);
        if (!service) return 0;
        int is_cd = IOObjectConformsTo(service, kIOCDMediaClass) ? 1 : 0;
        IOObjectRelease(service);
        return is_cd;
    }

    int main(int argc, char *argv[]) {
        if (argc < 2) {
            fprintf(stderr, "usage: iDigiOpticalHelper diskN [speed_kbps]\\n");
            return 1;
        }
        const char *arg = argv[1];
        if (strncmp(arg, "/dev/rdisk", 10) == 0) {
            arg += 6;
        } else if (strncmp(arg, "/dev/disk", 9) == 0) {
            arg += 5;
        } else if (strncmp(arg, "rdisk", 5) == 0) {
            arg += 1;
        }

        if (!is_valid_disk_name(arg)) {
            fprintf(stderr, "Rejected invalid BSD disk identifier: %s\\n", argv[1]);
            return 2;
        }

        if (!is_optical_cd_media(arg)) {
            fprintf(stderr, "Rejected non-IOCDMedia device: %s\\n", arg);
            return 3;
        }

        setuid(0);
        seteuid(0);

        char raw_path[64];
        char blk_path[64];
        snprintf(raw_path, sizeof(raw_path), "/dev/r%s", arg);
        snprintf(blk_path, sizeof(blk_path), "/dev/%s", arg);

        chmod(raw_path, 0644);
        chmod(blk_path, 0644);

        if (argc >= 3) {
            long req = strtol(argv[2], NULL, 10);
            uint16_t speed = (req <= 0 || req > 0xFFFF) ? 0xFFFF : (uint16_t)req;
            int fd = open(raw_path, O_RDONLY | O_NONBLOCK);
            if (fd >= 0) {
                int sret = ioctl(fd, DKIOCCDSETSPEED, &speed);
                int serr = (sret == 0) ? 0 : errno;
                uint16_t actual = 0;
                int gret = ioctl(fd, DKIOCCDGETSPEED, &actual);
                close(fd);
                printf("Unlocked %s (0644) | DKIOCCDSETSPEED(%u)=%d (errno=%d) | DKIOCCDGETSPEED=%u (ret=%d)\\n",
                       raw_path, (unsigned)speed, sret, serr, (unsigned)actual, gret);
            } else {
                printf("Unlocked %s (0644), but open failed errno=%d (%s)\\n", raw_path, errno, strerror(errno));
            }
        } else {
            printf("Unlocked %s (0644)\\n", raw_path);
        }
        return 0;
    }
    """
}

/// Serializes app-owned metadata probes against active cache workers.
/// Mount/unmount notifications remain enabled; no polling is introduced.
enum OpticalIngestAccess {
    private static let lock = NSRecursiveLock()
    nonisolated(unsafe) private static var workers = 0

    static func begin() { lock.lock(); workers += 1; lock.unlock() }
    static let didBecomeIdle = Notification.Name("iDigiPlayer.opticalIngestIdle")

    static func end() {
        lock.lock()
        workers -= 1
        let idle = workers == 0
        lock.unlock()
        if idle {
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: didBecomeIdle, object: nil)
            }
        }
    }
    static var isActive: Bool { lock.lock(); defer { lock.unlock() }; return workers > 0 }

    static func metadata<T>(_ body: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard workers == 0 else { return nil }
        return body()
    }
}
