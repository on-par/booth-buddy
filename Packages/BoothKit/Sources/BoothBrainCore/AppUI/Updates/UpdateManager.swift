// Native auto-updater (Apple frameworks only). Reads the public GitHub releases list, offers the highest version that
// ships a BoothBrain-*.dmg, and installs it only when the operator clicks Install & Restart.
// Booth safety rule: never restart on its own. A check only ever shows a banner.
// Install: download (allowlisted GitHub https hosts only) -> optional SHA-256 check -> read-only mount ->
// codesign + Developer ID team + Gatekeeper checks -> stage beside the installed app -> a detached /bin/sh helper
// waits for this process to exit, swaps the bundle (old one kept until the swap succeeds) and relaunches.
import Foundation
import AppKit
import CryptoKit

public struct UpdateRelease: Equatable, Sendable {
    public let tag: String
    public let version: AppVersion
    public let dmgURL: URL
    public let sha256URL: URL?
}

/// One failure: `step` + `detail` go to the log, `message` is shown to the operator.
struct UpdateFailure: Error {
    let step: String
    let detail: String
    let message: String
}

@MainActor
public final class UpdateManager: ObservableObject {
    public static let shared = UpdateManager()

    public enum Phase: Equatable {
        case idle, checking, upToDate
        case checkFailed(String)
        case downloading, verifying, restarting
        case installFailed(String)
    }

    @Published public private(set) var phase: Phase = .idle
    @Published public private(set) var available: UpdateRelease?
    @Published public private(set) var lastChecked: Date?
    /// Tag the operator dismissed; the banner stays hidden for that tag (a newer one shows again).
    @Published public var dismissedTag: String?

    public let currentVersion = AppVersion.current
    public var currentVersionText: String {
        currentVersion?.description
            ?? (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "unknown"
    }

    private let log = Log("Updates")
    private var launchCheckScheduled = false

    public init() {}

    public var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .verifying, .restarting: return true
        default: return false
        }
    }

    public var isInstalling: Bool {
        switch phase {
        case .downloading, .verifying, .restarting: return true
        default: return false
        }
    }

    /// The main-window pill: an update the operator has not dismissed, or an install in progress / failed.
    public var showsBanner: Bool {
        guard let a = available else { return false }
        if isInstalling { return true }
        if case .installFailed = phase { return true }
        return dismissedTag != a.tag
    }

    /// One background check ~5 s after launch. Never blocks launch, never installs.
    public func scheduleLaunchCheck() {
        guard !launchCheckScheduled else { return }
        launchCheckScheduled = true
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            await self?.check()
        }
    }

    /// "Check for Updates..." (app menu and Settings > General).
    public func checkForUpdates() {
        Task { await check() }
    }

    public func dismissBanner() {
        dismissedTag = available?.tag
        if case .installFailed = phase { phase = .idle }
    }

    private func check() async {
        guard !isBusy else { return }
        phase = .checking
        do {
            let best = try await UpdateInstaller.latestRelease()
            lastChecked = Date()
            guard let current = currentVersion else {
                throw UpdateFailure(step: "version", detail: "current_unparsed",
                                    message: "This build has no readable version, so updates cannot be compared.")
            }
            if let best, best.version > current {
                if available?.tag != best.tag { log.info("update available tag=\(best.tag) current=\(current)") }
                available = best
            } else {
                available = nil
            }
            phase = available == nil ? .upToDate : .idle
        } catch let f as UpdateFailure {
            log.warn("update check failed step=\(f.step) detail=\(f.detail)")
            phase = .checkFailed(f.message)
        } catch {
            log.warn("update check failed error=\(errorCode(error))")
            phase = .checkFailed("Could not reach GitHub to check for updates.")
        }
    }

    /// Install & Restart. The caller has already shown the restart confirmation when anything live is connected.
    public func installAndRestart() {
        guard let release = available, !isBusy else { return }
        phase = .downloading
        Task {
            do {
                let staged = try await UpdateInstaller.prepare(release) { p in self.phase = p }
                try UpdateInstaller.launchSwapHelper(stagedApp: staged, tag: release.tag)
                phase = .restarting
                log.info("update staged tag=\(release.tag); quitting for swap")
                NSApp.terminate(nil)
            } catch let f as UpdateFailure {
                log.warn("update install failed tag=\(release.tag) step=\(f.step) detail=\(f.detail)")
                phase = .installFailed(f.message)
            } catch {
                log.warn("update install failed tag=\(release.tag) error=\(errorCode(error))")
                phase = .installFailed("The update could not be installed. Booth Brain was not changed.")
            }
        }
    }
}

/// The non-UI steps. Every subprocess runs from an argument array, never a shell string built from release data.
enum UpdateInstaller {
    static let releasesURL = URL(string: "https://api.github.com/repos/on-par/booth-buddy/releases?per_page=10")!
    static let allowedDownloadHosts: Set<String> = ["github.com", "objects.githubusercontent.com", "release-assets.githubusercontent.com"]
    static let teamIdentifier = "Q7LB49TPBS"
    static let authority = "Developer ID Application: On PAR Dev, LLC (Q7LB49TPBS)"
    static let stagedName = ".BoothBrain-update.app"
    static let backupName = ".BoothBrain-previous.app"
    private static let log = Log("Updates")

    static func isAllowedDownload(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && allowedDownloadHosts.contains(url.host?.lowercased() ?? "")
    }

    // MARK: Check

    private struct GHAsset: Decodable {
        let name: String
        let browser_download_url: URL
    }

    private struct GHRelease: Decodable {
        let tag_name: String
        let draft: Bool
        let assets: [GHAsset]
    }

    static func latestRelease() async throws -> UpdateRelease? {
        var req = URLRequest(url: releasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("BoothBrain-Updater", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200 else {
            throw UpdateFailure(step: "releases", detail: "http=\(status)",
                                message: status == 403 || status == 429
                                    ? "GitHub is rate limiting update checks. Try again later."
                                    : "GitHub did not return the release list (HTTP \(status)).")
        }
        let releases: [GHRelease]
        do { releases = try JSONDecoder().decode([GHRelease].self, from: data) } catch {
            throw UpdateFailure(step: "releases", detail: "decode \(errorCode(error))",
                                message: "The GitHub release list could not be read.")
        }
        return pick(releases)
    }

    /// Highest semver tag (pre-releases included, drafts ignored) that ships a BoothBrain-*.dmg.
    private static func pick(_ releases: [GHRelease]) -> UpdateRelease? {
        releases.filter { !$0.draft }.compactMap { r -> UpdateRelease? in
            guard let v = AppVersion(r.tag_name),
                  let dmg = r.assets.first(where: { $0.name.hasPrefix("BoothBrain-") && $0.name.hasSuffix(".dmg") }),
                  isAllowedDownload(dmg.browser_download_url) else { return nil }
            let sha = r.assets.first { $0.name == dmg.name + ".sha256" }
                ?? r.assets.first { $0.name.hasPrefix("BoothBrain-") && $0.name.hasSuffix(".sha256") }
            if let sha, !isAllowedDownload(sha.browser_download_url) {
                log.warn("release skipped tag=\(r.tag_name) reason=sha256_host")
                return nil
            }
            return UpdateRelease(tag: r.tag_name, version: v, dmgURL: dmg.browser_download_url,
                                 sha256URL: sha?.browser_download_url)
        }
        .max { $0.version < $1.version }
    }

    // MARK: Prepare (download, verify, stage)

    /// Returns the staged, verified app beside the installed bundle.
    static func prepare(_ release: UpdateRelease, phase: @escaping @MainActor (UpdateManager.Phase) -> Void) async throws -> URL {
        let installed = Bundle.main.bundleURL.standardizedFileURL
        let parent = installed.deletingLastPathComponent()
        guard installed.pathExtension == "app" else {
            throw UpdateFailure(step: "precheck", detail: "not_app_bundle",
                                message: "Booth Brain is not running from an app bundle, so it cannot update itself.")
        }
        guard !installed.path.contains("/AppTranslocation/"),
              FileManager.default.isWritableFile(atPath: parent.path) else {
            throw UpdateFailure(step: "precheck", detail: "not_writable",
                                message: "Booth Brain cannot replace itself in this folder. Move it to Applications and try again.")
        }

        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("BoothBrainUpdate-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { discard(work, "work_dir") }

        await phase(.downloading)
        let dmg = work.appendingPathComponent("update.dmg")
        try await download(release.dmgURL, to: dmg, what: "dmg")
        if let shaURL = release.sha256URL {
            let shaFile = work.appendingPathComponent("update.dmg.sha256")
            try await download(shaURL, to: shaFile, what: "sha256")
            try verifySHA256(dmg: dmg, shaFile: shaFile)
        } else {
            log.info("update has no sha256 asset tag=\(release.tag); relying on code signature checks")
        }

        await phase(.verifying)
        let mount = try await attach(dmg, mountRoot: work)
        do {
            let staged = try await verifyAndStage(mountPoint: mount, installed: installed, release: release)
            await detach(mount)
            return staged
        } catch {
            await detach(mount)
            throw error
        }
    }

    /// Rejects any redirect that leaves the allowed GitHub hosts.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            guard let url = request.url, UpdateInstaller.isAllowedDownload(url) else {
                UpdateInstaller.log.warn("update redirect refused host=\(request.url?.host ?? "none")")
                return nil
            }
            return request
        }
    }

    private static func download(_ url: URL, to dest: URL, what: String) async throws {
        guard isAllowedDownload(url) else {
            throw UpdateFailure(step: "download", detail: "\(what) host_refused",
                                message: "The update is not hosted on GitHub, so it was not downloaded.")
        }
        let session = URLSession(configuration: .ephemeral, delegate: RedirectGuard(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let tmp: URL, response: URLResponse
        do {
            (tmp, response) = try await session.download(for: URLRequest(url: url, timeoutInterval: 120))
        } catch {
            throw UpdateFailure(step: "download", detail: "\(what) \(errorCode(error))",
                                message: "The update download failed. Check the internet connection and try again.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? -1
        guard status == 200, let final = response.url, isAllowedDownload(final) else {
            discard(tmp, "download_tmp")
            throw UpdateFailure(step: "download", detail: "\(what) http=\(status)",
                                message: (300..<400).contains(status)
                                    ? "The update download was redirected away from GitHub, so it was stopped."
                                    : "The update download failed (HTTP \(status)).")
        }
        do { try FileManager.default.moveItem(at: tmp, to: dest) } catch {
            throw UpdateFailure(step: "download", detail: "\(what) move \(errorCode(error))",
                                message: "The downloaded update could not be saved.")
        }
    }

    private static func verifySHA256(dmg: URL, shaFile: URL) throws {
        let text: String
        do { text = try String(contentsOf: shaFile, encoding: .utf8) } catch {
            throw UpdateFailure(step: "sha256", detail: "read \(errorCode(error))", message: "The update checksum could not be read.")
        }
        let expected = text.split(whereSeparator: \.isWhitespace).first.map { $0.lowercased() } ?? ""
        guard expected.count == 64, expected.allSatisfy(\.isHexDigit) else {
            throw UpdateFailure(step: "sha256", detail: "malformed", message: "The update checksum file is not valid.")
        }
        let handle: FileHandle
        do { handle = try FileHandle(forReadingFrom: dmg) } catch {
            throw UpdateFailure(step: "sha256", detail: "open \(errorCode(error))", message: "The downloaded update could not be read.")
        }
        defer { close(handle, "dmg") }
        var hasher = SHA256()
        while true {
            let chunk: Data?
            do { chunk = try handle.read(upToCount: 1 << 20) } catch {
                throw UpdateFailure(step: "sha256", detail: "read \(errorCode(error))", message: "The downloaded update could not be read.")
            }
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        let actual = hasher.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == expected else {
            throw UpdateFailure(step: "sha256", detail: "mismatch",
                                message: "The downloaded update does not match its checksum. Nothing was installed.")
        }
    }

    private static func attach(_ dmg: URL, mountRoot: URL) async throws -> URL {
        let r = try await run("/usr/bin/hdiutil",
                              ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountrandom", mountRoot.path, "-plist", dmg.path])
        guard r.status == 0 else {
            throw UpdateFailure(step: "hdiutil_attach", detail: "exit=\(r.status)", message: "The update disk image could not be opened.")
        }
        let plist: [String: Any]?
        do { plist = try PropertyListSerialization.propertyList(from: r.stdout, format: nil) as? [String: Any] } catch {
            throw UpdateFailure(step: "hdiutil_attach", detail: "plist \(errorCode(error))",
                                message: "The update disk image could not be opened.")
        }
        let entities = plist?["system-entities"] as? [[String: Any]] ?? []
        guard let path = entities.compactMap({ $0["mount-point"] as? String }).first else {
            throw UpdateFailure(step: "hdiutil_attach", detail: "no_mount_point", message: "The update disk image could not be opened.")
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    private static func detach(_ mount: URL) async {
        do {
            var r = try await run("/usr/bin/hdiutil", ["detach", mount.path])
            if r.status != 0 { r = try await run("/usr/bin/hdiutil", ["detach", "-force", mount.path]) }
            if r.status != 0 { log.warn("update detach failed exit=\(r.status)") }
        } catch {
            log.warn("update detach failed error=\(errorCode(error))")
        }
    }

    private static func verifyAndStage(mountPoint: URL, installed: URL, release: UpdateRelease) async throws -> URL {
        let fm = FileManager.default
        let app = mountPoint.appendingPathComponent("BoothBrain.app", isDirectory: true)
        guard fm.fileExists(atPath: app.path) else {
            throw UpdateFailure(step: "locate_app", detail: "missing", message: "The update disk image has no BoothBrain app.")
        }
        try await verifySignature(app, step: "codesign_dmg")

        // Same app, newer version: never "update" to a different bundle or a downgrade.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:]
        guard let bid = info["CFBundleIdentifier"] as? String, bid == Bundle.main.bundleIdentifier else {
            throw UpdateFailure(step: "bundle_id", detail: "mismatch", message: "The update is not a Booth Brain build. Nothing was installed.")
        }
        guard let v = (info["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init), v == release.version,
              let current = AppVersion.current, v > current else {
            throw UpdateFailure(step: "bundle_version", detail: "unexpected",
                                message: "The update's version does not match release \(release.tag). Nothing was installed.")
        }

        let staged = installed.deletingLastPathComponent().appendingPathComponent(stagedName, isDirectory: true)
        if fm.fileExists(atPath: staged.path) {
            do { try fm.removeItem(at: staged) } catch {
                throw UpdateFailure(step: "stage", detail: "remove_old \(errorCode(error))",
                                    message: "An earlier staged update could not be removed.")
            }
        }
        let copy = try await run("/usr/bin/ditto", [app.path, staged.path])
        guard copy.status == 0 else {
            discard(staged, "staged")
            throw UpdateFailure(step: "stage", detail: "ditto exit=\(copy.status)", message: "The update could not be copied next to Booth Brain.")
        }
        do { try await verifySignature(staged, step: "codesign_staged", gatekeeper: false) } catch {
            discard(staged, "staged")
            throw error
        }
        return staged
    }

    /// codesign --verify --deep --strict, the Developer ID team and authority, and (optionally) Gatekeeper.
    private static func verifySignature(_ app: URL, step: String, gatekeeper: Bool = true) async throws {
        let verify = try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
        guard verify.status == 0 else {
            throw UpdateFailure(step: step, detail: "verify exit=\(verify.status)",
                                message: "The update's code signature is not valid. Nothing was installed.")
        }
        let details = try await run("/usr/bin/codesign", ["-dv", "--verbose=4", app.path])
        let lines = Set((String(data: details.stdout + details.stderr, encoding: .utf8) ?? "")
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) })
        guard details.status == 0, lines.contains("TeamIdentifier=\(teamIdentifier)"), lines.contains("Authority=\(authority)") else {
            throw UpdateFailure(step: step, detail: "identity exit=\(details.status)",
                                message: "The update is not signed by On PAR Dev. Nothing was installed.")
        }
        guard gatekeeper else { return }
        let assess = try await run("/usr/sbin/spctl", ["--assess", "--type", "execute", app.path])
        guard assess.status == 0 else {
            throw UpdateFailure(step: "spctl", detail: "exit=\(assess.status)",
                                message: "macOS Gatekeeper rejected the update. Nothing was installed.")
        }
    }

    // MARK: Swap helper

    /// Fixed script; paths and the PID arrive as positional arguments ($1...$4), never spliced into the script text.
    private static let swapScript = #"""
    pid="$1"; app="$2"; staged="$3"; backup="$4"
    i=0
    while /bin/kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1))
      if [ "$i" -gt 600 ]; then echo "update: Booth Brain did not quit; update not applied"; /bin/rm -rf "$staged"; exit 3; fi
      /bin/sleep 0.2
    done
    /bin/rm -rf "$backup"
    if /bin/mv "$app" "$backup"; then
      if /bin/mv "$staged" "$app"; then
        /bin/rm -rf "$backup"
        echo "update: swapped"
        /usr/bin/open -n "$app"
        exit 0
      fi
      echo "update: swap failed; restoring previous app"
      /bin/mv "$backup" "$app"
    else
      echo "update: could not move the installed app aside"
    fi
    /bin/rm -rf "$staged"
    /usr/bin/open -n "$app"
    exit 1
    """#

    static func launchSwapHelper(stagedApp: URL, tag: String) throws {
        let installed = Bundle.main.bundleURL.standardizedFileURL
        let backup = installed.deletingLastPathComponent().appendingPathComponent(backupName, isDirectory: true)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", swapScript, "boothbrain-update",
                       String(ProcessInfo.processInfo.processIdentifier), installed.path, stagedApp.path, backup.path]
        p.standardInput = FileHandle.nullDevice
        let logURL = BrainConfig.supportDirectory.appendingPathComponent("update-helper.log")
        if FileManager.default.createFile(atPath: logURL.path, contents: nil), let h = FileHandle(forWritingAtPath: logURL.path) {
            p.standardOutput = h; p.standardError = h
        } else {
            log.warn("update helper log unavailable tag=\(tag); helper output discarded")
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        }
        do { try p.run() } catch {
            discard(stagedApp, "staged")
            throw UpdateFailure(step: "helper", detail: "launch \(errorCode(error))",
                                message: "The update helper could not start. Booth Brain was not changed.")
        }
    }

    // MARK: Process

    struct ProcessResult { let status: Int32; let stdout: Data; let stderr: Data }

    /// Runs an absolute executable with an argument array. Output goes to temp files, so a full pipe never blocks it.
    static func run(_ executable: String, _ args: [String]) async throws -> ProcessResult {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("bbupd-\(UUID().uuidString)")
        let outURL = base.appendingPathExtension("out"), errURL = base.appendingPathExtension("err")
        fm.createFile(atPath: outURL.path, contents: nil)
        fm.createFile(atPath: errURL.path, contents: nil)
        defer { discard(outURL, "proc_out"); discard(errURL, "proc_err") }
        let out = try FileHandle(forWritingTo: outURL), err = try FileHandle(forWritingTo: errURL)
        defer { close(out, "proc_out"); close(err, "proc_err") }

        let p = Process()
        p.executableURL = URL(fileURLWithPath: executable)
        p.arguments = args
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = err
        let status: Int32 = try await withCheckedThrowingContinuation { c in
            p.terminationHandler = { c.resume(returning: $0.terminationStatus) }
            do { try p.run() } catch {
                p.terminationHandler = nil
                c.resume(throwing: UpdateFailure(step: (executable as NSString).lastPathComponent,
                                                 detail: "launch \(errorCode(error))",
                                                 message: "A system tool needed for the update could not run."))
            }
        }
        return ProcessResult(status: status, stdout: readAll(outURL, "proc_out"), stderr: readAll(errURL, "proc_err"))
    }

    // MARK: Cleanup helpers (each failure logs one warn line; none is silently dropped)

    static func discard(_ url: URL, _ what: String) {
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do { try FileManager.default.removeItem(at: url) } catch {
            log.warn("update cleanup failed item=\(what) error=\(errorCode(error))")
        }
    }

    private static func close(_ handle: FileHandle, _ what: String) {
        do { try handle.close() } catch { log.warn("update close failed item=\(what) error=\(errorCode(error))") }
    }

    private static func readAll(_ url: URL, _ what: String) -> Data {
        do { return try Data(contentsOf: url) } catch {
            log.warn("update read failed item=\(what) error=\(errorCode(error))")
            return Data()
        }
    }
}
