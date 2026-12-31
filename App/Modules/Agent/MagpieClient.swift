import Foundation

struct MagpieConcurrency: Decodable, Equatable, Sendable {
    struct Request: Decodable, Equatable, Identifiable, Sendable {
        let id: Int64
        let agent: String?
        let session: String?
        let model: String?
        let effort: String?
        let ms: Int?
        var route: Int64?
    }
    let requests: Int
    let waiting: Int
    let active: [Request]
}

/// Magpie distinguishes the route requested by the client from the model that replied.
struct MagpieRoute: Decodable, Sendable {
    let id: Int64
    let asked: String?
    let askedEffort: String?
    let effort: String?
    let served: String?
    let done: Bool?
}

struct MagpieUsage: Decodable, Equatable, Sendable {
    struct Row: Decodable, Equatable, Sendable {
        let agent: String?
        let session: String?
        let nativeSession: String?
        let sessionRole: String?
        let t: String?
        let routeId: Int64?
        let served: String?
        let model: String?
        let effort: String?
        let askedEffort: String?
        let ms: Int?

        var verifiedSession: String? {
            guard sessionRole == "main", let nativeSession, !nativeSession.isEmpty else { return nil }
            return nativeSession
        }
    }
    struct Bucket: Decodable, Equatable, Sendable {
        let id: String?
        let label: String?
        let calls: Int
        let input: Int
        let output: Int
        let cacheRead: Int?
        let cacheWrite: Int?
        let cost: Double?

        var totalTokens: Int64 { MagpieUsage.tokens(input, output, cacheRead, cacheWrite) }
    }

    struct Breakdown: Decodable, Equatable, Sendable {
        let model: [Bucket]?
        let agent: [Bucket]?
    }

    let series: [Bucket]?
    let by: Breakdown?
    let agents: [MagpiePlugin.Client]?
    let calls: Int
    let input: Int
    let output: Int
    let cacheRead: Int?
    let cacheWrite: Int?
    let cost: Double?
    let unpriced: Int?
    let cacheHitRate: Double?
    let rows: [Row]?

    func client(for id: String) -> MagpiePlugin.Client? {
        agents?.first { $0.id == id }
    }

    var totalTokens: Int64 { Self.tokens(input, output, cacheRead, cacheWrite) }

    private static func tokens(_ values: Int?...) -> Int64 {
        values.reduce(0) { total, value in
            let amount = Int64(max(0, value ?? 0))
            return total + min(amount, Int64.max - total)
        }
    }
}

/// A local read-only gateway. The per-request ledger is only needed on screen.
final class MagpieClient: NSObject, URLSessionTaskDelegate, Sendable {
    private struct Hello: Decodable { let name: String }
    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 4
        configuration.timeoutIntervalForResource = 8
        configuration.connectionProxyDictionary = [:]
        session = URLSession(configuration: configuration)
        super.init()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func check() async throws {
        let hello: Hello = try await get("/api/hello")
        guard hello.name == "magpie" else { throw URLError(.badServerResponse) }
    }

    func activity() async throws -> MagpieConcurrency {
        try await get("/v1/magpie/concurrency")
    }

    func usage() async throws -> MagpieUsage {
        try await get("/v1/magpie/usage/requests?period=today&limit=200")
    }

    func route(id: Int64) async throws -> MagpieRoute {
        struct Response: Decodable { let route: MagpieRoute }
        let result: Response = try await get("/v1/magpie/route?id=\(id)")
        guard result.route.id == id else { throw URLError(.badServerResponse) }
        return result.route
    }

    private func get<T: Decodable & Sendable>(_ path: String) async throws -> T {
        guard let url = URL(string: "http://127.0.0.1:3425" + path) else { throw URLError(.badURL) }
        let (bytes, response) = try await session.bytes(for: URLRequest(url: url), delegate: self)
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(T.self, from: data)
    }
}
