import Foundation

public struct IngeekProvisioningHTTPResponse: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    public let status: Int
    public let headers: [String: String]
    public let body: Data
    public let bodyExceededLimit: Bool
    public let bodyReadFailed: Bool
    public init(status: Int, headers: [String: String] = [:], body: Data, bodyExceededLimit: Bool = false, bodyReadFailed: Bool = false) {
        self.status = status; self.headers = headers; self.body = body; self.bodyExceededLimit = bodyExceededLimit; self.bodyReadFailed = bodyReadFailed
    }
    public var description: String { "IngeekProvisioningHTTPResponse(status=\(status),[redacted])" }
    public var debugDescription: String { description }
}
public protocol IngeekProvisioningTransport: Sendable {
    func request(url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> IngeekProvisioningHTTPResponse
}
private final class IngeekProvisioningNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}
/// Ephemeral transport: no redirects, cookie persistence, response cache or automatic request retries.
public final class IngeekProvisioningURLSessionTransport: IngeekProvisioningTransport, @unchecked Sendable {
    private let session: URLSession
    public init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil; config.httpCookieStorage = nil; config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: IngeekProvisioningNoRedirect(), delegateQueue: nil)
    }
    deinit { session.invalidateAndCancel() }
    public func request(url: URL, headers: [String: String], body: Data, timeout: TimeInterval) async throws -> IngeekProvisioningHTTPResponse {
        var request = URLRequest(url: url); request.httpMethod = "POST"; request.allHTTPHeaderFields = headers
        request.httpBody = body; request.timeoutInterval = timeout
        do {
            let (bytes, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw IngeekProvisioningError.transport }
            var fields: [String:String] = [:]
            for (key,value) in http.allHeaderFields { fields[String(describing:key)] = String(describing:value) }
            if response.expectedContentLength > 131072 {
                bytes.task.cancel()
                return .init(status:http.statusCode,headers:fields,body:Data(),bodyExceededLimit:true)
            }
            var data = Data(); data.reserveCapacity(8192)
            do {
              for try await byte in bytes {
                if data.count == 131072 {
                    bytes.task.cancel()
                    return .init(status:http.statusCode,headers:fields,body:Data(),bodyExceededLimit:true)
                }
                data.append(byte)
              }
            } catch {
                bytes.task.cancel()
                return .init(status:http.statusCode,headers:fields,body:Data(),bodyReadFailed:true)
            }
            return .init(status:http.statusCode,headers:fields,body:data)
        } catch { throw IngeekProvisioningError.transport }
    }
}
