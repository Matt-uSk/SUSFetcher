import AppKit
import CryptoKit
import Foundation
import Observation

struct TransferProgress: Equatable {
    var received: Int64
    var total: Int64
    var startedAt: Date
    var startedReceived: Int64 = 0   // octets déjà présents au (re)démarrage, pour la vitesse

    var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }

    var bytesPerSecond: Double {
        let elapsed = Date().timeIntervalSince(startedAt)
        return elapsed > 0.5 ? Double(received - startedReceived) / elapsed : 0
    }

    var eta: TimeInterval? {
        let speed = bytesPerSecond
        guard total > 0, speed > 0 else { return nil }
        return Double(total - received) / speed
    }
}

/// Un téléchargement (en attente, en cours, en pause, terminé ou échoué).
struct DownloadItem: Identifiable, Equatable {
    enum State: Equatable {
        case queued(TransferProgress?)      // en file d'attente (progression conservée si repris)
        case downloading(TransferProgress)
        case paused(TransferProgress)
        case finished(URL)
        case failed(String)

        var isActive: Bool { if case .downloading = self { true } else { false } }
        var isPaused: Bool { if case .paused = self { true } else { false } }
        var isQueued: Bool { if case .queued = self { true } else { false } }
        /// Pas encore terminé (en attente, en cours ou en pause).
        var isPending: Bool { isActive || isPaused || isQueued }
        var isDone: Bool {
            switch self {
            case .finished, .failed: true
            default: false
            }
        }
        var progress: TransferProgress? {
            switch self {
            case .downloading(let p), .paused(let p): p
            case .queued(let p): p
            default: nil
            }
        }
    }

    let source: URL
    let destination: URL
    let title: String
    let expectedSize: Int64
    let createdAt: Date
    var state: State
    /// Empreinte attendue (IPSW) : vérifiée automatiquement à la fin du téléchargement.
    var checksum: Checksum? = nil
    var verification: Verification? = nil

    struct Checksum: Equatable, Sendable {
        enum Algorithm: String, Sendable {
            case sha256 = "SHA-256"
            case sha1 = "SHA-1"
            case xarTOC = "TOC xar"            // « Digest » du catalogue Apple
            case chunklist = "chunklist Apple" // value = URL de la chunklist
        }
        let algorithm: Algorithm
        let value: String

        /// Les URL (chunklist) gardent leur casse ; les empreintes hexadécimales sont en minuscules.
        var normalized: Checksum {
            .init(algorithm: algorithm, value: algorithm == .chunklist ? value : value.lowercased())
        }
    }

    enum Verification: Equatable, Sendable {
        case running
        case ok
        case mismatch
        case error(String)
    }

    var id: URL { source }
    var fileName: String { destination.lastPathComponent }
}

@Observable
@MainActor
final class DownloadManager {
    private static let folderKey = "destinationFolder"

    /// Instance unique, partagée avec l'AppDelegate (confirmation à la fermeture).
    static let shared = DownloadManager()

    private(set) var items: [DownloadItem] = []

    var destinationFolder: URL {
        didSet {
            UserDefaults.standard.set(destinationFolder.path, forKey: Self.folderKey)
            LocalFiles.shared.rescan()
        }
    }

    @ObservationIgnored private let bridge = DownloadBridge()
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var tasks: [URL: URLSessionDownloadTask] = [:]
    @ObservationIgnored private var resumeData: [URL: Data] = [:]
    /// Progression au moment d'une coupure, pour reprendre l'affichage là où il en était.
    @ObservationIgnored private var interrupted: [URL: TransferProgress] = [:]

    init() {
        if let path = UserDefaults.standard.string(forKey: Self.folderKey) {
            destinationFolder = URL(fileURLWithPath: path, isDirectory: true)
        } else {
            destinationFolder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        }

        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 120
        config.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: config, delegate: bridge, delegateQueue: nil)

        bridge.onProgress = { [weak self] source, taskID, received, total in
            Task { @MainActor in self?.updateProgress(source, taskID, received, total) }
        }
        bridge.onFinish = { [weak self] source, taskID, result in
            Task { @MainActor in self?.finish(source, taskID, result) }
        }
    }

    // MARK: Lecture

    func state(of url: URL) -> DownloadItem.State? { item(url)?.state }

    var activeCount: Int { items.filter(\.state.isActive).count }
    var pausedCount: Int { items.filter(\.state.isPaused).count }
    var queuedCount: Int { items.filter(\.state.isQueued).count }
    var pendingCount: Int { activeCount + pausedCount + queuedCount }

    /// Nombre maximum de téléchargements simultanés ; les suivants attendent leur tour.
    var maxConcurrent: Int = max(1, UserDefaults.standard.object(forKey: "maxConcurrentDownloads") as? Int ?? 3) {
        didSet {
            UserDefaults.standard.set(maxConcurrent, forKey: "maxConcurrentDownloads")
            pump()
        }
    }

    /// Position (1, 2…) d'un téléchargement dans la file d'attente.
    func queuePosition(of url: URL) -> Int? {
        let queue = items.filter(\.state.isQueued).sorted { $0.createdAt < $1.createdAt }
        return queue.firstIndex { $0.source == url }.map { $0 + 1 }
    }

    var totalSpeed: Double {
        items.reduce(0) { sum, item in
            if case .downloading(let p) = item.state { return sum + p.bytesPerSecond }
            return sum
        }
    }

    // MARK: Démarrage

    /// One-click : InstallAssistant.pkg renommé avec version + build.
    func downloadInstaller(_ product: SUProduct) {
        guard let pkg = product.installAssistant else { return }
        start(pkg, to: installerDestination(product),
              title: "\(product.displayTitle) \(product.versionString)".trimmingCharacters(in: .whitespaces),
              checksum: pkg.checksum)
    }

    /// N'importe quel paquet d'un produit, rangé dans un sous-dossier par produit.
    func download(_ pkg: SUPackage, of product: SUProduct) {
        start(pkg, to: packageDestination(pkg, of: product), title: product.displayTitle,
              checksum: pkg.checksum)
    }

    /// IPSW, enregistré dans <dossier>/IPSW/<nom d'origine Apple>, avec vérification d'empreinte.
    func downloadIPSW(_ firmware: IPSWFirmware, device: IPSWDevice) {
        start(SUPackage(url: firmware.url, size: firmware.size), to: ipswDestination(firmware, device: device),
              title: "\(device.name) — \(firmware.version) (\(firmware.build))",
              checksum: firmware.checksum)
    }

    // MARK: Destinations & fichiers déjà présents

    func installerDestination(_ product: SUProduct) -> URL {
        let template = AppSettings.shared.installerTemplate
        let name = product.installAssistantFileName(template: template)
        // Sans version, build ni ID dans le nom (« InstallAssistant.pkg »), tous les installers auraient
        // le même chemin : un sous-dossier par version évite qu'ils se remplacent.
        guard InstallerFileName.needsVersionFolder(template) else { return destinationFolder.appending(path: name) }
        let folder = InstallerFileName.versionFolder(title: product.title, version: product.version,
                                                     build: product.build, id: product.id)
        return destinationFolder.appending(path: folder, directoryHint: .isDirectory).appending(path: name)
    }

    func packageDestination(_ pkg: SUPackage, of product: SUProduct) -> URL {
        let folderName = "\(product.displayTitle) \(product.versionString) [\(product.id)]"
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .replacingOccurrences(of: "  ", with: " ")
        return destinationFolder.appending(path: folderName, directoryHint: .isDirectory)
            .appending(path: pkg.fileName)
    }

    func ipswDestination(_ firmware: IPSWFirmware, device: IPSWDevice) -> URL {
        let name = IPSWFileName.make(template: AppSettings.shared.ipswTemplate, originalName: firmware.fileName,
                                     deviceName: device.name, identifier: device.identifier,
                                     version: firmware.version, build: firmware.build)
        return destinationFolder.appending(path: "IPSW", directoryHint: .isDirectory).appending(path: name)
    }

    /// Fichier déjà présent et complet : même nom, même taille (si la taille attendue est connue).
    nonisolated static func existingFile(at url: URL, expectedSize: Int64) -> URL? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0 else { return nil }
        if expectedSize > 0, size != expectedSize { return nil }
        return url
    }

    // Chemin attendu d'abord (immédiat), sinon recherche par taille + empreinte (fichier renommé).
    // Un fichier dont le contrôle a échoué n'est jamais considéré comme présent.

    private func usable(_ file: URL?) -> URL? {
        guard let file, VerificationStore.shared.status(of: file) != .mismatch else { return nil }
        return file
    }

    func existingInstaller(_ product: SUProduct) -> URL? {
        guard let pkg = product.installAssistant else { return nil }
        return usable(Self.existingFile(at: installerDestination(product), expectedSize: pkg.size))
            ?? usable(LocalFiles.shared.match(size: pkg.size, xarTOC: pkg.tocDigest))
    }

    func existingPackage(_ pkg: SUPackage, of product: SUProduct) -> URL? {
        usable(Self.existingFile(at: packageDestination(pkg, of: product), expectedSize: pkg.size))
            ?? usable(LocalFiles.shared.match(size: pkg.size, xarTOC: pkg.tocDigest))
    }

    func existingIPSW(_ firmware: IPSWFirmware, device: IPSWDevice) -> URL? {
        usable(Self.existingFile(at: ipswDestination(firmware, device: device), expectedSize: firmware.size))
            ?? usable(LocalFiles.shared.match(size: firmware.size, sha1: firmware.sha1, sha256: firmware.sha256))
    }

    func downloadAll(of product: SUProduct) {
        product.packages.forEach { download($0, of: product) }
    }

    // MARK: Contrôle

    func pause(_ url: URL) {
        // En attente → en pause : il ne démarrera pas tant qu'il n'est pas repris.
        if case .queued(let p)? = state(of: url) {
            set(url, .paused(p ?? TransferProgress(received: 0, total: item(url)?.expectedSize ?? 0, startedAt: .now)))
            return
        }
        guard let task = tasks[url], case .downloading(let p)? = state(of: url) else { return }
        tasks[url] = nil
        set(url, .paused(p))
        defer { pump() }
        task.cancel { [weak self] data in
            Task { @MainActor in
                guard let self, case .paused = self.state(of: url) else { return }
                if let data { self.resumeData[url] = data }
                else { self.resumeData[url] = nil }   // pas reprenable : on repartira de zéro
            }
        }
    }

    /// Reprise : repasse par la file d'attente (respecte le nombre max de téléchargements).
    func resume(_ url: URL) {
        guard let item = item(url), case .paused(let p) = item.state else { return }
        set(url, .queued(p))
        pump()
    }

    func cancel(_ url: URL) {
        AutoSync.shared.downloadFailed(source: url)
        tasks[url]?.cancel()
        tasks[url] = nil
        forgetPartial(url)
        items.removeAll { $0.source == url }
        pump()
    }

    func retry(_ url: URL) {
        guard let item = item(url), case .failed = item.state else { return }
        items.removeAll { $0.source == url }
        start(SUPackage(url: url, size: item.expectedSize), to: item.destination,
              title: item.title, checksum: item.checksum)
    }

    /// Téléchargement générique (IPSW…) avec vérification d'empreinte optionnelle.
    func download(url: URL, size: Int64, to destination: URL, title: String, checksum: DownloadItem.Checksum?) {
        start(SUPackage(url: url, size: size), to: destination, title: title, checksum: checksum)
    }

    func remove(_ url: URL) {
        guard let state = state(of: url), state.isDone else { return }
        if case .failed = state {
            AutoSync.shared.downloadFailed(source: url)
            forgetPartial(url)
        }
        items.removeAll { $0.source == url }
    }

    /// Oublie le début d'un téléchargement interrompu (la prochaine fois repartira de zéro).
    private func forgetPartial(_ url: URL) {
        resumeData[url] = nil
        interrupted[url] = nil
    }

    func pauseAll() {
        for i in items where i.state.isQueued { pause(i.source) }
        for u in Array(tasks.keys) { pause(u) }
    }
    func resumeAll() { for i in items where i.state.isPaused { resume(i.source) } }
    func cancelAll() { for i in items where !i.state.isDone { cancel(i.source) } }
    func clearFinished() { for i in items where i.state.isDone { remove(i.source) } }

    // MARK: Interne

    private func item(_ url: URL) -> DownloadItem? { items.first { $0.source == url } }

    private func set(_ url: URL, _ state: DownloadItem.State) {
        guard let i = items.firstIndex(where: { $0.source == url }) else { return }
        items[i].state = state
    }

    private func start(_ pkg: SUPackage, to destination: URL, title: String,
                       checksum: DownloadItem.Checksum? = nil) {
        if let existing = state(of: pkg.url), !existing.isDone { return }
        items.removeAll { $0.source == pkg.url }
        items.append(DownloadItem(
            source: pkg.url, destination: destination, title: title,
            expectedSize: pkg.size, createdAt: .now,
            // Après une coupure : reprend où le téléchargement s'était arrêté.
            state: .queued(resumeData[pkg.url] == nil ? nil : interrupted[pkg.url]),
            checksum: checksum?.normalized
        ))
        pump()
    }

    /// Démarre les téléchargements en attente (ordre d'ajout) tant qu'il reste de la place.
    private func pump() {
        while activeCount < maxConcurrent,
              let next = items.filter(\.state.isQueued).min(by: { $0.createdAt < $1.createdAt }) {
            launch(next)
        }
    }

    private func launch(_ item: DownloadItem) {
        guard case .queued(let previous) = item.state else { return }
        var p = previous ?? TransferProgress(received: 0, total: item.expectedSize, startedAt: .now)
        let task: URLSessionDownloadTask
        if let data = resumeData.removeValue(forKey: item.source) {
            task = session.downloadTask(withResumeData: data)
        } else {
            task = session.downloadTask(with: item.source)
            p.received = 0
        }
        interrupted[item.source] = nil
        p.startedAt = .now
        p.startedReceived = p.received
        bridge.register(task, source: item.source, destination: item.destination)
        tasks[item.source] = task
        set(item.source, .downloading(p))
        task.resume()
    }

    private func setVerification(_ url: URL, _ v: DownloadItem.Verification?) {
        guard let i = items.firstIndex(where: { $0.source == url }) else { return }
        items[i].verification = v
    }

    /// Contrôle un fichier téléchargé, en flux (fichiers de 10 Go+), hors du thread principal.
    private func verify(_ source: URL, file: URL, expected: DownloadItem.Checksum) {
        setVerification(source, .running)
        // Tant que le contrôle n'est pas fini, le fichier n'est pas réputé bon (app quittée entre-temps…).
        VerificationStore.shared.set(.pending, for: file, source: source)
        Task {
            let result = await Self.check(file: file, expected: expected)
            record(result, file: file, source: source)
            setVerification(source, result)
            AutoSync.shared.downloadFinished(source: source, file: file, ok: result == .ok)
        }
    }

    private func record(_ result: DownloadItem.Verification, file: URL, source: URL) {
        switch result {
        case .ok: VerificationStore.shared.set(.verified, for: file, source: source)
        case .mismatch: VerificationStore.shared.set(.mismatch, for: file, source: source)
        case .running, .error: VerificationStore.shared.set(.pending, for: file, source: source)
        }
    }

    /// Contrôle un fichier déjà présent, une seule fois : le résultat est mémorisé.
    func ensureVerified(_ file: URL, source: URL, checksum: DownloadItem.Checksum?) async -> DownloadItem.Verification {
        switch VerificationStore.shared.status(of: file) {
        case .verified?: return .ok
        case .mismatch?: return .mismatch
        case .pending?, nil: break
        }
        guard let checksum, !checksum.value.isEmpty else { return .ok }   // rien à comparer
        let result = await Self.check(file: file, expected: checksum.normalized)
        record(result, file: file, source: source)
        return result
    }

    nonisolated private static func check(file: URL, expected: DownloadItem.Checksum) async -> DownloadItem.Verification {
        await Task.detached(priority: .utility) { () async -> DownloadItem.Verification in
            do {
                switch expected.algorithm {
                case .chunklist:
                    guard let url = URL(string: expected.value) else { throw URLError(.badURL) }
                    let (data, response) = try await URLSession.shared.data(from: url)
                    guard (response as? HTTPURLResponse)?.statusCode == 200,
                          let chunks = PackageIntegrity.parseChunklist(data) else {
                        throw URLError(.cannotParseResponse)
                    }
                    return try PackageIntegrity.verify(file: file, against: chunks) ? .ok : .mismatch
                case .xarTOC:
                    // Pas une archive xar (vieux paquets) : rien à comparer, ce n'est pas une corruption.
                    guard let digest = PackageIntegrity.xarTOCDigest(of: file) else { throw URLError(.cannotParseResponse) }
                    return digest == expected.value ? .ok : .mismatch
                case .sha256, .sha1:
                    return try Self.fullDigest(of: file, algorithm: expected.algorithm) == expected.value ? .ok : .mismatch
                }
            } catch {
                return .error(error.localizedDescription)
            }
        }.value
    }

    /// Re-vérifie un téléchargement terminé (ex. après une vérification erronée).
    func reverify(_ url: URL) {
        guard let item = item(url), case .finished(let file) = item.state, let checksum = item.checksum else { return }
        verify(url, file: file, expected: checksum)
    }

    nonisolated private static func fullDigest(of file: URL, algorithm: DownloadItem.Checksum.Algorithm) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let digest: String
        switch algorithm {
        case .sha256:
            var hasher = SHA256()
            while let chunk = try handle.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty { hasher.update(data: chunk) }
            digest = hasher.finalize().hexString
        default:
            var hasher = Insecure.SHA1()
            while let chunk = try handle.read(upToCount: 8 * 1024 * 1024), !chunk.isEmpty { hasher.update(data: chunk) }
            digest = hasher.finalize().hexString
        }
        return digest
    }

    private func updateProgress(_ source: URL, _ taskID: Int, _ received: Int64, _ total: Int64) {
        guard tasks[source]?.taskIdentifier == taskID,
              case .downloading(var p)? = state(of: source) else { return }
        p.received = received
        if total > 0 { p.total = total }
        set(source, .downloading(p))
    }

    private func finish(_ source: URL, _ taskID: Int, _ result: Result<URL, Error>) {
        guard tasks[source]?.taskIdentifier == taskID else { return }   // annulé / mis en pause : ignoré
        tasks[source] = nil
        defer { pump() }   // une place se libère
        switch result {
        case .success(let file):
            set(source, .finished(file))
            LocalFiles.shared.rescan()
            _ = NSApp.requestUserAttention(.informationalRequest)
            if let expected = item(source)?.checksum, !expected.value.isEmpty {
                verify(source, file: file, expected: expected)
            } else {
                AutoSync.shared.downloadFinished(source: source, file: file, ok: true)
            }
        case .failure(let error):
            if (error as? URLError)?.code == .cancelled {
                items.removeAll { $0.source == source }
                AutoSync.shared.downloadFailed(source: source)
            } else {
                // Coupure réseau : on garde de quoi reprendre au lieu de repartir de zéro.
                if let data = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
                    resumeData[source] = data
                    interrupted[source] = state(of: source)?.progress
                }
                set(source, .failed(error.localizedDescription))
            }
        }
    }
}

/// Délégué URLSession (thread d'arrière-plan) : progression + déplacement du fichier final.
final class DownloadBridge: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    struct Job {
        let source: URL
        let destination: URL
        var lastReport: Date = .distantPast
    }

    var onProgress: (@Sendable (URL, Int, Int64, Int64) -> Void)?
    var onFinish: (@Sendable (URL, Int, Result<URL, Error>) -> Void)?

    private let lock = NSLock()
    private var jobs: [Int: Job] = [:]

    /// « Nom 2.pkg », « Nom 3.pkg »… : premier nom libre.
    private static func freeName(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent(), ext = url.pathExtension
        let base = url.deletingPathExtension().lastPathComponent
        var n = 2
        while true {
            let candidate = folder.appending(path: "\(base) \(n)" + (ext.isEmpty ? "" : ".\(ext)"))
            if !FileManager.default.fileExists(atPath: candidate.path) { return candidate }
            n += 1
        }
    }

    func register(_ task: URLSessionTask, source: URL, destination: URL) {
        lock.withLock { jobs[task.taskIdentifier] = Job(source: source, destination: destination) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                    totalBytesExpectedToWrite: Int64) {
        let id = downloadTask.taskIdentifier
        let source: URL? = lock.withLock {
            guard var job = jobs[id] else { return nil }
            let now = Date()
            guard now.timeIntervalSince(job.lastReport) > 0.25 else { return nil }
            job.lastReport = now
            jobs[id] = job
            return job.source
        }
        if let source {
            onProgress?(source, id, totalBytesWritten, totalBytesExpectedToWrite)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didResumeAtOffset fileOffset: Int64, expectedTotalBytes: Int64) {
        let id = downloadTask.taskIdentifier
        if let source = lock.withLock({ jobs[id]?.source }) {
            onProgress?(source, id, fileOffset, expectedTotalBytes)
        }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                    didFinishDownloadingTo location: URL) {
        let id = downloadTask.taskIdentifier
        guard let job = lock.withLock({ jobs.removeValue(forKey: id) }) else { return }

        if let http = downloadTask.response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            onFinish?(job.source, id, .failure(URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "HTTP \(http.statusCode)"
            ])))
            return
        }

        // Le fichier temporaire est supprimé à la fin de ce callback : on le déplace maintenant.
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: job.destination.deletingLastPathComponent(),
                                   withIntermediateDirectories: true)
            // Un fichier déjà là va à la Corbeille, jamais supprimé ; s'il n'y a pas de Corbeille
            // (certains volumes réseau), le nouveau fichier prend un autre nom.
            var destination = job.destination
            if fm.fileExists(atPath: destination.path) {
                do { try fm.trashItem(at: destination, resultingItemURL: nil) }
                catch { destination = Self.freeName(for: destination) }
            }
            try fm.moveItem(at: location, to: destination)
            onFinish?(job.source, id, .success(destination))
        } catch {
            onFinish?(job.source, id, .failure(error))
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let id = task.taskIdentifier
        guard let job = lock.withLock({ jobs.removeValue(forKey: id) }) else { return }
        onFinish?(job.source, id, .failure(error))
    }
}
