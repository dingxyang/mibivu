import CryptoKit
import Foundation

public struct SemanticVersion: Sendable, Equatable, Hashable, Comparable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let prerelease: [String]

    public init(major: Int, minor: Int, patch: Int, prerelease: [String] = []) {
        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public init?(_ raw: String) {
        var value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasPrefix("v") || value.hasPrefix("V") {
            value.removeFirst()
        }
        guard !value.isEmpty else { return nil }

        if let plusIndex = value.firstIndex(of: "+") {
            value = String(value[..<plusIndex])
        }

        let mainPart: String
        let prereleasePart: String?
        if let dashIndex = value.firstIndex(of: "-") {
            mainPart = String(value[..<dashIndex])
            let suffix = String(value[value.index(after: dashIndex)...])
            guard !suffix.isEmpty else { return nil }
            prereleasePart = suffix
        } else {
            mainPart = value
            prereleasePart = nil
        }

        let parts = mainPart.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        guard let major = Int(parts[0]), major >= 0,
              let minor = Int(parts[1]), minor >= 0 else { return nil }
        let patch: Int
        if parts.count == 3 {
            guard let parsedPatch = Int(parts[2]), parsedPatch >= 0 else { return nil }
            patch = parsedPatch
        } else {
            patch = 0
        }

        let prerelease: [String]
        if let prereleasePart {
            let identifiers = prereleasePart.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
            guard !identifiers.isEmpty, identifiers.allSatisfy({ !$0.isEmpty }) else { return nil }
            prerelease = identifiers
        } else {
            prerelease = []
        }

        self.major = major
        self.minor = minor
        self.patch = patch
        self.prerelease = prerelease
    }

    public var isPrerelease: Bool { !prerelease.isEmpty }

    public var description: String {
        let base = "\(major).\(minor).\(patch)"
        return prerelease.isEmpty ? base : "\(base)-\(prerelease.joined(separator: "."))"
    }

    public static func < (lhs: SemanticVersion, rhs: SemanticVersion) -> Bool {
        if lhs.major != rhs.major { return lhs.major < rhs.major }
        if lhs.minor != rhs.minor { return lhs.minor < rhs.minor }
        if lhs.patch != rhs.patch { return lhs.patch < rhs.patch }
        if lhs.prerelease == rhs.prerelease { return false }
        if lhs.prerelease.isEmpty { return false }
        if rhs.prerelease.isEmpty { return true }

        for (left, right) in zip(lhs.prerelease, rhs.prerelease) {
            if left == right { continue }
            switch (Int(left), Int(right)) {
            case let (l?, r?): return l < r
            case (_?, nil): return true
            case (nil, _?): return false
            case (nil, nil): return left < right
            }
        }
        return lhs.prerelease.count < rhs.prerelease.count
    }
}

public struct GitHubAsset: Codable, Sendable, Equatable {
    public let name: String
    public let browserDownloadURL: URL
    public let size: Int64
    public let contentType: String?
    public let digest: String?

    enum CodingKeys: String, CodingKey {
        case name
        case browserDownloadURL = "browser_download_url"
        case size
        case contentType = "content_type"
        case digest
    }

    public init(name: String, browserDownloadURL: URL, size: Int64, contentType: String? = nil, digest: String? = nil) {
        self.name = name
        self.browserDownloadURL = browserDownloadURL
        self.size = size
        self.contentType = contentType
        self.digest = digest
    }
}

public struct GitHubRelease: Codable, Sendable, Equatable {
    public let tagName: String
    public let name: String?
    public let body: String?
    public let htmlURL: URL
    public let publishedAt: Date?
    public let draft: Bool
    public let prerelease: Bool
    public let assets: [GitHubAsset]

    enum CodingKeys: String, CodingKey {
        case tagName = "tag_name"
        case name
        case body
        case htmlURL = "html_url"
        case publishedAt = "published_at"
        case draft
        case prerelease
        case assets
    }

    public init(tagName: String, name: String? = nil, body: String? = nil, htmlURL: URL,
                publishedAt: Date? = nil, draft: Bool = false, prerelease: Bool = false,
                assets: [GitHubAsset] = []) {
        self.tagName = tagName
        self.name = name
        self.body = body
        self.htmlURL = htmlURL
        self.publishedAt = publishedAt
        self.draft = draft
        self.prerelease = prerelease
        self.assets = assets
    }
}

public struct UpdateAsset: Sendable, Equatable {
    public let name: String
    public let downloadURL: URL
    public let size: Int64
    public let expectedSHA256: String?
    public let checksumAssetURL: URL?
    public let signatureAssetURL: URL?

    public init(name: String, downloadURL: URL, size: Int64,
                expectedSHA256: String? = nil, checksumAssetURL: URL? = nil,
                signatureAssetURL: URL? = nil) {
        self.name = name
        self.downloadURL = downloadURL
        self.size = size
        self.expectedSHA256 = expectedSHA256
        self.checksumAssetURL = checksumAssetURL
        self.signatureAssetURL = signatureAssetURL
    }
}

public struct AvailableUpdate: Sendable, Equatable {
    public let version: SemanticVersion
    public let tagName: String
    public let title: String
    public let notes: String
    public let releaseURL: URL
    public let publishedAt: Date?
    public let asset: UpdateAsset?

    public init(version: SemanticVersion, tagName: String, title: String, notes: String,
                releaseURL: URL, publishedAt: Date?, asset: UpdateAsset?) {
        self.version = version
        self.tagName = tagName
        self.title = title
        self.notes = notes
        self.releaseURL = releaseURL
        self.publishedAt = publishedAt
        self.asset = asset
    }
}

public enum UpdateCheckResult: Sendable, Equatable {
    case upToDate(current: SemanticVersion, latest: SemanticVersion?)
    case updateAvailable(AvailableUpdate)
}

public struct StagedUpdate: Sendable, Equatable {
    public let update: AvailableUpdate
    public let stagingRootURL: URL
    public let appURL: URL
    public let verifiedSHA256: String?
    public let verifiedSignature: Bool

    public init(update: AvailableUpdate, stagingRootURL: URL, appURL: URL,
                verifiedSHA256: String?, verifiedSignature: Bool = false) {
        self.update = update
        self.stagingRootURL = stagingRootURL
        self.appURL = appURL
        self.verifiedSHA256 = verifiedSHA256
        self.verifiedSignature = verifiedSignature
    }
}

public enum InstallCapability: Sendable, Equatable {
    case automatic(appURL: URL)
    case manual(reason: String)
}

public enum UpdateError: LocalizedError, Sendable, Equatable {
    case invalidRepository(String)
    case httpStatus(Int, String?)
    case noPublishedRelease
    case invalidResponse
    case invalidReleaseVersion(String)
    case missingDownloadAsset
    case checksumMismatch(expected: String, actual: String)
    case invalidChecksumFile
    case invalidPublicKey
    case missingSignatureAsset
    case invalidSignatureFile
    case signatureVerificationFailed
    case extractionFailed(String)
    case appBundleNotFound
    case invalidAppBundle(String)
    case bundleIdentifierMismatch(expected: String, actual: String?)
    case installNotSupported(String)
    case installLaunchFailed(String)

    public var errorDescription: String? {
        switch self {
        case .invalidRepository(let repo):
            return "无效的 GitHub 仓库配置：\(repo)"
        case .httpStatus(403, _):
            return "GitHub API 访问受限或触发速率限制，请稍后重试。"
        case .httpStatus(let code, let detail):
            if let detail, !detail.isEmpty {
                return "GitHub 请求失败（HTTP \(code)）：\(detail)"
            }
            return "GitHub 请求失败（HTTP \(code)）。"
        case .noPublishedRelease:
            return "GitHub 仓库尚无已发布的正式版本。"
        case .invalidResponse:
            return "无法解析 GitHub 返回的版本信息。"
        case .invalidReleaseVersion(let tag):
            return "无法识别发布版本号：\(tag)"
        case .missingDownloadAsset:
            return "该版本未附带可自动安装的 macOS 压缩包，请前往 GitHub 页面手动下载。"
        case .checksumMismatch:
            return "安装包 SHA-256 校验失败，已中止更新。"
        case .invalidChecksumFile:
            return "无法解析安装包对应的 SHA-256 校验文件。"
        case .invalidPublicKey:
            return "无效的更新公钥配置。"
        case .missingSignatureAsset:
            return "该版本未附带 Ed25519 签名文件，已中止自动更新。"
        case .invalidSignatureFile:
            return "无法解析安装包对应的 Ed25519 签名文件。"
        case .signatureVerificationFailed:
            return "安装包 Ed25519 签名校验失败，可能已被篡改，已中止更新。"
        case .extractionFailed(let detail):
            return "解压安装包失败：\(detail)"
        case .appBundleNotFound:
            return "安装包中未找到 Mibivu.app。"
        case .invalidAppBundle(let detail):
            return "下载的应用包结构不完整：\(detail)"
        case .bundleIdentifierMismatch(let expected, let actual):
            return "下载的应用包标识不匹配（期望 \(expected)，实际 \(actual ?? "未知")）。"
        case .installNotSupported(let reason):
            return reason
        case .installLaunchFailed(let detail):
            return "无法启动更新替换脚本：\(detail)"
        }
    }
}

public protocol UpdateTransport: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
    func download(from url: URL, progress: @Sendable @escaping (Int64, Int64?) -> Void) async throws -> URL
}

public final class URLSessionUpdateTransport: UpdateTransport, @unchecked Sendable {
    private let session: URLSession

    public init(configuration: URLSessionConfiguration = .ephemeral) {
        let config = configuration
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        self.session = URLSession(configuration: config)
    }

    public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await session.data(for: request)
    }

    public func download(from url: URL, progress: @Sendable @escaping (Int64, Int64?) -> Void) async throws -> URL {
        let delegate = DownloadDelegate(progress: progress)
        let downloadSession = URLSession(configuration: session.configuration, delegate: delegate, delegateQueue: nil)
        defer { downloadSession.finishTasksAndInvalidate() }

        var request = URLRequest(url: url)
        request.setValue("Mibivu-Updater", forHTTPHeaderField: "User-Agent")

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                delegate.continuation = continuation
                let task = downloadSession.downloadTask(with: request)
                delegate.task = task
                task.resume()
            }
        } onCancel: {
            delegate.cancel()
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let progressHandler: @Sendable (Int64, Int64?) -> Void
        var continuation: CheckedContinuation<URL, Error>?
        weak var task: URLSessionDownloadTask?
        private var finished = false

        init(progress: @Sendable @escaping (Int64, Int64?) -> Void) {
            self.progressHandler = progress
        }

        func cancel() {
            lock.lock()
            let currentTask = task
            lock.unlock()
            currentTask?.cancel()
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                        totalBytesExpectedToWrite: Int64) {
            let expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : nil
            progressHandler(totalBytesWritten, expected)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                        didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                complete(.failure(UpdateError.httpStatus(http.statusCode, nil)))
                return
            }
            let tempCopy = FileManager.default.temporaryDirectory
                .appendingPathComponent("mibivu-download-\(UUID().uuidString).zip")
            do {
                try FileManager.default.moveItem(at: location, to: tempCopy)
                complete(.success(tempCopy))
            } catch {
                complete(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            guard let error else { return }
            complete(.failure(error))
        }

        private func complete(_ result: Result<URL, Error>) {
            lock.lock()
            guard !finished else {
                lock.unlock()
                return
            }
            finished = true
            let cont = continuation
            continuation = nil
            lock.unlock()
            cont?.resume(with: result)
        }
    }
}

public struct UpdatePreferences: @unchecked Sendable {
    public static let autoCheckKey = "Mibivu.Updater.AutoCheckEnabled"
    public static let skippedVersionKey = "Mibivu.Updater.SkippedVersion"
    public static let lastCheckDateKey = "Mibivu.Updater.LastCheckDate"

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    public var autoCheckEnabled: Bool {
        get {
            if defaults.object(forKey: Self.autoCheckKey) == nil { return true }
            return defaults.bool(forKey: Self.autoCheckKey)
        }
        nonmutating set {
            defaults.set(newValue, forKey: Self.autoCheckKey)
        }
    }

    public var skippedVersion: String? {
        get { defaults.string(forKey: Self.skippedVersionKey) }
        nonmutating set {
            if let newValue, !newValue.isEmpty {
                defaults.set(newValue, forKey: Self.skippedVersionKey)
            } else {
                defaults.removeObject(forKey: Self.skippedVersionKey)
            }
        }
    }

    public var lastCheckDate: Date? {
        get { defaults.object(forKey: Self.lastCheckDateKey) as? Date }
        nonmutating set {
            if let newValue {
                defaults.set(newValue, forKey: Self.lastCheckDateKey)
            } else {
                defaults.removeObject(forKey: Self.lastCheckDateKey)
            }
        }
    }

    public func shouldAutoCheck(now: Date = Date(), interval: TimeInterval = 24 * 3600) -> Bool {
        guard autoCheckEnabled else { return false }
        guard let last = lastCheckDate else { return true }
        return now.timeIntervalSince(last) >= interval
    }

    public func isSkipped(_ version: SemanticVersion) -> Bool {
        guard let skipped = skippedVersion else { return false }
        return SemanticVersion(skipped) == version || skipped == version.description
    }
}

public struct GitHubUpdater: Sendable {
    public struct Configuration: Sendable, Equatable {
        public static let defaultRepository = "dingxyang/mibivu"

        public let repository: String
        public let currentVersion: SemanticVersion
        public let bundleIdentifier: String?
        public let architecture: String
        public let includePrereleases: Bool
        public let publicKey: String?

        public init(repository: String = Configuration.defaultRepository,
                    currentVersion: SemanticVersion,
                    bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                    architecture: String = Configuration.currentArchitecture,
                    includePrereleases: Bool = false,
                    publicKey: String? = nil) {
            self.repository = repository
            self.currentVersion = currentVersion
            self.bundleIdentifier = bundleIdentifier
            self.architecture = architecture
            self.includePrereleases = includePrereleases
            let trimmedKey = publicKey?.trimmingCharacters(in: .whitespacesAndNewlines)
            self.publicKey = (trimmedKey?.isEmpty == false) ? trimmedKey : nil
        }

        public static var currentArchitecture: String {
            #if arch(arm64)
            return "arm64"
            #elseif arch(x86_64)
            return "x86_64"
            #else
            return "unknown"
            #endif
        }

        public static func fromBundle(_ bundle: Bundle = .main) -> Configuration {
            let repo = (bundle.object(forInfoDictionaryKey: "MibivuGitHubRepository") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let resolvedRepo = (repo?.isEmpty == false) ? repo! : defaultRepository
            let rawVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.1.0"
            let version = SemanticVersion(rawVersion) ?? SemanticVersion(major: 0, minor: 1, patch: 0)
            let pubKey = (bundle.object(forInfoDictionaryKey: "MibivuUpdaterPublicKey") as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return Configuration(repository: resolvedRepo,
                                 currentVersion: version,
                                 bundleIdentifier: bundle.bundleIdentifier,
                                 publicKey: pubKey)
        }
    }

    public let configuration: Configuration
    private let transport: any UpdateTransport

    public init(configuration: Configuration = .fromBundle(),
                transport: any UpdateTransport = URLSessionUpdateTransport()) {
        self.configuration = configuration
        self.transport = transport
    }

    public var releasesPageURL: URL {
        URL(string: "https://github.com/\(configuration.repository)/releases") ?? URL(string: "https://github.com")!
    }

    public func checkForUpdates() async throws -> UpdateCheckResult {
        let parts = configuration.repository.split(separator: "/")
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else {
            throw UpdateError.invalidRepository(configuration.repository)
        }

        let endpoint = configuration.includePrereleases
            ? "https://api.github.com/repos/\(parts[0])/\(parts[1])/releases?per_page=10"
            : "https://api.github.com/repos/\(parts[0])/\(parts[1])/releases/latest"
        guard let url = URL(string: endpoint) else {
            throw UpdateError.invalidRepository(configuration.repository)
        }

        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        request.setValue("Mibivu/\(configuration.currentVersion)", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await transport.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw UpdateError.invalidResponse
        }
        if http.statusCode == 404 {
            throw UpdateError.noPublishedRelease
        }
        guard (200...299).contains(http.statusCode) else {
            let message = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["message"] as? String
            throw UpdateError.httpStatus(http.statusCode, message)
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let release: GitHubRelease
        if configuration.includePrereleases {
            let list: [GitHubRelease]
            do {
                list = try decoder.decode([GitHubRelease].self, from: data)
            } catch {
                throw UpdateError.invalidResponse
            }
            let candidates = list.filter { !$0.draft }
            guard !candidates.isEmpty else {
                throw UpdateError.noPublishedRelease
            }
            let best = candidates
                .compactMap { item -> (GitHubRelease, SemanticVersion)? in
                    guard let ver = SemanticVersion(item.tagName) else { return nil }
                    return (item, ver)
                }
                .max { $0.1 < $1.1 }
            if let best {
                release = best.0
            } else {
                throw UpdateError.invalidReleaseVersion(candidates[0].tagName)
            }
        } else {
            do {
                release = try decoder.decode(GitHubRelease.self, from: data)
            } catch {
                throw UpdateError.invalidResponse
            }
        }

        if release.draft || (release.prerelease && !configuration.includePrereleases) {
            return .upToDate(current: configuration.currentVersion, latest: nil)
        }

        guard let remoteVersion = SemanticVersion(release.tagName) else {
            throw UpdateError.invalidReleaseVersion(release.tagName)
        }

        guard remoteVersion > configuration.currentVersion else {
            return .upToDate(current: configuration.currentVersion, latest: remoteVersion)
        }

        let asset = Self.selectAsset(from: release.assets, architecture: configuration.architecture)
        let title = (release.name?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? release.tagName
        let notes = (release.body ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let available = AvailableUpdate(version: remoteVersion,
                                        tagName: release.tagName,
                                        title: title,
                                        notes: notes,
                                        releaseURL: release.htmlURL,
                                        publishedAt: release.publishedAt,
                                        asset: asset)
        return .updateAvailable(available)
    }

    public func downloadAndStage(_ update: AvailableUpdate,
                                 stagingRoot: URL? = nil,
                                 progress: @Sendable @escaping (Int64, Int64?) -> Void = { _, _ in }) async throws -> StagedUpdate {
        guard let asset = update.asset else {
            throw UpdateError.missingDownloadAsset
        }

        let root = stagingRoot ?? FileManager.default.temporaryDirectory
            .appendingPathComponent("Mibivu-Update-\(update.version)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        do {
            let downloadedTempURL = try await transport.download(from: asset.downloadURL, progress: progress)
            let zipURL = root.appendingPathComponent(asset.name)
            if FileManager.default.fileExists(atPath: zipURL.path) {
                try FileManager.default.removeItem(at: zipURL)
            }
            try FileManager.default.moveItem(at: downloadedTempURL, to: zipURL)

            var verifiedHash: String?
            if let expected = asset.expectedSHA256 {
                try UpdateInstaller.verifySHA256(fileURL: zipURL, expectedHex: expected)
                verifiedHash = expected.lowercased()
            } else if let checksumURL = asset.checksumAssetURL {
                var request = URLRequest(url: checksumURL)
                request.setValue("Mibivu/\(configuration.currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await transport.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw UpdateError.httpStatus(http.statusCode, nil)
                }
                guard let text = String(data: data, encoding: .utf8),
                      let expected = UpdateInstaller.parseSHA256(from: text, matchingFileName: asset.name) else {
                    throw UpdateError.invalidChecksumFile
                }
                try UpdateInstaller.verifySHA256(fileURL: zipURL, expectedHex: expected)
                verifiedHash = expected.lowercased()
            }

            var verifiedSignature = false
            if let publicKey = configuration.publicKey {
                guard let signatureURL = asset.signatureAssetURL else {
                    throw UpdateError.missingSignatureAsset
                }
                var request = URLRequest(url: signatureURL)
                request.setValue("Mibivu/\(configuration.currentVersion)", forHTTPHeaderField: "User-Agent")
                let (data, response) = try await transport.data(for: request)
                if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                    throw UpdateError.httpStatus(http.statusCode, nil)
                }
                guard let signatureText = String(data: data, encoding: .utf8) else {
                    throw UpdateError.invalidSignatureFile
                }
                try UpdateInstaller.verifySignature(fileURL: zipURL,
                                                    signatureBase64: signatureText,
                                                    publicKeyBase64: publicKey)
                verifiedSignature = true
            }

            let extractDir = root.appendingPathComponent("extracted", isDirectory: true)
            let appURL = try UpdateInstaller.extractApp(from: zipURL,
                                                        into: extractDir,
                                                        expectedBundleIdentifier: configuration.bundleIdentifier)
            return StagedUpdate(update: update,
                                stagingRootURL: root,
                                appURL: appURL,
                                verifiedSHA256: verifiedHash,
                                verifiedSignature: verifiedSignature)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    public static func selectAsset(from assets: [GitHubAsset], architecture: String) -> UpdateAsset? {
        let zipAssets = assets.filter { $0.name.lowercased().hasSuffix(".zip") }
        guard !zipAssets.isEmpty else { return nil }

        let otherArch = architecture == "arm64" ? "x86_64" : "arm64"

        func score(_ asset: GitHubAsset) -> Int {
            let lower = asset.name.lowercased()
            var value = 0
            if lower.contains("mibivu") { value += 10 }
            if lower.contains("universal") { value += 30 }
            if lower.contains(architecture) { value += 25 }
            if lower.contains(otherArch) && !lower.contains("universal") { value -= 100 }
            if !lower.contains("arm64") && !lower.contains("x86_64") && !lower.contains("amd64") {
                value += 20
            }
            return value
        }

        let sorted = zipAssets.sorted { lhs, rhs in
            let leftScore = score(lhs)
            let rightScore = score(rhs)
            if leftScore != rightScore { return leftScore > rightScore }
            return lhs.name < rhs.name
        }

        guard let chosen = sorted.first, score(chosen) >= 0 else { return nil }

        let inlineSHA256 = parseDigestField(chosen.digest)
        let checksumAsset = assets.first { asset in
            let lower = asset.name.lowercased()
            return lower == "\(chosen.name.lowercased()).sha256"
                || lower == "\(chosen.name.lowercased()).sha256sum"
                || lower == "sha256sums"
                || lower == "sha256sums.txt"
                || lower == "checksums.txt"
        }

        let signatureAsset = assets.first { asset in
            asset.name.lowercased() == "\(chosen.name.lowercased()).sig"
        }

        return UpdateAsset(name: chosen.name,
                           downloadURL: chosen.browserDownloadURL,
                           size: chosen.size,
                           expectedSHA256: inlineSHA256,
                           checksumAssetURL: checksumAsset?.browserDownloadURL,
                           signatureAssetURL: signatureAsset?.browserDownloadURL)
    }

    static func parseDigestField(_ digest: String?) -> String? {
        guard let raw = digest?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              raw.hasPrefix("sha256:") else { return nil }
        let hex = String(raw.dropFirst("sha256:".count))
        return isHexSHA256(hex) ? hex : nil
    }

    static func isHexSHA256(_ value: String) -> Bool {
        value.count == 64 && value.unicodeScalars.allSatisfy { scalar in
            ("0"..."9").contains(scalar) || ("a"..."f").contains(scalar) || ("A"..."F").contains(scalar)
        }
    }
}

public enum UpdateInstaller {
    public static func checkCapability(bundleURL: URL = Bundle.main.bundleURL,
                                       fileManager: FileManager = .default) -> InstallCapability {
        let resolved = bundleURL.resolvingSymlinksInPath()
        guard resolved.pathExtension == "app" else {
            return .manual(reason: "当前并非从 .app 应用包运行，无法自动替换安装。")
        }
        if resolved.path.contains("/AppTranslocation/") {
            return .manual(reason: "当前应用处于 macOS 安全隔离路径中，请先将其移至“应用程序”目录后再自动更新。")
        }
        let parent = resolved.deletingLastPathComponent()
        guard fileManager.isWritableFile(atPath: parent.path) else {
            return .manual(reason: "当前应用所在目录不可写（\(parent.path)），请手动替换安装。")
        }
        return .automatic(appURL: resolved)
    }

    public static func sha256Digest(of fileURL: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return Data(hasher.finalize())
    }

    public static func sha256Hex(of fileURL: URL) throws -> String {
        try sha256Digest(of: fileURL).map { String(format: "%02x", $0) }.joined()
    }

    public static func generateSigningKeyPair() -> (privateKeyBase64: String, publicKeyBase64: String) {
        let privateKey = Curve25519.Signing.PrivateKey()
        return (
            privateKeyBase64: privateKey.rawRepresentation.base64EncodedString(),
            publicKeyBase64: privateKey.publicKey.rawRepresentation.base64EncodedString()
        )
    }

    public static func signFile(at fileURL: URL, privateKeyBase64: String) throws -> String {
        let trimmed = privateKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawKey = Data(base64Encoded: trimmed),
              let privateKey = try? Curve25519.Signing.PrivateKey(rawRepresentation: rawKey) else {
            throw UpdateError.invalidPublicKey
        }
        let digest = try sha256Digest(of: fileURL)
        let signature = try privateKey.signature(for: digest)
        return signature.base64EncodedString()
    }

    public static func verifySignature(fileURL: URL, signatureBase64: String, publicKeyBase64: String) throws {
        let trimmedKey = publicKeyBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let rawKey = Data(base64Encoded: trimmedKey),
              let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: rawKey) else {
            throw UpdateError.invalidPublicKey
        }
        let trimmedSig = signatureBase64.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let sigData = Data(base64Encoded: trimmedSig), sigData.count == 64 else {
            throw UpdateError.invalidSignatureFile
        }
        let digest = try sha256Digest(of: fileURL)
        guard publicKey.isValidSignature(sigData, for: digest) else {
            throw UpdateError.signatureVerificationFailed
        }
    }

    public static func verifySHA256(fileURL: URL, expectedHex: String) throws {
        let expected = expectedHex.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard GitHubUpdater.isHexSHA256(expected) else {
            throw UpdateError.invalidChecksumFile
        }
        let actual = try sha256Hex(of: fileURL)
        guard actual == expected else {
            throw UpdateError.checksumMismatch(expected: expected, actual: actual)
        }
    }

    public static func parseSHA256(from text: String, matchingFileName: String) -> String? {
        let lines = text
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }

        if lines.count == 1, GitHubUpdater.isHexSHA256(lines[0]) {
            return lines[0].lowercased()
        }

        let targetLower = matchingFileName.lowercased()
        for line in lines {
            let tokens = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard tokens.count == 2 else { continue }
            let hash = String(tokens[0]).lowercased()
            guard GitHubUpdater.isHexSHA256(hash) else { continue }
            var filePart = String(tokens[1]).trimmingCharacters(in: .whitespacesAndNewlines)
            if filePart.hasPrefix("*") { filePart.removeFirst() }
            let baseName = URL(fileURLWithPath: filePart).lastPathComponent.lowercased()
            if baseName == targetLower {
                return hash
            }
        }
        return nil
    }

    public static func extractApp(from zipURL: URL,
                                  into directory: URL,
                                  expectedBundleIdentifier: String? = nil) throws -> URL {
        let fm = FileManager.default
        if fm.fileExists(atPath: directory.path) {
            try fm.removeItem(at: directory)
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-xk", zipURL.path, directory.path]
        let stderrPipe = Pipe()
        process.standardError = stderrPipe
        try process.run()
        process.waitUntilExit()

        guard process.terminationStatus == 0 else {
            let data = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let detail = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "ditto exited with \(process.terminationStatus)"
            throw UpdateError.extractionFailed(detail)
        }

        guard let appURL = findAppBundle(in: directory) else {
            throw UpdateError.appBundleNotFound
        }

        try validateAppBundle(at: appURL, expectedBundleIdentifier: expectedBundleIdentifier)
        return appURL
    }

    private static func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else {
            return nil
        }
        if let direct = items.first(where: { $0.pathExtension == "app" }) {
            return direct
        }
        for item in items {
            let isDir = (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            guard isDir else { continue }
            if let nested = try? fm.contentsOfDirectory(at: item, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]),
               let match = nested.first(where: { $0.pathExtension == "app" }) {
                return match
            }
        }
        return nil
    }

    public static func validateAppBundle(at appURL: URL, expectedBundleIdentifier: String? = nil) throws {
        let fm = FileManager.default
        let infoURL = appURL.appendingPathComponent("Contents/Info.plist")
        guard fm.fileExists(atPath: infoURL.path) else {
            throw UpdateError.invalidAppBundle("缺少 Contents/Info.plist")
        }
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateError.invalidAppBundle("无法读取 Info.plist")
        }
        guard let executableName = plist["CFBundleExecutable"] as? String, !executableName.isEmpty else {
            throw UpdateError.invalidAppBundle("缺少 CFBundleExecutable")
        }
        let executableURL = appURL.appendingPathComponent("Contents/MacOS/\(executableName)")
        guard fm.isExecutableFile(atPath: executableURL.path) else {
            throw UpdateError.invalidAppBundle("可执行文件缺失或无执行权限")
        }
        if let expectedBundleIdentifier, !expectedBundleIdentifier.isEmpty {
            let actual = plist["CFBundleIdentifier"] as? String
            guard actual == expectedBundleIdentifier else {
                throw UpdateError.bundleIdentifierMismatch(expected: expectedBundleIdentifier, actual: actual)
            }
        }
    }

    public static func launchReplacementScript(stagedAppURL: URL,
                                               targetAppURL: URL,
                                               stagingRootURL: URL,
                                               currentPID: Int32 = ProcessInfo.processInfo.processIdentifier) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-install-\(UUID().uuidString).sh")
        let script = """
        #!/bin/sh
        set -eu
        PID="$1"
        STAGED_APP="$2"
        TARGET_APP="$3"
        STAGING_ROOT="$4"
        SCRIPT_PATH="$5"

        WAITED=0
        while kill -0 "$PID" 2>/dev/null; do
            sleep 0.2
            WAITED=$((WAITED + 1))
            if [ "$WAITED" -ge 150 ]; then
                exit 1
            fi
        done

        BACKUP_APP="${TARGET_APP}.mibivu-backup-${PID}"
        rm -rf "$BACKUP_APP"

        if [ -e "$TARGET_APP" ]; then
            mv "$TARGET_APP" "$BACKUP_APP"
        fi

        if ! /usr/bin/ditto "$STAGED_APP" "$TARGET_APP"; then
            rm -rf "$TARGET_APP" || true
            if [ -e "$BACKUP_APP" ]; then
                mv "$BACKUP_APP" "$TARGET_APP" || true
            fi
            exit 1
        fi

        rm -rf "$BACKUP_APP" "$STAGING_ROOT" "$SCRIPT_PATH"
        /usr/bin/open -n "$TARGET_APP"
        """

        do {
            try script.write(to: scriptURL, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: scriptURL.path)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/sh")
            process.arguments = [scriptURL.path, "\(currentPID)", stagedAppURL.path, targetAppURL.path, stagingRootURL.path, scriptURL.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        } catch {
            try? FileManager.default.removeItem(at: scriptURL)
            throw UpdateError.installLaunchFailed(error.localizedDescription)
        }
    }
}
