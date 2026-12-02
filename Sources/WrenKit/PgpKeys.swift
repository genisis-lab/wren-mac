import Foundation

/// A public key kept in Wren: someone else's saved key, or the one the person publishes (Feature.pgpKeys).
public struct PgpKey: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    public var fingerprint: String
    public var name: String
    public var emails: [String]
    public var armored: String
    public var createdAt: Date?

    public init(id: String, fingerprint: String, name: String = "", emails: [String] = [], armored: String = "", createdAt: Date? = nil) {
        self.id = id
        self.fingerprint = fingerprint
        self.name = name
        self.emails = emails
        self.armored = armored
        self.createdAt = createdAt
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        fingerprint = try c.decodeIfPresent(String.self, forKey: .fingerprint) ?? ""
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        emails = try c.decodeIfPresent([String].self, forKey: .emails) ?? []
        armored = try c.decodeIfPresent(String.self, forKey: .armored) ?? ""
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    }

    private enum Keys: String, CodingKey { case id, fingerprint, name, emails, armored, createdAt }
}

/// The private key backup the server holds, as PgpBackup/set answers: which key, not the key itself.
public struct PgpBackupStatus: Codable, Hashable, Sendable {
    public var fingerprint: String
    public var updatedAt: Date?
}

extension JMAPClient {
    /// The public keys saved for other people, in the server's order.
    public func pgpSavedKeys(account: String) async throws -> [PgpKey] {
        let r = try await call([("PgpKey/get", ["accountId": .string(account), "ids": nil])])
        return try (r[0]["list"] ?? []).decode([PgpKey].self)
    }

    /// Save someone's public key. `replaced` is true when the server already had that key (it keeps its id).
    /// The server refuses a private key or anything that isn't a key, in its own words.
    public func savePgpKey(armored: String, account: String) async throws -> (key: PgpKey, replaced: Bool) {
        let r = try await call([("PgpKey/set", ["accountId": .string(account), "create": ["key": ["armored": .string(armored)]]])])
        try checkSet(r[0])
        guard let made = r[0]["created"]?["key"] else { throw JMAPError.badResponse }
        return (try made.decode(PgpKey.self), made["updated"]?.bool ?? false)
    }

    public func deletePgpKey(id: String, account: String) async throws {
        let r = try await call([("PgpKey/set", ["accountId": .string(account), "destroy": [.string(id)]])])
        try checkSet(r[0])
    }

    /// Back up the key (still protected by its passphrase), or remove the backup with nil. The server refuses
    /// a key that isn't protected or isn't the person's, and a different key when one is already backed up.
    public func setPgpBackup(armored: String?, account: String) async throws -> PgpBackupStatus? {
        let r = try await call([("PgpBackup/set", ["accountId": .string(account), "armored": armored.map(JSON.string) ?? .null])])
        guard let backup = r[0]["backup"], backup != .null else { return nil }
        return try backup.decode(PgpBackupStatus.self)
    }

    /// The public key the person publishes for others to find, if any.
    public func pgpPublished(account: String) async throws -> PgpKey? {
        let r = try await call([("PgpPublished/get", ["accountId": .string(account), "ids": nil])])
        return try r[0]["list"]?.array?.first?.decode(PgpKey.self)
    }

    /// Publish a public key, or stop publishing with nil.
    public func setPgpPublished(armored: String?, account: String) async throws -> PgpKey? {
        let r = try await call([("PgpPublished/set", ["accountId": .string(account), "armored": armored.map(JSON.string) ?? .null])])
        guard let published = r[0]["published"], published != .null else { return nil }
        return try published.decode(PgpKey.self)
    }
}

extension BodyPart {
    /// Whether this attachment is someone's public key: the web's test (a key file type, or a .asc file that
    /// isn't a signature or an encrypted message).
    public var isPublicKeyFile: Bool {
        if type.lowercased() == "application/pgp-keys" { return true }
        let lower = (name ?? "").lowercased()
        guard lower.hasSuffix(".asc"), lower != "signature.asc", lower != "encrypted.asc" else { return false }
        return !type.lowercased().contains("pgp-signature") && !type.lowercased().contains("pgp-encrypted")
    }
}
