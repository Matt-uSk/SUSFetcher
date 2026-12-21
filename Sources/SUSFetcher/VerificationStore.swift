import Foundation
import Observation

/// Résultat des contrôles d'intégrité, gardé sur le disque : un fichier corrompu ne doit pas être
/// repris pour bon au lancement suivant parce qu'il a le bon nom et la bonne taille.
///
/// Un résultat n'est valable que pour le fichier exact contrôlé (chemin + taille + date de modification).
@Observable
@MainActor
final class VerificationStore {
    static let shared = VerificationStore()

    enum Status: String, Codable, Sendable {
        case verified       // contrôle complet réussi
        case pending        // contrôle pas terminé (app quittée, chunklist injoignable…)
        case mismatch       // contenu incorrect
    }

    private struct Record: Codable {
        let status: Status
        let size: Int64
        let modified: Double
    }

    private struct Content: Codable {
        var records: [String: Record] = [:]
        /// Nombre de contrôles ratés d'affilée par URL source.
        var failures: [String: Int] = [:]
    }

    /// Au-delà, la synchro automatique arrête de retélécharger le même fichier.
    static let maxFailures = 3

    private var content = Content()
    @ObservationIgnored private let fileURL: URL

    init() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appending(path: "SUSFetcher", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        fileURL = dir.appending(path: "verifications.json")
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode(Content.self, from: data) {
            content = decoded
        }
    }

    func status(of file: URL) -> Status? {
        guard let record = content.records[file.path], let stamp = Self.stamp(file),
              stamp.size == record.size, stamp.modified == record.modified else { return nil }
        return record.status
    }

    func set(_ status: Status, for file: URL, source: URL) {
        guard let stamp = Self.stamp(file) else { return }
        content.records[file.path] = Record(status: status, size: stamp.size, modified: stamp.modified)
        switch status {
        case .verified: content.failures[source.absoluteString] = nil
        case .mismatch: content.failures[source.absoluteString, default: 0] += 1
        case .pending: break
        }
        save()
    }

    func hasFailedTooOften(_ source: URL) -> Bool {
        (content.failures[source.absoluteString] ?? 0) >= Self.maxFailures
    }

    private func save() {
        content.records = content.records.filter { FileManager.default.fileExists(atPath: $0.key) }
        if let data = try? JSONEncoder().encode(content) { try? data.write(to: fileURL, options: .atomic) }
    }

    nonisolated private static func stamp(_ file: URL) -> (size: Int64, modified: Double)? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
              let size = (attrs[.size] as? NSNumber)?.int64Value,
              let date = attrs[.modificationDate] as? Date else { return nil }
        return (size, date.timeIntervalSince1970)
    }
}
