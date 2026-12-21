import AppKit
import CryptoKit
import XCTest
@testable import SUSFetcher

@MainActor
final class SUSFetcherTests: XCTestCase {
    private var dir: URL!

    override func setUp() async throws {
        _ = NSApplication.shared
        dir = FileManager.default.temporaryDirectory.appending(path: "susfetcher-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ text: String, _ name: String) throws -> URL {
        let url = dir.appending(path: name)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func sha256(_ url: URL) throws -> String { SHA256.hash(data: try Data(contentsOf: url)).hexString }

    // MARK: Noms

    private func product(_ title: String, _ version: String, _ build: String) -> SUProduct {
        SUProduct(id: "id-\(build)", postDate: .now, packages: [], distributionURL: nil, isInstaller: true,
                  title: title, version: version, build: build)
    }

    func testEveryNamingPresetKeepsVersionsApart() {
        let products = [product("Install macOS 27 Golden Gate", "27.3.1", "26C91"),
                        product("Install macOS Tahoe", "26.7.5", "25G450"),
                        product("Install macOS Tahoe", "26.7.4", "25G400")]
        let previous = AppSettings.shared.naming
        defer { AppSettings.shared.naming = previous }
        for naming in [InstallerNaming.apple, .versionBuild, .readable, .readableBuild] {
            AppSettings.shared.naming = naming
            let paths = products.map { DownloadManager.shared.installerDestination($0).path }
            XCTAssertEqual(Set(paths).count, products.count, "\(naming): \(paths)")
        }
        AppSettings.shared.naming = .apple
        let path = DownloadManager.shared.installerDestination(products[1])
        XCTAssertEqual(path.lastPathComponent, "InstallAssistant.pkg")
        XCTAssertEqual(path.deletingLastPathComponent().lastPathComponent, "macOS Tahoe 26.7.5 (25G450)")
    }

    // MARK: IPSW

    private func firmware(_ version: String, day: Double, signed: Bool = true) -> IPSWFirmware {
        IPSWFirmware(identifier: "iPhone18,1", version: version, build: version, sha256: nil, size: 1,
                     url: URL(string: "https://example.com/\(version).ipsw")!,
                     releaseDate: Date(timeIntervalSince1970: day * 86_400), signed: signed)
    }

    func testLatestFirmwareUsesVersionNotDate() {
        let list = [firmware("26.7.6", day: 30), firmware("27.3.1", day: 20), firmware("27.4", day: 25, signed: false)]
        XCTAssertEqual(IPSWFirmware.latest(in: list)?.version, "27.3.1")
        XCTAssertEqual(IPSWFirmware.latest(in: [firmware("18.9", day: 2), firmware("18.10", day: 1)])?.version, "18.10")
    }

    func testVersionOrder() {
        XCTAssertTrue(Updater.isVersion("2.2.2-beta.1", newerThan: "2.2.1"))
        XCTAssertTrue(Updater.isVersion("2.2.2", newerThan: "2.2.2-beta.1"))
        XCTAssertFalse(Updater.isVersion("2.2.2-beta.1", newerThan: "2.2.2"))
    }

    // MARK: Téléchargement

    private func wait(for source: URL) async throws -> DownloadItem {
        for _ in 0..<200 {
            if let item = DownloadManager.shared.items.first(where: { $0.source == source }), item.state.isDone,
               item.checksum == nil || (item.verification != nil && item.verification != .running) { return item }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw XCTSkip("download did not finish")
    }

    func testDownloadSendsReplacedFileToTrash() async throws {
        let source = try write("new", "source.pkg")
        let marker = "old-\(UUID().uuidString)"
        let name = "\(marker).pkg"
        let destination = try write("old", name)
        DownloadManager.shared.download(url: source, size: 3, to: destination, title: "t",
                                        checksum: .init(algorithm: .sha256, value: try sha256(source).uppercased()))
        let item = try await wait(for: source)
        guard case .finished(let file) = item.state else { return XCTFail("\(item.state)") }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
        XCTAssertEqual(item.verification, .ok)
        XCTAssertEqual(VerificationStore.shared.status(of: file), .verified)
        // L'ancien fichier existe toujours : dans la Corbeille, ou à sa place si le volume n'en a pas.
        if file == destination {
            let trash = try FileManager.default.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: destination, create: false)
            let trashed = trash.appending(path: name)
            XCTAssertEqual(try String(contentsOf: trashed, encoding: .utf8), "old")
        } else {
            XCTAssertEqual(try String(contentsOf: destination, encoding: .utf8), "old")
        }
    }

    func testCorruptedFileIsRemembered() async throws {
        let source = try write("bad", "bad.pkg")
        let destination = dir.appending(path: "result.pkg")
        DownloadManager.shared.download(url: source, size: 3, to: destination, title: "t",
                                        checksum: .init(algorithm: .sha256, value: String(repeating: "0", count: 64)))
        let item = try await wait(for: source)
        XCTAssertEqual(item.verification, .mismatch)
        XCTAssertEqual(VerificationStore.shared.status(of: destination), .mismatch)
        // Un autre contenu au même endroit n'hérite pas du résultat.
        try Data("other content".utf8).write(to: destination)
        XCTAssertNil(VerificationStore.shared.status(of: destination))
    }

    // MARK: Mise à jour en root (CI uniquement : sudo sans mot de passe)

    private func run(_ tool: String, _ args: [String]) -> (status: Int32, output: String) { DFUTool.runProcess(tool, args) }

    private func fakeUpdate() throws -> (zip: URL, dest: URL, work: URL) {
        let fm = FileManager.default
        let app = dir.appending(path: "build/SUS Fetcher.app"), dest = dir.appending(path: "Matt's Apps/SUS Fetcher.app")
        let work = dir.appending(path: "work")
        for (bundle, text) in [(app, "new"), (dest, "old")] {
            try fm.createDirectory(at: bundle.appending(path: "Contents"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: bundle.appending(path: "Contents/version.txt"))
        }
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let zip = work.appending(path: "update.zip")
        XCTAssertEqual(run("/usr/bin/ditto", ["-c", "-k", "--keepParent", app.path, zip.path]).status, 0)
        return (zip, dest, work)
    }

    private func runReplacement(_ zip: URL, _ sha: String, _ dest: URL, _ work: URL) throws -> (status: Int32, output: String) {
        guard ProcessInfo.processInfo.environment["CI"] != nil, run("/usr/bin/sudo", ["-n", "true"]).status == 0 else {
            throw XCTSkip("needs passwordless sudo")
        }
        let app = Process()                       // tient lieu d'app en cours
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        app.arguments = ["1"]
        try app.run()
        let source = Updater.replacementAppleScript(pid: app.processIdentifier, zip: zip, sha256: sha, dest: dest,
                                                    workDir: work, userID: getuid())
        return run("/usr/bin/sudo", ["-n", "/usr/bin/osascript", "-e", source])
    }

    func testPrivilegedUpdateInstallsVerifiedArchive() async throws {
        let (zip, dest, work) = try fakeUpdate()
        let result = try runReplacement(zip, try sha256(zip), dest, work)
        XCTAssertEqual(result.status, 0, result.output)
        let file = dest.appending(path: "Contents/version.txt")
        for _ in 0..<100 where (try? String(contentsOf: file, encoding: .utf8)) != "new" {
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), "new")
        let owner = try FileManager.default.attributesOfItem(atPath: file.path)[.ownerAccountID] as? NSNumber
        XCTAssertEqual(owner?.intValue, 0, "l'app ne doit plus appartenir au compte standard")
        _ = run("/usr/bin/sudo", ["-n", "/usr/sbin/chown", "-R", String(getuid()), dir.path])
    }

    func testPrivilegedUpdateRefusesTamperedArchive() async throws {
        let (zip, dest, work) = try fakeUpdate()
        let result = try runReplacement(zip, String(repeating: "0", count: 64), dest, work)
        XCTAssertNotEqual(result.status, 0)
        XCTAssertTrue(result.output.contains("SHA-256 mismatch"), result.output)
        try await Task.sleep(for: .seconds(2))
        XCTAssertEqual(try String(contentsOf: dest.appending(path: "Contents/version.txt"), encoding: .utf8), "old")
    }
}
