import Foundation

/// The network request is independent of the local SMS and Contacts readers.
public struct OfficialCatalog: Sendable {
    public static let upstream = URL(string: "https://github.com/metowolf/vCards/releases/latest/download/default.vcf")!
    static let maximumBytes = 32 * 1024 * 1024

    public let file: URL

    public init(directory: URL? = nil) {
        let base = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cn.lookuplus.yellowpage.desktop", isDirectory: true)
        file = base.appendingPathComponent("default.vcf")
    }

    public func cached() throws -> Int { try VCardCatalog.names(at: file.path).count }

    public func update() async throws -> Int {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 45
        config.httpShouldSetCookies = false
        let session = URLSession(configuration: config, delegate: GitHubRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: Self.upstream, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue("application/octet-stream, text/vcard", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let url = http.url, Self.isAllowed(url) else {
            throw Failure("GitHub 暂时无法提供最新的 default.vcf。")
        }
        guard response.expectedContentLength <= Self.maximumBytes else { throw Failure("官方黄页下载文件过大。") }
        var data = Data()
        if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
        do {
            for try await byte in bytes {
                guard data.count < Self.maximumBytes else { throw Failure("官方黄页下载文件过大。") }
                data.append(byte)
            }
        } catch {
            bytes.task.cancel()
            throw error
        }
        return try replaceCache(with: data)
    }

    func replaceCache(with data: Data) throws -> Int {
        guard data.count <= Self.maximumBytes, data.starts(with: "BEGIN:VCARD".utf8) else {
            throw Failure("下载内容不是有效的 vCard 黄页。")
        }
        let trimEnd = data.suffix(32).reversed().drop(while: { [UInt8(13), 10, 32, 9].contains($0) })
        guard trimEnd.starts(with: "END:VCARD".utf8.reversed()) else {
            throw Failure("下载的黄页不完整。")
        }
        let names = try VCardCatalog.names(in: data, fileName: file.lastPathComponent)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
        return names.count
    }

    static func isAllowed(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
              url.port == nil || url.port == 443, let host = url.host?.lowercased() else { return false }
        if host == "github.com" {
            return url.path.lowercased().hasPrefix("/metowolf/vcards/releases/")
                && url.lastPathComponent == "default.vcf"
        }
        return host == "release-assets.githubusercontent.com" || host == "objects.githubusercontent.com"
    }
}

private final class GitHubRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(request.url.map(OfficialCatalog.isAllowed) == true ? request : nil)
    }
}
