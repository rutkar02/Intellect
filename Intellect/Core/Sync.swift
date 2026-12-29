import CryptoKit
import Foundation
import Observation
import Security

enum SyncError: LocalizedError {
    case invalidProject, invalidCredentials, differentAccount, unreadableResponse, keychain(OSStatus), http(Int)
    case googleUnavailable, googleSignInFailed

    var errorDescription: String? {
        switch self {
        case .invalidProject: "Enter a Supabase project URL and its publishable key."
        case .invalidCredentials: "Sign in again to reconnect sync."
        case .differentAccount: "This library is linked to a different Supabase account or project."
        case .unreadableResponse: "The server returned an unreadable sync response."
        case .keychain(let status): "Keychain error (\(status))."
        case .http(let status): "Supabase returned HTTP \(status)."
        case .googleUnavailable: "Google sync is unavailable in this build."
        case .googleSignInFailed: "Couldn’t complete Google sign-in. Please try again."
        }
    }
}

struct Project: Codable, Equatable {
    let url: URL
    let key: String

    init(url: String, key: String) throws {
        let value = url.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: value),
              parts.scheme?.lowercased() == "https", let host = parts.host?.lowercased(),
              host.hasSuffix(".supabase.co"), parts.user == nil, parts.password == nil,
              parts.path.isEmpty || parts.path == "/", parts.query == nil, parts.fragment == nil,
              parts.port == nil, key.hasPrefix("sb_publishable_"), key.count > 20 else {
            throw SyncError.invalidProject
        }
        parts.path = ""
        parts.host = host
        parts.scheme = "https"
        guard let normalized = parts.url else { throw SyncError.invalidProject }
        self.url = normalized
        self.key = key
    }
}

struct GoogleSignIn {
    static let callbackScheme = "app.personal.intellect.oauth"
    private static let callbackHost = "callback"
    private static let callbackURL = "\(callbackScheme)://\(callbackHost)"

    static var hostedProject: Project? {
        guard let url = Bundle.main.object(forInfoDictionaryKey: "IntellectHostedSupabaseURL") as? String,
              let key = Bundle.main.object(forInfoDictionaryKey: "IntellectHostedSupabaseKey") as? String else { return nil }
        return try? Project(url: url, key: key)
    }

    let authorizeURL: URL
    let verifier: String

    init(project: Project) throws {
        var random = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw SyncError.googleSignInFailed
        }
        let verifier = Self.base64URL(Data(random))
        self.verifier = verifier
        let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
        authorizeURL = project.url.appending(path: "auth/v1/authorize").appending(queryItems: [
            .init(name: "provider", value: "google"),
            .init(name: "redirect_to", value: Self.callbackURL),
            .init(name: "code_challenge", value: challenge),
            .init(name: "code_challenge_method", value: "s256"),
            .init(name: "prompt", value: "select_account")
        ])
    }

    func code(from callback: URL) throws -> String {
        let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false)
        // Some browsers append a fragment during the redirect. PKCE only uses the query code.
        let items = parts?.queryItems ?? []
        let codes = items.filter { $0.name == "code" }
        guard parts?.scheme?.lowercased() == Self.callbackScheme, parts?.host?.lowercased() == Self.callbackHost,
              let path = parts?.path, path.isEmpty || path == "/",
              parts?.user == nil, parts?.password == nil, parts?.port == nil,
              !items.contains(where: { $0.name == "error" || $0.name == "error_code" }),
              codes.count == 1, let code = codes.first?.value, !code.isEmpty else {
            throw SyncError.googleSignInFailed
        }
        return code
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct Auth: Codable {
    struct User: Codable { let id: String }
    let access_token: String
    let refresh_token: String
    let expires_at: TimeInterval?
    let user: User
}

struct Connection: Codable {
    let project: Project
    var auth: Auth

    var account: String { project.url.absoluteString + "/" + auth.user.id.lowercased() }
}

struct RemoteRow: Codable {
    let revision: Int64
    let record: Record
}

@MainActor protocol SyncStore {
    var cursor: Int64 { get }
    func bind(account: String) throws
    func pending() -> [Record]
    func acknowledge(_ sent: [Record]) throws
    func merge(_ incoming: [Record], cursor: Int64) throws
}

@MainActor protocol SyncTransport {
    func push(_ records: [Record], connection: Connection) async throws
    func pull(after cursor: Int64, limit: Int, connection: Connection) async throws -> [RemoteRow]
}

@MainActor enum Replication {
    static func run(store: any SyncStore, transport: any SyncTransport, connection: Connection) async throws {
        try store.bind(account: connection.account)
        let pending = store.pending()
        for start in stride(from: 0, to: pending.count, by: 8) {
            try Task.checkCancellation()
            let batch = Array(pending[start..<min(start + 8, pending.count)])
            try await transport.push(batch, connection: connection)
            try store.acknowledge(batch)
        }
        let pageSize = 8
        while true {
            try Task.checkCancellation()
            let cursor = store.cursor
            let page = try await transport.pull(after: cursor, limit: pageSize, connection: connection)
            if let last = page.last {
                guard zip([cursor] + page.map(\.revision), page.map(\.revision)).allSatisfy({ $0 < $1 }) else {
                    throw SyncError.unreadableResponse
                }
                try store.merge(page.map(\.record), cursor: last.revision)
            }
            if page.count < pageSize { return }
        }
    }
}

struct Supabase: SyncTransport {
    private struct Password: Encodable { let email: String; let password: String }
    private struct CodeExchange: Encodable { let auth_code: String; let code_verifier: String }
    private struct Refresh: Encodable { let refresh_token: String }
    private struct Push: Encodable { let changes: [Record] }

    func signIn(project: Project, email: String, password: String) async throws -> Connection {
        let auth: Auth = try await token(project, grant: "password", body: Password(email: email, password: password))
        return Connection(project: project, auth: auth)
    }

    func exchangeCode(project: Project, code: String, verifier: String) async throws -> Connection {
        let auth = try await token(project, grant: "pkce", body: CodeExchange(auth_code: code, code_verifier: verifier))
        return Connection(project: project, auth: auth)
    }

    func refresh(_ connection: Connection) async throws -> Connection {
        let auth: Auth = try await token(connection.project, grant: "refresh_token",
                                         body: Refresh(refresh_token: connection.auth.refresh_token))
        let new = Connection(project: connection.project, auth: auth)
        guard new.account == connection.account else { throw SyncError.differentAccount }
        return new
    }

    private func token<T: Encodable>(_ project: Project, grant: String, body: T) async throws -> Auth {
        do {
            let data = try await request(project, path: "auth/v1/token", query: [.init(name: "grant_type", value: grant)],
                                         body: Wire.encoder().encode(body))
            return try Wire.decoder().decode(Auth.self, from: data)
        } catch SyncError.http(let status) where status == 400 || status == 401 || status == 403 {
            throw SyncError.invalidCredentials
        }
    }

    func push(_ records: [Record], connection: Connection) async throws {
        _ = try await request(connection.project, path: "rest/v1/rpc/intellect_push",
                              bearer: connection.auth.access_token, body: Wire.encoder().encode(Push(changes: records)))
    }

    func pull(after cursor: Int64, limit: Int, connection: Connection) async throws -> [RemoteRow] {
        let query = [
            URLQueryItem(name: "select", value: "revision,record"),
            URLQueryItem(name: "revision", value: "gt.\(cursor)"),
            URLQueryItem(name: "order", value: "revision.asc"),
            URLQueryItem(name: "limit", value: String(limit))
        ]
        let data = try await request(connection.project, path: "rest/v1/intellect_records",
                                     query: query, bearer: connection.auth.access_token)
        return try Wire.decoder().decode([RemoteRow].self, from: data)
    }

    private func request(_ project: Project, path: String, query: [URLQueryItem] = [],
                         bearer: String? = nil, body: Data? = nil) async throws -> Data {
        let endpoint = project.url.appending(path: path).appending(queryItems: query)
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue(project.key, forHTTPHeaderField: "apikey")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let bearer { request.setValue("Bearer \(bearer)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await Network.session.data(for: request, delegate: NoRedirects.shared)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SyncError.unreadableResponse }
        guard (200..<300).contains(status) else { throw SyncError.http(status) }
        return data
    }
}

enum Network {
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()
}

final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = NoRedirects()

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum Credentials {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Bundle.main.bundleIdentifier ?? "com.intellect.personal",
         kSecAttrAccount as String: "supabase"]
    }

    static func read() throws -> Connection? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw SyncError.keychain(status) }
        return try Wire.decoder().decode(Connection.self, from: data)
    }

    static func save(_ connection: Connection) throws {
        let value = try Wire.encoder().encode(connection)
        let update = [kSecValueData as String: value]
        var status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query.merging(update) { _, new in new }
            #if os(iOS)
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #endif
            status = SecItemAdd(item as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw SyncError.keychain(status) }
    }

    static func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SyncError.keychain(status) }
    }
}

@MainActor @Observable
final class SyncController {
    private let library: Library
    private let remote = Supabase()
    private var connection: Connection?
    private(set) var busy = false
    private(set) var status = "On this device"
    private(set) var problem: String?
    private(set) var lastSync: Date?

    var connected: Bool { connection != nil }
    var canSignInWithGoogle: Bool { GoogleSignIn.hostedProject != nil }

    init(library: Library) {
        self.library = library
        do {
            connection = try Credentials.read()
            if connected { status = "Waiting to sync" }
        } catch { problem = error.localizedDescription }
    }

    func signIn(url: String, key: String, email: String, password: String) async throws {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let project = try Project(url: url, key: key)
        let entry = try await remote.signIn(project: project, email: email, password: password)
        try connect(entry)
    }

    func signInWithGoogle(authenticate: (URL) async throws -> URL) async throws {
        guard !busy else { return }
        guard let project = GoogleSignIn.hostedProject else { throw SyncError.googleUnavailable }
        busy = true
        defer { busy = false }
        let attempt = try GoogleSignIn(project: project)
        let callback = try await authenticate(attempt.authorizeURL)
        try Task.checkCancellation()
        let entry = try await remote.exchangeCode(project: project, code: attempt.code(from: callback),
                                                  verifier: attempt.verifier)
        try Task.checkCancellation()
        try connect(entry)
    }

    private func connect(_ entry: Connection) throws {
        try library.bind(account: entry.account)
        try Credentials.save(entry)
        connection = entry
        problem = nil
        status = "Waiting to sync"
    }

    func disconnect() {
        guard !busy else { return }
        do {
            try Credentials.clear()
            connection = nil
            lastSync = nil
            problem = nil
            status = "On this device"
        } catch { problem = error.localizedDescription }
    }

    private func refresh(_ entry: Connection) async throws -> Connection {
        let updated = try await remote.refresh(entry)
        connection = updated
        try Credentials.save(updated)
        return updated
    }

    func sync() async {
        guard !busy, var entry = connection else { return }
        busy = true
        status = "Syncing"
        defer { busy = false }
        do {
            if let expires = entry.auth.expires_at, expires < Date.now.timeIntervalSince1970 + 60 {
                entry = try await refresh(entry)
            }
            do {
                try await Replication.run(store: library, transport: remote, connection: entry)
            } catch SyncError.http(401) {
                entry = try await refresh(entry)
                try await Replication.run(store: library, transport: remote, connection: entry)
            }
            lastSync = .now
            problem = nil
            status = library.hasPending ? "Changes queued" : "Up to date"
        } catch {
            let code = (error as? URLError)?.code
            if Task.isCancelled || code == .cancelled {
                status = "Waiting to sync"
                return
            }
            problem = error.localizedDescription
            status = code == .notConnectedToInternet || code == .networkConnectionLost ? "Offline" : "Sync paused"
        }
    }
}
