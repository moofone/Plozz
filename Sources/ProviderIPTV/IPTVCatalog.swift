import CoreModels
import CoreNetworking
import CryptoKit
import Foundation
import SQLite3

struct IPTVRecord: Codable, Sendable {
    var item: MediaItem
    var parentID: String?
    var streamURL: URL?
    var headers: [String: String] = [:]
    var streamID: String?
    var container: String?
    var guideID: String?
    var guideName: String?
    var guideCountry: String?
    var guideLanguage: String?
    var channelNumber: Int?
    var isLive = false
    /// Fingerprint of the provider's listing entry this record was derived from. A refreshed
    /// listing re-derives only entries whose stamp changed; unchanged ones keep their details.
    var listingStamp: String?
    /// The movie or series name exactly as the panel lists it, kept so a title without an id can be searched for
    /// on TMDB with what the cleaned title drops (a second title in its own script, event dates, the `SOC` code).
    var listingName: String?
}

/// Order-independent fingerprint of a whole listing (ids + stamps). Equal fingerprints mean the
/// provider's catalogue listing did not change, so nothing derived from it needs rebuilding.
struct IPTVListingFingerprint {
    private(set) var count = 0
    private var sum: UInt64 = 0

    mutating func add(_ record: IPTVRecord) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in record.item.id.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        hash = (hash ^ 0x1f) &* 0x100_0000_01b3
        for byte in (record.listingStamp ?? "").utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        sum = sum &+ hash
        count += 1
    }

    var text: String { "\(count):\(String(sum, radix: 16))" }
}

/// Confined to IPTVClient. Pages are decoded on demand; credential-bearing
/// delivery URLs are sealed separately from the searchable catalogue columns.
final class IPTVCatalog {
    enum Table: String { case entries, incoming }
    private(set) var db: OpaquePointer?
    private let key: SymmetricKey
    static let maximumRetainedJournalBytes = 4 * 1_024 * 1_024
    static let maximumLineupBytes = 64 * 1_024 * 1_024
    private let url: URL
    private let storageLifecycle: ApplicationStorageLifecycle?
    private var importID: UUID?
    private var importNeedsCleanup = false
    private var writeStatements: [String: OpaquePointer] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    private static let teardownQueue = DispatchQueue(label: "com.plozz.iptv.catalog-teardown", qos: .utility)
    private static let indexes = [
        ("catalogue_browse", "library,kind,title,id"),
        ("catalogue_parent", "parent,ordinal,id"),
        ("catalogue_recent", "library,added DESC"),
        ("catalogue_name", "library,kind,title COLLATE NOCASE,id"),
        ("catalogue_year", "library,kind,year,id"),
        ("catalogue_added", "library,kind,added,id"),
        ("catalogue_live", "live,title COLLATE NOCASE,id")
    ]

    init(url: URL, key: Data, storageLifecycle: ApplicationStorageLifecycle? = nil) throws {
        self.url = url
        self.key = SymmetricKey(data: key)
        self.storageLifecycle = storageLifecycle
        // The owning actor must register before its first database access.
        if storageLifecycle == nil { try open() }
    }

    private func open() throws {
        if let db, sqlite3_get_autocommit(db) == 0 { return }
        try storageLifecycle?.checkAccess()
        guard db == nil else { return }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        IPTVCatalogStorage.retain(url)
        var handle: OpaquePointer?
        guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
                == SQLITE_OK, let handle else {
            let error = Self.databaseError(sqlite3_extended_errcode(handle))
            if let handle { Self.retire(handle, url: url) }
            else { IPTVCatalogStorage.release(url) }
            throw error
        }
        db = handle
        do {
            // A previous connection may still be completing its off-main WAL checkpoint.
            try execute("PRAGMA busy_timeout=15000")
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA journal_size_limit=\(Self.maximumRetainedJournalBytes)")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA cache_size=-4096")
            try execute("PRAGMA temp_store=FILE")
            try execute("""
                CREATE TABLE IF NOT EXISTS entries (
                    id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                    parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                    ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS state (key TEXT PRIMARY KEY, value TEXT NOT NULL);
                CREATE TABLE IF NOT EXISTS details_state (
                    id TEXT PRIMARY KEY, library TEXT NOT NULL, stamp TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS lineup (
                    key TEXT PRIMARY KEY, token TEXT NOT NULL, payload BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS played_facts (
                    id TEXT PRIMARY KEY, revision TEXT NOT NULL, payload TEXT NOT NULL
                );
                CREATE TABLE IF NOT EXISTS title_matches (
                    id TEXT PRIMARY KEY, query TEXT NOT NULL, tmdb TEXT, checked REAL NOT NULL
                );
                """)
            try createIndexes()
        } catch {
            db = nil
            Self.retire(handle, url: url)
            throw error
        }
    }

    deinit {
        if let db { Self.retire(db, url: url, statements: Array(writeStatements.values)) }
    }

    private static func retire(_ db: OpaquePointer, url: URL, statements: [OpaquePointer] = []) {
        let teardown = ConnectionTeardown(db: db, url: url, statements: statements)
        if Thread.isMainThread {
            teardownQueue.async { teardown.close() }
        } else {
            teardown.close()
        }
    }

    // Ownership transfers only after the catalogue has stopped using every handle.
    // SQLite close may checkpoint the WAL; never make view teardown wait for disk I/O.
    private struct ConnectionTeardown: @unchecked Sendable {
        let db: OpaquePointer
        let url: URL
        let statements: [OpaquePointer]

        func close() {
            for statement in statements { sqlite3_finalize(statement) }
            let status = sqlite3_close(db)
            if status != SQLITE_OK {
                PlozzLog.networking.error("IPTV catalogue close failed sqlite=\(status)")
            } else {
                IPTVCatalogStorage.release(url)
            }
        }
    }

    func execute(_ sql: String, cancellable: Bool = false) throws {
        try open()
        if cancellable {
            let context = storageLifecycle.map { Unmanaged.passUnretained($0).toOpaque() }
            sqlite3_progress_handler(db, 1_000, { context in
                if Task.isCancelled { return 1 }
                guard let context else { return 0 }
                return Unmanaged<ApplicationStorageLifecycle>.fromOpaque(context).takeUnretainedValue().isActive ? 0 : 1
            }, context)
        }
        defer { if cancellable { sqlite3_progress_handler(db, 0, nil, nil) } }
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
            let code = sqlite3_extended_errcode(db)
            if code & 0xff == SQLITE_INTERRUPT {
                try Task.checkCancellation()
                try storageLifecycle?.checkAccess()
            }
            throw Self.databaseError(code)
        }
    }

    /// Run on the client's actor, not during synchronous provider construction.
    /// A busy reader keeps its snapshot; never unlink or force-reset SQLite files.
    @discardableResult
    func reclaimJournal() -> Bool {
        guard db != nil, storageLifecycle?.isActive != false else { return false }
        sqlite3_busy_timeout(db, 0)
        defer { sqlite3_busy_timeout(db, 15_000) }
        return IPTVCatalogStorage.reclaimJournal(db: db, url: url)
    }

    func insert(_ record: IPTVRecord, overwrite: Bool = true, into table: Table = .entries) throws {
        try storageLifecycle?.checkAccess()
        if !overwrite, try contains(record.item.id, in: table) { return }
        let changesLive = try table == .entries && (record.isLive
            || count(where: "id = ? AND live = 1", values: [record.item.id]) > 0)
        let data = try JSONEncoder().encode(record)
        guard let sealed = try AES.GCM.seal(data, using: key).combined else { throw IPTVError.storage }
        let item = record.item
        let sql = """
            INSERT OR \(overwrite ? "REPLACE" : "IGNORE") INTO \(table.rawValue)
            (id,kind,library,parent,title,year,added,ordinal,live,payload) VALUES(?,?,?,?,?,?,?,?,?,?)
            """
        let statement = try writeStatement(sql)
        defer { resetWriteStatement(statement) }
        try bind([item.id, item.kind.rawValue, item.libraryID ?? "", record.parentID, item.title,
                  String(item.productionYear ?? 0), String(item.librarySortValues?.dateAdded?.timeIntervalSince1970 ?? 0),
                  String(item.episodeNumber ?? item.seasonNumber ?? 0),
                  record.isLive ? "1" : "0"], to: statement)
        let status = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 10, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        if changesLive { try invalidateLineup() }
    }

    /// A collision retires the ambiguous legacy ID for every endpoint, independent of playlist order.
    func insertPlaylistLive(_ record: IPTVRecord, secrets: Set<String>, collidedIDs: inout Set<String>) throws {
        guard let url = record.streamURL else { throw IPTVError.malformed }
        let legacyID = record.item.id
        let fingerprint = IPTVMapping.playlistEndpointFingerprint(url, secrets: secrets)
        var incoming = record
        if !collidedIDs.contains(legacyID), try contains(legacyID, in: .incoming),
           var previous = try records(where: "id = ?", values: [legacyID], limit: 1, in: .incoming).first,
           let previousURL = previous.streamURL {
            let previousFingerprint = IPTVMapping.playlistEndpointFingerprint(previousURL, secrets: secrets)
            if previousFingerprint != fingerprint {
                collidedIDs.insert(legacyID)
                previous.item.id = legacyID + "-" + previousFingerprint.prefix(24)
                try insert(previous, into: .incoming)
                try dropFromImport(legacyID)
            }
        }
        if collidedIDs.contains(legacyID) { incoming.item.id = legacyID + "-" + fingerprint.prefix(24) }
        try insert(incoming, into: .incoming)
    }

    /// Changes when another connection commits to the catalogue.
    func dataVersion() throws -> Int64 {
        let statement = try prepare("PRAGMA data_version")
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        return sqlite3_column_int64(statement, 0)
    }

    /// The saved lineup, if one was written for exactly this catalogue state.
    func lineup(token: String) throws -> [IPTVLineupEntry]? {
        let statement = try prepare("SELECT payload FROM lineup WHERE key = 'live' AND token = ?")
        defer { sqlite3_finalize(statement) }
        try bind([token], to: statement)
        let status = sqlite3_step(statement)
        if status == SQLITE_DONE { return nil }
        guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard let bytes = sqlite3_column_blob(statement, 0) else { return nil }
        let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
        // An unreadable copy is a miss: the sealed records remain the source of truth.
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let opened = try? AES.GCM.open(box, using: key) else { return nil }
        return IPTVLineupEntry.decode(opened)
    }

    func saveLineup(_ entries: [IPTVLineupEntry], token: String) throws {
        try storageLifecycle?.checkAccess()
        guard let encoded = IPTVLineupEntry.encode(entries), encoded.count <= Self.maximumLineupBytes,
              let sealed = try AES.GCM.seal(encoded, using: key).combined else { return }
        let statement = try prepare("INSERT OR REPLACE INTO lineup(key,token,payload) VALUES('live',?,?)")
        defer { sqlite3_finalize(statement) }
        try bind([token], to: statement)
        let status = sealed.withUnsafeBytes {
            sqlite3_bind_blob(statement, 2, $0.baseAddress, Int32($0.count), Self.transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func invalidateLineup() throws {
        try setState("live-revision", UUID().uuidString)
        try execute("DELETE FROM lineup")
    }

    func record(_ id: String) throws -> IPTVRecord {
        guard let result = try records(where: "id = ?", values: [id], limit: 1).first else {
            throw AppError.notFound
        }
        return result
    }

    func records(
        where predicate: String, values: [String], order: String = "title COLLATE NOCASE, id",
        start: Int = 0, limit: Int = 200, in table: Table = .entries
    ) throws -> [IPTVRecord] {
        guard start >= 0, limit > 0 else { throw AppError.invalidResponse }
        let statement = try prepare(
            "SELECT payload FROM \(table.rawValue) WHERE \(predicate) ORDER BY \(order) LIMIT ? OFFSET ?"
        )
        defer { sqlite3_finalize(statement) }
        try bind(values + [String(min(limit, 2_000)), String(start)], to: statement)
        var records: [IPTVRecord] = []
        while true {
            try Task.checkCancellation()
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return records }
            guard status == SQLITE_ROW else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw IPTVError.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            let decoded = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key)
            records.append(try JSONDecoder().decode(IPTVRecord.self, from: decoded))
        }
    }

    func count(where predicate: String, values: [String] = [], in table: Table = .entries) throws -> Int {
        let statement = try prepare("SELECT COUNT(*) FROM \(table.rawValue) WHERE \(predicate)")
        defer { sqlite3_finalize(statement) }
        try bind(values, to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        return Int(sqlite3_column_int64(statement, 0))
    }

    func state(_ name: String) throws -> String? {
        let statement = try prepare("SELECT value FROM state WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        try bind([name], to: statement)
        let result = sqlite3_step(statement)
        if result == SQLITE_DONE { return nil }
        guard result == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard let value = sqlite3_column_text(statement, 0) else { throw IPTVError.storage }
        return String(cString: value)
    }

    func setState(_ name: String, _ value: String) throws {
        let statement = try prepare("INSERT OR REPLACE INTO state(key,value) VALUES(?,?)")
        defer { sqlite3_finalize(statement) }
        try bind([name, value], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    func removeState(_ name: String) throws {
        let statement = try prepare("DELETE FROM state WHERE key = ?")
        defer { sqlite3_finalize(statement) }
        try bind([name], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    /// The listing stamp an item's final details were fetched under; nil if never fetched.
    func detailsStamp(_ id: String) throws -> String? {
        let statement = try writeStatement("SELECT stamp FROM details_state WHERE id = ?")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW: return sqlite3_column_text(statement, 0).map { String(cString: $0) } ?? ""
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    func detailsFetched(_ id: String) throws -> Bool { try detailsStamp(id) != nil }

    /// Final details are stored once; this marker is what stops every later request for them.
    func markDetailsFetched(_ id: String, library: String, stamp: String) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO details_state(id,library,stamp) VALUES(?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, library, stamp], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    /// Manual rebuild: forget every details marker (and the saved listing fingerprints) so the next
    /// read fetches details again.
    func clearDetailsState() throws {
        try execute("DELETE FROM details_state")
        try execute("DELETE FROM state WHERE key LIKE '%-listing'")
    }

    /// Marks an incoming listing entry as unchanged since its details were fetched, so the
    /// committed catalogue keeps its stored row (and any seasons/episodes beneath it).
    func keepForImport(_ id: String) throws {
        let statement = try writeStatement("INSERT OR IGNORE INTO incoming_keep(id) VALUES(?)")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    /// Most files whose played facts are kept. Playing another one drops the file played longest ago.
    static let maximumPlayedFacts = 8_192

    /// Keeps what playback learned about a file. Listing imports leave the table alone.
    func storePlayedFacts(_ payload: String, id: String, revision: String, limit: Int = maximumPlayedFacts) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO played_facts(id,revision,payload) VALUES(?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, revision, payload], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        // A replaced row is inserted again with the highest rowid, so rowid order is the order files were last played.
        try execute("""
            DELETE FROM played_facts WHERE rowid IN (
                SELECT rowid FROM played_facts ORDER BY rowid DESC LIMIT -1 OFFSET \(max(limit, 0))
            )
            """)
    }

    /// Keeps what a TMDB search found for a title listed without an id: the id, or nil for no exact match.
    /// Listing imports leave the table alone, so a refresh does not search again.
    func storeTitleMatch(id: String, query: String, tmdb: String?, checked: Date) throws {
        let statement = try writeStatement("INSERT OR REPLACE INTO title_matches(id,query,tmdb,checked) VALUES(?,?,?,?)")
        defer { resetWriteStatement(statement) }
        try bind([id, query, tmdb, String(checked.timeIntervalSince1970)], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    /// Every saved title search, by item id.
    func titleMatches() throws -> [String: (query: String, tmdb: String?, checked: Date)] {
        let statement = try prepare("SELECT id, query, tmdb, checked FROM title_matches")
        defer { sqlite3_finalize(statement) }
        var result: [String: (query: String, tmdb: String?, checked: Date)] = [:]
        while true {
            let status = sqlite3_step(statement)
            if status == SQLITE_DONE { return result }
            guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
            guard let id = sqlite3_column_text(statement, 0), let query = sqlite3_column_text(statement, 1) else {
                throw IPTVError.storage
            }
            result[String(cString: id)] = (
                String(cString: query), sqlite3_column_text(statement, 2).map { String(cString: $0) },
                Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))
            )
        }
    }

    /// The TMDB ids found for these items.
    func matchedTMDBIDs(ids: [String]) throws -> [String: String] {
        var result: [String: String] = [:]
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            start += batch.count
            let statement = try prepare(
                "SELECT id, tmdb FROM title_matches WHERE tmdb IS NOT NULL AND id IN (\(repeatElement("?", count: batch.count).joined(separator: ",")))"
            )
            defer { sqlite3_finalize(statement) }
            try bind(batch, to: statement)
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
                guard let id = sqlite3_column_text(statement, 0), let tmdb = sqlite3_column_text(statement, 1) else {
                    throw IPTVError.storage
                }
                result[String(cString: id)] = String(cString: tmdb)
            }
        }
        return result
    }

    func playedFacts(ids: [String]) throws -> [String: (revision: String, payload: String)] {
        var result: [String: (revision: String, payload: String)] = [:]
        var start = 0
        while start < ids.count {
            let batch = Array(ids[start..<min(start + 500, ids.count)])
            start += batch.count
            let statement = try prepare(
                "SELECT id, revision, payload FROM played_facts WHERE id IN (\(repeatElement("?", count: batch.count).joined(separator: ",")))"
            )
            defer { sqlite3_finalize(statement) }
            try bind(batch, to: statement)
            while true {
                let status = sqlite3_step(statement)
                if status == SQLITE_DONE { break }
                guard status == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
                guard let id = sqlite3_column_text(statement, 0), let revision = sqlite3_column_text(statement, 1),
                      let payload = sqlite3_column_text(statement, 2) else { throw IPTVError.storage }
                result[String(cString: id)] = (String(cString: revision), String(cString: payload))
            }
        }
        return result
    }

    /// Leaves an incoming listing entry out of the committed catalogue, together with its stored row and anything
    /// stored beneath it.
    func dropFromImport(_ id: String) throws {
        for sql in ["DELETE FROM incoming WHERE id = ?", "DELETE FROM incoming_keep WHERE id = ?"] {
            let statement = try writeStatement(sql)
            defer { resetWriteStatement(statement) }
            try bind([id], to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        }
    }

    func remove(library: String) throws {
        let statement = try prepare("DELETE FROM entries WHERE library = ?")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    @discardableResult
    func beginImport() throws -> UUID {
        if importNeedsCleanup, importID == nil { try removeImportTable() }
        try execute("""
            CREATE TEMP TABLE incoming (
                id TEXT PRIMARY KEY, kind TEXT NOT NULL, library TEXT NOT NULL,
                parent TEXT, title TEXT NOT NULL, year INTEGER NOT NULL, added REAL NOT NULL,
                ordinal INTEGER NOT NULL, live INTEGER NOT NULL, payload BLOB NOT NULL
            )
            """)
        try execute("CREATE TEMP TABLE incoming_keep (id TEXT PRIMARY KEY)")
        let id = UUID()
        importID = id
        importNeedsCleanup = true
        return id
    }

    func checkImport(_ id: UUID) throws {
        guard importID == id else { throw CancellationError() }
        try storageLifecycle?.checkAccess()
        try Task.checkCancellation()
    }

    func discardImport(_ id: UUID? = nil) {
        if let id, id != importID { return }
        importID = nil
        guard db != nil else { return }
        do {
            if storageLifecycle?.isActive == false { try closeForSuspension() }
            else {
                try removeImportTable()
                reclaimJournal()
            }
        } catch { PlozzLog.networking.error("IPTV temporary catalogue could not be removed") }
    }

    private func removeImportTable() throws {
        for statement in writeStatements.values { sqlite3_finalize(statement) }
        writeStatements.removeAll()
        try execute("DROP TABLE IF EXISTS incoming")
        try execute("DROP TABLE IF EXISTS incoming_keep")
        importNeedsCleanup = false
    }

    func closeForSuspension() throws {
        guard let db else { return }
        importID = nil
        if sqlite3_get_autocommit(db) == 0 {
            guard sqlite3_exec(db, "ROLLBACK", nil, nil, nil) == SQLITE_OK else {
                throw Self.databaseError(sqlite3_extended_errcode(db))
            }
        }
        for statement in writeStatements.values { sqlite3_finalize(statement) }
        writeStatements.removeAll()
        let result = sqlite3_close(db)
        guard result == SQLITE_OK else { throw Self.databaseError(result) }
        self.db = nil
        importNeedsCleanup = false
        IPTVCatalogStorage.release(url)
    }

    func commitImport(
        library: String?, scope: String, listingFingerprint: String? = nil,
        progress: (Int) throws -> Void = { _ in }
    ) throws {
        let performance = PerformanceDiagnostics.shared.begin(.playlistCommit, provider: .iptv)
        var outcome = PerformanceDiagnostics.Outcome.failed
        var copied = 0
        defer {
            performance?.finish(Task.isCancelled ? .cancelled : outcome, metrics: .init(rows: copied))
        }
        try Task.checkCancellation()
        try progress(0)
        try execute("BEGIN IMMEDIATE")
        do {
            // A movie or series import leaves the saved live lineup valid.
            let replacesLive = try library.map {
                try count(where: "library = ? AND live = 1", values: [$0]) > 0
            } ?? true
            if try replacesLive || count(where: "live = 1", in: .incoming) > 0 { try invalidateLineup() }
            if let library { try removeReplacedEntries(library: library) }
            else {
                // Rebuild secondary indexes once, inside the same atomic replacement.
                for (name, _) in Self.indexes { try execute("DROP INDEX \(name)") }
                try execute("DELETE FROM entries")
            }
            // Report completed batches without publishing a partially replaced catalogue.
            var lastRowID: Int64 = 0
            while let nextRowID = try lastImportRow(after: lastRowID) {
                try Task.checkCancellation()
                try storageLifecycle?.checkAccess()
                try execute("""
                    INSERT INTO entries SELECT * FROM incoming
                    WHERE rowid > \(lastRowID) AND rowid <= \(nextRowID)
                    AND id NOT IN (SELECT id FROM incoming_keep)
                    """)
                copied += Int(sqlite3_changes(db))
                lastRowID = nextRowID
                try progress(copied)
            }
            if library == nil { try createIndexes() }
            try Task.checkCancellation()
            try storageLifecycle?.checkAccess()
            if let library { try forgetDetailsOfReplacedEntries(library: library) }
            if let listingFingerprint { try setState("\(scope)-listing", listingFingerprint) }
            try setState(scope, String(Date().timeIntervalSince1970))
            try setState("\(scope)-revision", UUID().uuidString)
            try execute("COMMIT")
            outcome = .succeeded
            reclaimJournal()
        } catch {
            outcome = IPTVPerformanceMetrics.outcome(for: error)
            if sqlite3_get_autocommit(db) == 0 {
                do { try execute("ROLLBACK") }
                catch { PlozzLog.networking.error("IPTV catalogue rollback failed") }
            }
            throw error
        }
    }

    /// Replaces a library's rows except entries whose listing is unchanged since their details were
    /// fetched, together with the seasons and episodes stored beneath those entries.
    private func removeReplacedEntries(library: String) throws {
        for kind in ["season", "episode"] {
            let statement = try prepare("""
                INSERT OR IGNORE INTO incoming_keep(id)
                SELECT id FROM entries WHERE library = ? AND kind = '\(kind)'
                AND parent IN (SELECT id FROM incoming_keep)
                """)
            defer { sqlite3_finalize(statement) }
            try bind([library], to: statement)
            guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        }
        let statement = try prepare("DELETE FROM entries WHERE library = ? AND id NOT IN (SELECT id FROM incoming_keep)")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    /// Details whose listing entry changed or disappeared are no longer final.
    private func forgetDetailsOfReplacedEntries(library: String) throws {
        let statement = try prepare("DELETE FROM details_state WHERE library = ? AND id NOT IN (SELECT id FROM incoming_keep)")
        defer { sqlite3_finalize(statement) }
        try bind([library], to: statement)
        guard sqlite3_step(statement) == SQLITE_DONE else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
    }

    private func createIndexes() throws {
        for (name, columns) in Self.indexes {
            try Task.checkCancellation()
            try execute("CREATE INDEX IF NOT EXISTS \(name) ON entries(\(columns))", cancellable: true)
        }
    }

    private func lastImportRow(after rowID: Int64) throws -> Int64? {
        let statement = try prepare("""
            SELECT MAX(rowid) FROM (
                SELECT rowid FROM incoming WHERE rowid > ? ORDER BY rowid LIMIT 500
            )
            """)
        defer { sqlite3_finalize(statement) }
        try bind([String(rowID)], to: statement)
        guard sqlite3_step(statement) == SQLITE_ROW else { throw Self.databaseError(sqlite3_extended_errcode(db)) }
        guard sqlite3_column_type(statement, 0) != SQLITE_NULL else { return nil }
        return sqlite3_column_int64(statement, 0)
    }

    private func contains(_ id: String, in table: Table) throws -> Bool {
        let statement = try writeStatement("SELECT 1 FROM \(table.rawValue) WHERE id = ?")
        defer { resetWriteStatement(statement) }
        try bind([id], to: statement)
        switch sqlite3_step(statement) {
        case SQLITE_ROW: return true
        case SQLITE_DONE: return false
        default: throw Self.databaseError(sqlite3_extended_errcode(db))
        }
    }

    private func writeStatement(_ sql: String) throws -> OpaquePointer {
        try open()
        if let statement = writeStatements[sql] { return statement }
        let statement = try prepare(sql)
        writeStatements[sql] = statement
        return statement
    }

    private func resetWriteStatement(_ statement: OpaquePointer) {
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        try open()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Self.databaseError(sqlite3_extended_errcode(db))
        }
        return statement
    }

    private func bind(_ values: [String?], to statement: OpaquePointer) throws {
        for (index, value) in values.enumerated() {
            let status: Int32
            if let value { status = sqlite3_bind_text(statement, Int32(index + 1), value, -1, Self.transient) }
            else { status = sqlite3_bind_null(statement, Int32(index + 1)) }
            guard status == SQLITE_OK else { throw Self.databaseError(status) }
        }
    }

    private static func databaseError(_ code: Int32) -> IPTVError {
        // SQLite messages can contain provider-supplied values; retain only the numeric code.
        PlozzLog.networking.error("IPTV catalogue SQLite failure code=\(code)")
        HandoffDiagnostics.emit("IPTV catalogue SQLite failure code=\(code)")
        return .database(code)
    }
}

public enum IPTVError: Error, LocalizedError, Sendable, Equatable {
    case invalidAddress, authentication, expired, unsupported, malformed, storage, oversizedRecord, empty, fileUnavailable
    case database(Int32)
    case httpStatus(Int)

    public var setupFailure: IPTVSetupDiagnostic.Failure {
        switch self {
        case .invalidAddress: .init(.invalidInput)
        case .authentication: .init(.authentication)
        case .expired: .init(.expired)
        case .unsupported: .init(.unsupported)
        case .malformed: .init(.malformed)
        case .storage: .init(.storage)
        case .database(let code): .init(.storage, sqliteCode: Int(code))
        case .httpStatus: .init(.invalidResponse)
        case .oversizedRecord: .init(.tooLarge)
        case .empty: .init(.empty)
        case .fileUnavailable: .init(.fileUnavailable)
        }
    }

    public var errorDescription: String? {
        String(localized: userDescription) // l10n:content - LocalizedError requires resolved text; recomputed on each access.
    }

    public var userDescription: LocalizedStringResource {
        switch self {
        case .invalidAddress: "Enter a complete HTTP or HTTPS provider address."
        case .authentication: "The IPTV provider rejected these credentials."
        case .expired: "This IPTV subscription is expired or disabled. Contact your provider."
        case .unsupported: "This provider did not return a supported IPTV catalogue."
        case .malformed: "The IPTV provider returned an incomplete or invalid catalogue."
        case .database(let code) where code & 0xff == SQLITE_FULL:
            "The IPTV catalogue could not be saved. Check the available device storage."
        case .storage, .database: "The IPTV catalogue could not be saved. Please try again."
        case .httpStatus(451):
            "Your IPTV provider has blocked access to this playlist. Check that your trial or subscription is still active, or contact your provider."
        case .httpStatus:
            "Your IPTV provider couldn't send the playlist. Try again later or contact your provider."
        case .oversizedRecord: "An individual IPTV catalogue entry exceeds the supported size."
        case .empty: "This IPTV source contains no supported channels, movies, or series."
        case .fileUnavailable: "Import this playlist file on this device to use its channels and library."
        }
    }
}
