import Foundation
import Testing
@testable import AppUpdater

struct AppUpdaterTests {
    @Test func semanticVersionParsingAndOrdering() {
        #expect(SemanticVersion("v0.2.0") == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(SemanticVersion("1.2") == SemanticVersion(major: 1, minor: 2, patch: 0))
        #expect(SemanticVersion("1.2.3+build.42") == SemanticVersion(major: 1, minor: 2, patch: 3))
        #expect(SemanticVersion("0.1.0")! < SemanticVersion("0.2.0")!)
        #expect(SemanticVersion("0.2.0-beta.1")! < SemanticVersion("0.2.0")!)
        #expect(SemanticVersion("0.2.0-beta.2")! < SemanticVersion("0.2.0-beta.10")!)
        #expect(SemanticVersion("0.2.0-alpha")! < SemanticVersion("0.2.0-beta")!)
        #expect(SemanticVersion("invalid") == nil)
        #expect(SemanticVersion("1") == nil)
        #expect(SemanticVersion("1.2.3-") == nil)
    }

    @Test func assetSelectionPrefersUniversalAndArchitectureAndMatchesChecksum() {
        let arm = GitHubAsset(name: "Mibivu-0.2.0-arm64.zip",
                              browserDownloadURL: URL(string: "https://example.com/arm64.zip")!,
                              size: 100)
        let x64 = GitHubAsset(name: "Mibivu-0.2.0-x86_64.zip",
                              browserDownloadURL: URL(string: "https://example.com/x64.zip")!,
                              size: 100)
        let universal = GitHubAsset(name: "Mibivu-0.2.0.zip",
                                    browserDownloadURL: URL(string: "https://example.com/universal.zip")!,
                                    size: 200)
        let universalChecksum = GitHubAsset(name: "Mibivu-0.2.0.zip.sha256",
                                            browserDownloadURL: URL(string: "https://example.com/universal.zip.sha256")!,
                                            size: 64)
        let universalSig = GitHubAsset(name: "Mibivu-0.2.0.zip.sig",
                                       browserDownloadURL: URL(string: "https://example.com/universal.zip.sig")!,
                                       size: 90)

        let selectedUniversal = GitHubUpdater.selectAsset(from: [x64, universal, universalChecksum, universalSig], architecture: "arm64")
        #expect(selectedUniversal?.name == "Mibivu-0.2.0.zip")
        #expect(selectedUniversal?.checksumAssetURL == universalChecksum.browserDownloadURL)
        #expect(selectedUniversal?.signatureAssetURL == universalSig.browserDownloadURL)

        let selectedArch = GitHubUpdater.selectAsset(from: [x64, arm], architecture: "arm64")
        #expect(selectedArch?.name == "Mibivu-0.2.0-arm64.zip")

        let wrongArchOnly = GitHubUpdater.selectAsset(from: [x64], architecture: "arm64")
        #expect(wrongArchOnly == nil)
    }

    @Test func checkForUpdatesDetectsNewerVersionAndHandlesUpToDateAndErrors() async throws {
        let releaseJSON = """
        {
          "tag_name": "v0.2.0",
          "name": "Mibivu 0.2.0",
          "body": "新增基于 GitHub 的自动更新能力。",
          "html_url": "https://github.com/dingxyang/mibivu/releases/tag/v0.2.0",
          "published_at": "2026-12-01T12:00:00Z",
          "draft": false,
          "prerelease": false,
          "assets": [
            {
              "name": "Mibivu-0.2.0.zip",
              "browser_download_url": "https://github.com/dingxyang/mibivu/releases/download/v0.2.0/Mibivu-0.2.0.zip",
              "size": 12345,
              "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
            }
          ]
        }
        """.data(using: .utf8)!

        let transport = MockTransport { request in
            (releaseJSON, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }

        let olderConfig = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                      currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                                                      bundleIdentifier: "local.mibivu.recorder",
                                                      architecture: "arm64")
        let result = try await GitHubUpdater(configuration: olderConfig, transport: transport).checkForUpdates()
        guard case .updateAvailable(let update) = result else {
            Issue.record("Expected updateAvailable, got \(result)")
            return
        }
        #expect(update.version == SemanticVersion(major: 0, minor: 2, patch: 0))
        #expect(update.title == "Mibivu 0.2.0")
        #expect(update.asset?.expectedSHA256 == "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef")

        let sameConfig = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                     currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
                                                     bundleIdentifier: "local.mibivu.recorder",
                                                     architecture: "arm64")
        let upToDate = try await GitHubUpdater(configuration: sameConfig, transport: transport).checkForUpdates()
        #expect(upToDate == .upToDate(current: SemanticVersion(major: 0, minor: 2, patch: 0),
                                      latest: SemanticVersion(major: 0, minor: 2, patch: 0)))

        let notFoundTransport = MockTransport { request in
            (Data(), HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!)
        }
        await #expect(throws: UpdateError.noPublishedRelease) {
            try await GitHubUpdater(configuration: olderConfig, transport: notFoundTransport).checkForUpdates()
        }

        let prereleaseListJSON = """
        [
          {
            "tag_name": "v0.3.0-draft",
            "name": "Draft",
            "html_url": "https://github.com/dingxyang/mibivu/releases/tag/v0.3.0-draft",
            "draft": true,
            "prerelease": true,
            "assets": []
          },
          {
            "tag_name": "v0.3.0-beta.1",
            "name": "Mibivu 0.3.0 Beta 1",
            "html_url": "https://github.com/dingxyang/mibivu/releases/tag/v0.3.0-beta.1",
            "draft": false,
            "prerelease": true,
            "assets": []
          },
          {
            "tag_name": "v0.2.0",
            "name": "Mibivu 0.2.0",
            "html_url": "https://github.com/dingxyang/mibivu/releases/tag/v0.2.0",
            "draft": false,
            "prerelease": false,
            "assets": []
          }
        ]
        """.data(using: .utf8)!
        let prereleaseTransport = MockTransport { request in
            #expect(request.url?.absoluteString.contains("/releases?per_page=10") == true)
            return (prereleaseListJSON, HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let betaConfig = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                     currentVersion: SemanticVersion(major: 0, minor: 2, patch: 0),
                                                     bundleIdentifier: "local.mibivu.recorder",
                                                     architecture: "arm64",
                                                     includePrereleases: true)
        let betaResult = try await GitHubUpdater(configuration: betaConfig, transport: prereleaseTransport).checkForUpdates()
        if case .updateAvailable(let betaUpdate) = betaResult {
            #expect(betaUpdate.version == SemanticVersion("0.3.0-beta.1"))
        } else {
            Issue.record("Expected prerelease updateAvailable, got \(betaResult)")
        }
    }

    @Test func downloadAndStageVerifiesSHA256AndExtractsAppBundle() async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-updater-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let zipURL = try makeFixtureAppZip(in: workspace, bundleIdentifier: "local.mibivu.recorder")
        let hash = try UpdateInstaller.sha256Hex(of: zipURL)
        let checksumText = "\(hash)  Mibivu-0.2.0.zip\n"

        let checksumURL = URL(string: "https://example.com/Mibivu-0.2.0.zip.sha256")!
        let downloadURL = URL(string: "https://example.com/Mibivu-0.2.0.zip")!

        let transport = MockTransport(dataHandler: { request in
            (Data(checksumText.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, downloadHandler: { _ in
            let copy = workspace.appendingPathComponent("dl-\(UUID().uuidString).zip")
            try FileManager.default.copyItem(at: zipURL, to: copy)
            return copy
        })

        let config = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                 currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                                                 bundleIdentifier: "local.mibivu.recorder",
                                                 architecture: "arm64")
        let updater = GitHubUpdater(configuration: config, transport: transport)
        let update = AvailableUpdate(version: SemanticVersion(major: 0, minor: 2, patch: 0),
                                     tagName: "v0.2.0",
                                     title: "Mibivu 0.2.0",
                                     notes: "Notes",
                                     releaseURL: URL(string: "https://github.com/dingxyang/mibivu/releases/tag/v0.2.0")!,
                                     publishedAt: nil,
                                     asset: UpdateAsset(name: "Mibivu-0.2.0.zip",
                                                        downloadURL: downloadURL,
                                                        size: 100,
                                                        expectedSHA256: nil,
                                                        checksumAssetURL: checksumURL))

        let staged = try await updater.downloadAndStage(update, stagingRoot: workspace.appendingPathComponent("stage-ok"))
        #expect(staged.appURL.lastPathComponent == "Mibivu.app")
        #expect(staged.verifiedSHA256 == hash)

        let badChecksumUpdate = AvailableUpdate(version: update.version,
                                                tagName: update.tagName,
                                                title: update.title,
                                                notes: update.notes,
                                                releaseURL: update.releaseURL,
                                                publishedAt: nil,
                                                asset: UpdateAsset(name: "Mibivu-0.2.0.zip",
                                                                   downloadURL: downloadURL,
                                                                   size: 100,
                                                                   expectedSHA256: String(repeating: "0", count: 64),
                                                                   checksumAssetURL: nil))
        await #expect(throws: UpdateError.checksumMismatch(expected: String(repeating: "0", count: 64), actual: hash)) {
            try await updater.downloadAndStage(badChecksumUpdate, stagingRoot: workspace.appendingPathComponent("stage-bad"))
        }

        let wrongIDConfig = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                        currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                                                        bundleIdentifier: "local.other.app",
                                                        architecture: "arm64")
        await #expect(throws: UpdateError.bundleIdentifierMismatch(expected: "local.other.app", actual: "local.mibivu.recorder")) {
            try await GitHubUpdater(configuration: wrongIDConfig, transport: transport)
                .downloadAndStage(update, stagingRoot: workspace.appendingPathComponent("stage-id"))
        }
    }

    @Test func ed25519SignatureVerificationEnforcesValidSignatureWhenPublicKeyConfigured() async throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-sig-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let zipURL = try makeFixtureAppZip(in: workspace, bundleIdentifier: "local.mibivu.recorder")
        let keyPair = UpdateInstaller.generateSigningKeyPair()
        let otherKeyPair = UpdateInstaller.generateSigningKeyPair()
        let validSig = try UpdateInstaller.signFile(at: zipURL, privateKeyBase64: keyPair.privateKeyBase64)
        let wrongKeySig = try UpdateInstaller.signFile(at: zipURL, privateKeyBase64: otherKeyPair.privateKeyBase64)

        let downloadURL = URL(string: "https://example.com/Mibivu-0.2.0.zip")!
        let validSigURL = URL(string: "https://example.com/Mibivu-0.2.0.zip.sig")!
        let wrongSigURL = URL(string: "https://example.com/wrong.sig")!
        let malformedSigURL = URL(string: "https://example.com/bad.sig")!

        let transport = MockTransport(dataHandler: { request in
            let body: String
            switch request.url {
            case validSigURL: body = validSig + "\n"
            case wrongSigURL: body = wrongKeySig + "\n"
            default: body = "not-a-valid-signature"
            }
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }, downloadHandler: { _ in
            let copy = workspace.appendingPathComponent("dl-\(UUID().uuidString).zip")
            try FileManager.default.copyItem(at: zipURL, to: copy)
            return copy
        })

        let config = GitHubUpdater.Configuration(repository: "dingxyang/mibivu",
                                                 currentVersion: SemanticVersion(major: 0, minor: 1, patch: 0),
                                                 bundleIdentifier: "local.mibivu.recorder",
                                                 architecture: "arm64",
                                                 publicKey: keyPair.publicKeyBase64)
        let updater = GitHubUpdater(configuration: config, transport: transport)

        func makeUpdate(sigURL: URL?) -> AvailableUpdate {
            AvailableUpdate(version: SemanticVersion(major: 0, minor: 2, patch: 0),
                            tagName: "v0.2.0",
                            title: "Mibivu 0.2.0",
                            notes: "Signed release",
                            releaseURL: URL(string: "https://github.com/dingxyang/mibivu/releases/tag/v0.2.0")!,
                            publishedAt: nil,
                            asset: UpdateAsset(name: "Mibivu-0.2.0.zip",
                                               downloadURL: downloadURL,
                                               size: 100,
                                               expectedSHA256: nil,
                                               checksumAssetURL: nil,
                                               signatureAssetURL: sigURL))
        }

        let staged = try await updater.downloadAndStage(makeUpdate(sigURL: validSigURL),
                                                        stagingRoot: workspace.appendingPathComponent("stage-valid"))
        #expect(staged.verifiedSignature == true)
        #expect(staged.appURL.lastPathComponent == "Mibivu.app")

        await #expect(throws: UpdateError.missingSignatureAsset) {
            try await updater.downloadAndStage(makeUpdate(sigURL: nil),
                                               stagingRoot: workspace.appendingPathComponent("stage-missing"))
        }

        await #expect(throws: UpdateError.signatureVerificationFailed) {
            try await updater.downloadAndStage(makeUpdate(sigURL: wrongSigURL),
                                               stagingRoot: workspace.appendingPathComponent("stage-wrong"))
        }

        await #expect(throws: UpdateError.invalidSignatureFile) {
            try await updater.downloadAndStage(makeUpdate(sigURL: malformedSigURL),
                                               stagingRoot: workspace.appendingPathComponent("stage-bad"))
        }
    }

    @Test func preferencesTrackAutoCheckAndSkippedVersion() {
        let suiteName = "mibivu.updater.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = UpdatePreferences(defaults: defaults)
        #expect(prefs.autoCheckEnabled == true)
        #expect(prefs.shouldAutoCheck(now: Date(timeIntervalSince1970: 1000)) == true)

        prefs.lastCheckDate = Date(timeIntervalSince1970: 1000)
        #expect(prefs.shouldAutoCheck(now: Date(timeIntervalSince1970: 2000), interval: 3600) == false)
        #expect(prefs.shouldAutoCheck(now: Date(timeIntervalSince1970: 5000), interval: 3600) == true)

        prefs.autoCheckEnabled = false
        #expect(prefs.shouldAutoCheck(now: Date(timeIntervalSince1970: 99999)) == false)

        prefs.skippedVersion = "0.2.0"
        #expect(prefs.isSkipped(SemanticVersion(major: 0, minor: 2, patch: 0)) == true)
        #expect(prefs.isSkipped(SemanticVersion(major: 0, minor: 3, patch: 0)) == false)
    }

    @Test func installCapabilityChecksBundleAndPath() throws {
        let workspace = FileManager.default.temporaryDirectory
            .appendingPathComponent("mibivu-cap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: workspace) }

        let appURL = workspace.appendingPathComponent("Mibivu.app", isDirectory: true)
        try FileManager.default.createDirectory(at: appURL, withIntermediateDirectories: true)
        #expect(UpdateInstaller.checkCapability(bundleURL: appURL) == .automatic(appURL: appURL.resolvingSymlinksInPath()))

        let nonAppURL = workspace.appendingPathComponent("Mibivu")
        if case .manual = UpdateInstaller.checkCapability(bundleURL: nonAppURL) {
            // expected
        } else {
            Issue.record("Expected manual capability for non-.app bundle")
        }

        let translocated = URL(fileURLWithPath: "/private/var/folders/xx/AppTranslocation/1234/d/Mibivu.app")
        if case .manual = UpdateInstaller.checkCapability(bundleURL: translocated) {
            // expected
        } else {
            Issue.record("Expected manual capability for translocated bundle")
        }
    }

    private func makeFixtureAppZip(in workspace: URL, bundleIdentifier: String) throws -> URL {
        let appURL = workspace.appendingPathComponent("Mibivu.app", isDirectory: true)
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: macOSDir, withIntermediateDirectories: true)

        let infoPlist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
          <key>CFBundleExecutable</key><string>Mibivu</string>
          <key>CFBundleIdentifier</key><string>\(bundleIdentifier)</string>
          <key>CFBundleShortVersionString</key><string>0.2.0</string>
        </dict>
        </plist>
        """
        try infoPlist.write(to: appURL.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
        let binURL = macOSDir.appendingPathComponent("Mibivu")
        try "#!/bin/sh\necho ok\n".write(to: binURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        let zipURL = workspace.appendingPathComponent("Mibivu-0.2.0.zip")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--keepParent", appURL.path, zipURL.path]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
        return zipURL
    }
}

private struct MockTransport: UpdateTransport {
    let dataHandler: @Sendable (URLRequest) async throws -> (Data, URLResponse)
    let downloadHandler: @Sendable (URL) async throws -> URL

    init(dataHandler: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse),
         downloadHandler: @escaping @Sendable (URL) async throws -> URL = { _ in throw UpdateError.missingDownloadAsset }) {
        self.dataHandler = dataHandler
        self.downloadHandler = downloadHandler
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try await dataHandler(request)
    }

    func download(from url: URL, progress: @Sendable @escaping (Int64, Int64?) -> Void) async throws -> URL {
        progress(50, 100)
        let result = try await downloadHandler(url)
        progress(100, 100)
        return result
    }
}
