import Foundation

// Check only after an association, off the radio queue. Never follow a captive
// portal redirect, send a network name or treat a failed probe as disassociation.
final class Connectivity: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 4
        config.timeoutIntervalForResource = 6
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func success(_ code: Int?, _ data: Data?) -> Bool {
        guard code == 200, let data, data.count < 1024, let page = String(data: data, encoding: .utf8)
        else { return false }
        return page.lowercased().contains("<body>success</body>")
    }

    func check(_ completion: @escaping (Bool) -> Void) {
        let url = URL(string: "https://captive.apple.com/hotspot-detect.html")!
        session.dataTask(with: url) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode
            completion(error == nil && Self.success(code, data))
        }.resume()
    }
}
