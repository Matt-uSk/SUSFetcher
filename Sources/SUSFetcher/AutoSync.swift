import AppKit
import Foundation
import Observation
import ServiceManagement
import SwiftUI
import UserNotifications

/// Synchronisation automatique des collections : à intervalle régulier, recharge le catalogue et
/// les firmwares, télécharge la dernière version de chaque élément, et (option) met à la Corbeille
/// les anciennes versions **que la synchro a elle-même téléchargées**.
///
/// Garde-fous de la suppression :
/// - seuls les fichiers enregistrés dans le manifeste de la synchro sont concernés (jamais ceux de l'utilisateur) ;
/// - uniquement quand la nouvelle version est présente sur le disque et vérifiée (empreinte) ;
/// - jamais un fichier qui est la version actuelle d'un autre élément synchronisé (ex. IPSW Mac universel) ;
/// - mise à la Corbeille, pas de suppression définitive.
@Observable
@MainActor
final class AutoSync {
    static let shared = AutoSync()

    enum Frequency: Int, CaseIterable, Identifiable {
        case hourly = 3600, sixHours = 21_600, twelveHours = 43_200, daily = 86_400, weekly = 604_800
        var id: Int { rawValue }
        var interval: TimeInterval { TimeInterval(rawValue) }

        @MainActor var label: String {
            switch self {
            case .hourly: tr("Toutes les heures", "Every hour")
            case .sixHours: tr("Toutes les 6 heures", "Every 6 hours")
            case .twelveHours: tr("Toutes les 12 heures", "Every 12 hours")
            case .daily: tr("Une fois par jour", "Once a day")
            case .weekly: tr("Une fois par semaine", "Once a week")
            }
        }
    }

    private enum Key {
        static let frequency = "autoSyncFrequency"
        static let deleteOld = "autoSyncDeleteOld"
        static let lastSync = "autoSyncLast"
        static let lastByCollection = "autoSyncLastByCollection"
    }

    var frequency: Frequency = Frequency(rawValue: UserDefaults.standard.integer(forKey: Key.frequency)) ?? .daily {
        didSet { UserDefaults.standard.set(frequency.rawValue, forKey: Key.frequency) }
    }

    var deleteOldVersions: Bool = UserDefaults.standard.bool(forKey: Key.deleteOld) {
        didSet {
            UserDefaults.standard.set(deleteOldVersions, forKey: Key.deleteOld)
            if deleteOldVersions { pruneAll() }
        }
    }

    private(set) var lastSync: Date? = UserDefaults.standard.object(forKey: Key.lastSync) as? Date
    /// Dernière synchro par collection (UUID → timestamp).
    private(set) var lastSyncByCollection: [String: Double] =
        UserDefaults.standard.dictionary(forKey: Key.lastByCollection) as? [String: Double] ?? [:]
    private(set) var isSyncing = false
    private(set) var lastSummary: String?
    private(set) var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled

    @ObservationIgnored private var timer: Timer?
    /// Téléchargements lancés par la synchro : URL source → clés d'éléments (« collection|élément »).
    @ObservationIgnored private var pending: [URL: [String]] = [:]
    @ObservationIgnored private var manifest = Manifest.load()
    /// Collections dont les sources étaient injoignables → prochain essai.
    @ObservationIgnored private var retryAfter: [UUID: Date] = [:]
    private static let retryDelay: TimeInterval = 15 * 60

    var hasSyncedCollections: Bool { CollectionsStore.shared.collections.contains(where: \.autoSync) }

    // MARK: Réglages effectifs par collection

    func frequency(for collection: ItemCollection) -> Frequency {
        collection.syncFrequency.flatMap(Frequency.init(rawValue:)) ?? frequency
    }

    func deletesOldVersions(_ collectionID: UUID) -> Bool {
        CollectionsStore.shared.collection(collectionID)?.deleteOldVersions ?? deleteOldVersions
    }

    func lastSync(of collectionID: UUID) -> Date? {
        lastSyncByCollection[collectionID.uuidString].map { Date(timeIntervalSince1970: $0) }
    }

    func nextSync(of collection: ItemCollection) -> Date {
        (lastSync(of: collection.id) ?? .distantPast).addingTimeInterval(frequency(for: collection).interval)
    }

    /// Prochaine synchro, toutes collections confondues.
    var nextSync: Date? {
        CollectionsStore.shared.collections.filter(\.autoSync).map(nextSync(of:)).min()
    }

    // MARK: Planification

    /// Appelé au lancement : vérifie toutes les minutes si une synchro est due.
    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            Task { @MainActor in AutoSync.shared.tick() }
        }
        // Premier passage un peu après le lancement (le catalogue se charge déjà).
        Task {
            try? await Task.sleep(for: .seconds(20))
            tick()
        }
    }

    /// Synchronise les collections dont la fréquence est échue.
    func tick() {
        guard !isSyncing else { return }
        let due = CollectionsStore.shared.collections.filter {
            $0.autoSync && nextSync(of: $0) <= .now && (retryAfter[$0.id] ?? .distantPast) <= .now
        }
        guard !due.isEmpty else { return }
        Task { await sync(collections: Set(due.map(\.id))) }
    }

    // MARK: Synchronisation

    /// Synchronise toutes les collections en mode auto, ou une seule (`only`).
    func sync(only collectionID: UUID? = nil) async {
        await sync(collections: collectionID.map { [$0] })
    }

    private func sync(collections ids: Set<UUID>?) async {
        guard !isSyncing else { return }
        let targets = CollectionsStore.shared.collections.filter {
            $0.autoSync && (ids == nil || ids!.contains($0.id))
        }
        guard !targets.isEmpty else { return }

        isSyncing = true
        defer { isSyncing = false }

        let catalogOK = await CatalogModel.shared.refresh()
        LocalFiles.shared.rescan()

        var lines: [String] = []        // nouvelles versions (notification)
        var problems: [String] = []     // affichés dans les réglages
        var started = 0
        var synced = 0
        for collection in targets {
            var needsCatalog = false, deviceCount = 0, devicesOK = 0
            for item in collection.items {
                switch item {
                case .device(let identifier, _):
                    deviceCount += 1
                    if await IPSWModel.shared.refreshFirmwares(identifier) { devicesOK += 1 }
                case .catalog:
                    needsCatalog = true
                }
            }
            // Hors ligne : ne rien conclure (« à jour ») et réessayer bientôt, sans attendre un cycle entier.
            if (needsCatalog && !catalogOK) || (deviceCount > 0 && devicesOK == 0) {
                retryAfter[collection.id] = Date().addingTimeInterval(Self.retryDelay)
                problems.append(tr("\(collection.name) : serveurs injoignables, nouvel essai dans 15 min.",
                                   "\(collection.name): servers unreachable, retrying in 15 min."))
                continue
            }
            retryAfter[collection.id] = nil
            synced += 1

            let plan = BulkPlan(collectionName: collection.name)
            await plan.build(from: collection)

            // Un fichier déjà présent doit avoir passé le contrôle complet (fait une seule fois) avant de
            // servir de référence : les anciennes versions sont mises à la Corbeille sur cette base.
            var trusted: Set<String> = []
            var foundCorrupted = false
            for entry in plan.entries {
                guard let existing = entry.existing, let url = entry.url else { continue }
                switch await DownloadManager.shared.ensureVerified(existing, source: url, checksum: entry.checksum) {
                case .ok: trusted.insert(existing.path)
                case .mismatch: foundCorrupted = true
                case .running, .error: break      // contrôle impossible pour l'instant : à refaire
                }
            }
            if foundCorrupted { await plan.build(from: collection) }   // les fichiers corrompus sont à reprendre

            for entry in plan.entries {
                guard entry.existing == nil, let url = entry.url,
                      VerificationStore.shared.hasFailedTooOften(url) else { continue }
                plan.blocked.insert(url)
                problems.append(tr("\(entry.label) \(entry.version) : contrôle raté plusieurs fois, téléchargement automatique suspendu.",
                                   "\(entry.label) \(entry.version): failed verification several times, automatic download suspended."))
            }

            for entry in plan.entries where entry.kind != nil {
                let keys = entry.itemIDs.map { Self.key(collection.id, $0) }
                if let existing = entry.existing {
                    // Dernière version déjà présente et contrôlée : elle devient la version de référence.
                    guard trusted.contains(existing.path) else { continue }
                    for k in keys { manifest.latestPath[k] = existing.path }
                } else if let url = entry.url, !plan.blocked.contains(url) {
                    pending[url, default: []].append(contentsOf: keys)
                }
            }
            let count = plan.toDownload.count
            plan.start(showDownloads: false)
            started += count
            lastSyncByCollection[collection.id.uuidString] = Date().timeIntervalSince1970
            if count > 0 {
                lines.append(tr("\(collection.name) : \(count) nouvelle(s) version(s) (\(formatBytes(plan.totalBytes)))",
                                "\(collection.name): \(count) new version(s) (\(formatBytes(plan.totalBytes)))"))
            }
        }
        manifest.save()

        if synced > 0 {
            lastSync = .now
            UserDefaults.standard.set(lastSync, forKey: Key.lastSync)
            UserDefaults.standard.set(lastSyncByCollection, forKey: Key.lastByCollection)
        }
        let report = lines + problems
        lastSummary = report.isEmpty ? tr("Tout est à jour.", "Everything is up to date.")
                                     : report.joined(separator: "\n")
        if started > 0 {
            notify(title: tr("Synchronisation SUS Fetcher", "SUS Fetcher sync"), body: lines.joined(separator: "\n"))
        }
        pruneAll()
    }

    // MARK: Fin des téléchargements (appelé par DownloadManager)

    /// `ok` : téléchargement terminé et empreinte vérifiée (ou pas d'empreinte à vérifier).
    func downloadFinished(source: URL, file: URL, ok: Bool) {
        guard let keys = pending.removeValue(forKey: source) else { return }
        for k in keys {
            manifest.records[k, default: []].removeAll { $0 == file.path }
            manifest.records[k, default: []].append(file.path)
            // Corrompu ou pas encore contrôlé : pas une référence, on ne touche pas aux anciennes versions.
            if ok { manifest.latestPath[k] = file.path }
        }
        manifest.save()
        guard ok else { return }
        for key in keys { prune(key) }
    }

    func downloadFailed(source: URL) {
        pending.removeValue(forKey: source)
    }

    // MARK: Anciennes versions

    private func pruneAll() {
        for key in Array(manifest.latestPath.keys) { prune(key) }
    }

    /// Après activation de la suppression sur une collection.
    func pruneCollection(_ id: UUID) {
        for key in Array(manifest.latestPath.keys) where key.hasPrefix(id.uuidString + "|") { prune(key) }
    }

    private func prune(_ key: String) {
        guard let collectionID = UUID(uuidString: String(key.prefix { $0 != "|" })),
              deletesOldVersions(collectionID),
              let latest = manifest.latestPath[key],
              FileManager.default.fileExists(atPath: latest),
              let records = manifest.records[key] else { return }
        // La version de référence doit être saine : ni corrompue, ni en attente de contrôle.
        switch VerificationStore.shared.status(of: URL(fileURLWithPath: latest)) {
        case .mismatch?, .pending?: return
        case .verified?, nil: break
        }

        // Fichiers qui sont la version actuelle d'un élément synchronisé : intouchables.
        let protected = Set(manifest.latestPath.values)
        var kept: [String] = []
        var trashed = 0
        for path in records {
            if path == latest || protected.contains(path) || !FileManager.default.fileExists(atPath: path) {
                if FileManager.default.fileExists(atPath: path) { kept.append(path) }
                continue
            }
            let url = URL(fileURLWithPath: path)
            if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil {
                trashed += 1
                Self.removeFolderIfEmpty(url.deletingLastPathComponent())
            } else {
                kept.append(path)
            }
        }
        manifest.records[key] = kept
        manifest.save()
        if trashed > 0 { LocalFiles.shared.rescan() }
    }

    /// Sous-dossier de version laissé vide par la Corbeille (rmdir échoue s'il reste quoi que ce soit).
    private static func removeFolderIfEmpty(_ folder: URL) {
        let root = DownloadManager.shared.destinationFolder.standardizedFileURL.path
        let path = folder.standardizedFileURL.path
        guard path.hasPrefix(root + "/"), folder.lastPathComponent != "IPSW" else { return }
        _ = rmdir(path)
    }

    private static func key(_ collection: UUID, _ item: String) -> String { "\(collection.uuidString)|\(item)" }

    // MARK: Ouverture à la connexion

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            let alert = NSAlert()
            alert.messageText = tr("Impossible de modifier l'ouverture à la connexion", "Could not change Open at Login")
            alert.informativeText = error.localizedDescription
            _ = alert.runModal()
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    // MARK: Notifications

    private var notificationsAvailable: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func requestNotificationPermission() {
        guard notificationsAvailable else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    private func notify(title: String, body: String) {
        guard notificationsAvailable else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }

    // MARK: Manifeste (fichiers téléchargés par la synchro)

    private struct Manifest: Codable {
        /// clé d'élément → chemins des fichiers que la synchro a téléchargés pour lui
        var records: [String: [String]] = [:]
        /// clé d'élément → chemin de la version actuelle
        var latestPath: [String: String] = [:]

        private static var url: URL {
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appending(path: "SUSFetcher/sync-manifest.json")
        }

        static func load() -> Manifest {
            guard let data = try? Data(contentsOf: url),
                  let decoded = try? JSONDecoder().decode(Manifest.self, from: data) else { return Manifest() }
            return decoded
        }

        func save() {
            if let data = try? JSONEncoder().encode(self) { try? data.write(to: Self.url, options: .atomic) }
        }
    }
}

/// Onglet « Synchronisation » des réglages.
struct AutoSyncSettingsSection: View {
    let sync: AutoSync

    var body: some View {
        Section {
            Picker(tr("Fréquence par défaut", "Default frequency"), selection: Binding(sync, \.frequency)) {
                ForEach(AutoSync.Frequency.allCases) { Text($0.label).tag($0) }
            }
            Toggle(isOn: Binding(sync, \.deleteOldVersions)) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Supprimer les anciennes versions (par défaut)", "Delete old versions (default)"))
                    Text(tr("Mises à la Corbeille, une fois la nouvelle version téléchargée et vérifiée. Seuls les fichiers téléchargés par la synchronisation sont concernés.",
                            "Moved to the Trash once the new version is downloaded and verified. Only files downloaded by sync are affected."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Toggle(isOn: Binding(get: { sync.launchAtLogin }, set: { sync.setLaunchAtLogin($0) })) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("Ouvrir SUS Fetcher à l'ouverture de session", "Open SUS Fetcher at login"))
                    Text(tr("La synchronisation ne tourne que lorsque l'app est ouverte.",
                            "Sync only runs while the app is open."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(tr("Synchronisation automatique", "Automatic sync"))
        } footer: {
            Text(tr("La synchronisation s'active par collection, avec la roue crantée ⚙︎ au bout de son titre dans la barre latérale. Chaque collection peut aussi avoir sa propre fréquence et son propre choix pour les anciennes versions ; sinon ces réglages s'appliquent.",
                    "Sync is enabled per collection with the ⚙︎ button at the end of its title in the sidebar. Each collection can also have its own frequency and old-versions choice; otherwise these settings apply."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }

        Section(tr("État", "Status")) {
            let synced = CollectionsStore.shared.collections.filter(\.autoSync)
            if synced.isEmpty {
                LabeledContent(tr("Collections synchronisées", "Synced collections")) {
                    Text(tr("Aucune", "None")).foregroundStyle(.secondary)
                }
            }
            ForEach(synced) { c in
                LabeledContent(c.name) {
                    Text(sync.frequency(for: c).label
                         + (sync.deletesOldVersions(c.id) ? tr(" · corbeille", " · trash") : ""))
                        .foregroundStyle(.secondary)
                }
            }
            LabeledContent(tr("Dernière synchronisation", "Last sync")) {
                Text(sync.lastSync.map(format) ?? "—").foregroundStyle(.secondary)
            }
            LabeledContent(tr("Prochaine synchronisation", "Next sync")) {
                Text(sync.nextSync.map { $0 <= .now ? tr("Dès que possible", "As soon as possible") : format($0) } ?? "—")
                    .foregroundStyle(.secondary)
            }
            if let summary = sync.lastSummary {
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            HStack {
                if sync.isSyncing {
                    ProgressView().controlSize(.small)
                    Text(tr("Synchronisation…", "Syncing…")).foregroundStyle(.secondary)
                }
                Spacer()
                Button(tr("Synchroniser maintenant", "Sync Now")) { Task { await sync.sync() } }
                    .disabled(sync.isSyncing || synced.isEmpty)
            }
        }
    }

    private func format(_ date: Date) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened).locale(AppSettings.shared.locale))
    }
}
