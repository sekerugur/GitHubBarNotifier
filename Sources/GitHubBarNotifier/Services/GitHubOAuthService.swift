import Foundation

/// GitHub OAuth Device Flow.
/// docs.github.com/en/apps/oauth-apps/building-oauth-apps/authorizing-oauth-apps#device-flow
final class GitHubOAuthService {
    /// Public. Baked into the app on purpose — Device Flow has no client secret.
    static let clientID = "Ov23liDhCI87LtYBY7wV"

    /// `repo` is required to read PR details (draft/open/merged/closed) for the
    /// status icons — GitHub's classic OAuth scopes have no narrower read-only
    /// option for private repo content.
    static let scopes = "notifications repo"

    private let session: URLSession
    private let deviceCodeURL = URL(string: "https://github.com/login/device/code")!
    private let tokenURL = URL(string: "https://github.com/login/oauth/access_token")!

    init(session: URLSession = .shared) {
        self.session = session
    }

    struct DeviceCodeResponse: Decodable {
        let deviceCode: String
        let userCode: String
        let verificationUri: String
        let expiresIn: Int
        let interval: Int

        enum CodingKeys: String, CodingKey {
            case deviceCode = "device_code"
            case userCode = "user_code"
            case verificationUri = "verification_uri"
            case expiresIn = "expires_in"
            case interval
        }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String?
        let error: String?
        let errorDescription: String?

        enum CodingKeys: String, CodingKey {
            case accessToken = "access_token"
            case error
            case errorDescription = "error_description"
        }
    }

    enum OAuthError: Error, LocalizedError {
        case network(String)
        case denied
        case expired
        case unknown(String)

        var errorDescription: String? {
            switch self {
            case .network(let m): return "Network error: \(m)"
            case .denied: return "You cancelled the authorization on GitHub."
            case .expired: return "The code expired. Try again."
            case .unknown(let m): return m
            }
        }
    }

    /// Kick off Device Flow — returns the code + URL to show the user.
    func requestDeviceCode() async throws -> DeviceCodeResponse {
        var req = URLRequest(url: deviceCodeURL)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = formEncode([
            "client_id": Self.clientID,
            "scope": Self.scopes
        ])

        let (data, response) = try await session.data(for: req)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw OAuthError.network("device code request failed (HTTP \((response as? HTTPURLResponse)?.statusCode ?? -1))")
        }
        return try JSONDecoder().decode(DeviceCodeResponse.self, from: data)
    }

    /// Poll the token endpoint until the user authorizes on github.com,
    /// they deny, or the code expires.  Respects `interval` and `slow_down`.
    func pollForToken(deviceCode: String, interval: Int, expiresIn: Int) async throws -> String {
        var wait = max(interval, 1)
        let deadline = Date().addingTimeInterval(TimeInterval(expiresIn))

        while Date() < deadline {
            try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            try Task.checkCancellation()

            var req = URLRequest(url: tokenURL)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Accept")
            req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            req.httpBody = formEncode([
                "client_id": Self.clientID,
                "device_code": deviceCode,
                "grant_type": "urn:ietf:params:oauth:grant-type:device_code"
            ])

            let (data, _) = try await session.data(for: req)
            let resp = try JSONDecoder().decode(TokenResponse.self, from: data)

            if let token = resp.accessToken { return token }

            switch resp.error {
            case "authorization_pending":
                continue                       // user hasn't approved yet
            case "slow_down":
                wait += 5                      // GitHub says back off
            case "expired_token":
                throw OAuthError.expired
            case "access_denied":
                throw OAuthError.denied
            case let other?:
                throw OAuthError.unknown(other)
            case nil:
                throw OAuthError.unknown("empty response")
            }
        }
        throw OAuthError.expired
    }

    private func formEncode(_ params: [String: String]) -> Data {
        let allowed = CharacterSet.urlQueryAllowed
        let pairs = params.map { key, value in
            let ek = key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key
            let ev = value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
            return "\(ek)=\(ev)"
        }
        return pairs.joined(separator: "&").data(using: .utf8) ?? Data()
    }
}
