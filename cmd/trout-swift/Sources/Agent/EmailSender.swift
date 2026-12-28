import Foundation

/// Sends a pending EmailDraft through Gmail OAuth (reusing Trout's existing
/// token file) or SMTP via the system curl binary.
enum EmailSender {
    struct TokenFile: Codable {
        var access_token: String
        var refresh_token: String
        var expiry: String
    }

    enum SendError: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): return m }
        }
    }

    static func send(config: Config, draft: EmailDraft) async throws {
        if config.emailProvider == "gmail" {
            try await sendGmail(config: config, draft: draft)
        } else {
            try sendSMTP(config: config, draft: draft)
        }
    }

    private static func sanitizeHeader(_ s: String) -> String {
        s.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ")
    }

    private static func headers(from: String, draft: EmailDraft) -> String {
        var b = "From: \(sanitizeHeader(from))\r\n"
        b += "To: \(sanitizeHeader(draft.to))\r\n"
        b += "Subject: \(sanitizeHeader(draft.subject))\r\n"
        if let v = draft.inReplyTo, !v.isEmpty { b += "In-Reply-To: \(sanitizeHeader(v))\r\n" }
        if let v = draft.references, !v.isEmpty { b += "References: \(sanitizeHeader(v))\r\n" }
        b += "MIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n"
        return b
    }

    // MARK: - Gmail

    private static func sendGmail(config: Config, draft: EmailDraft) async throws {
        let token = try await validAccessToken(config: config)
        let raw = headers(from: config.fromAddr, draft: draft) + draft.body
        var payload: [String: Any] = ["raw": base64URL(Data(raw.utf8))]
        if let tid = draft.threadID, !tid.isEmpty { payload["threadId"] = tid }
        guard let url = URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/messages/send") else {
            throw SendError.message("invalid Gmail URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status >= 300 {
            let body = String(decoding: data, as: UTF8.self)
            throw SendError.message("Gmail send failed (\(status)): \(body.prefix(300))")
        }
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func validAccessToken(config: Config) async throws -> String {
        let tokenURL = Paths.dataPath("oauth_token.json")
        guard let tokenData = try? Data(contentsOf: tokenURL),
              let token = try? JSONDecoder().decode(TokenFile.self, from: tokenData) else {
            throw SendError.message("Gmail is not authenticated — connect Gmail from the Go Trout build or configure SMTP")
        }
        let expiry = TroutDate.parse(token.expiry)
        if expiry > Date().addingTimeInterval(60) { return token.access_token }
        guard !config.gmailClientID.isEmpty, !config.gmailClientSecret.isEmpty, !token.refresh_token.isEmpty else {
            throw SendError.message("OAuth token expired and Gmail client credentials are missing")
        }
        guard let url = URL(string: "https://oauth2.googleapis.com/token") else {
            throw SendError.message("invalid OAuth URL")
        }
        var body = URLComponents()
        body.queryItems = [
            URLQueryItem(name: "client_id", value: config.gmailClientID),
            URLQueryItem(name: "client_secret", value: config.gmailClientSecret),
            URLQueryItem(name: "refresh_token", value: token.refresh_token),
            URLQueryItem(name: "grant_type", value: "refresh_token"),
        ]
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = body.percentEncodedQuery?.data(using: .utf8)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status < 300, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let access = obj["access_token"] as? String else {
            throw SendError.message("Could not refresh Gmail token (status \(status))")
        }
        let expiresIn = (obj["expires_in"] as? Double) ?? 3600
        var updated = token
        updated.access_token = access
        updated.expiry = TroutDate.string(Date().addingTimeInterval(expiresIn))
        if let refresh = obj["refresh_token"] as? String, !refresh.isEmpty {
            updated.refresh_token = refresh
        }
        if let encoded = try? makeJSONEncoder().encode(updated) {
            try? Paths.atomicWrite(encoded, to: tokenURL, permissions: 0o600)
        }
        return access
    }

    // MARK: - SMTP via curl

    private static func sendSMTP(config: Config, draft: EmailDraft) throws {
        let host = config.smtpHost.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { throw SendError.message("SMTP host is not configured") }
        var from = config.fromAddr.trimmingCharacters(in: .whitespaces)
        if from.isEmpty { from = config.smtpUser }
        guard !from.isEmpty else { throw SendError.message("From address is not configured") }
        let port = config.smtpPort > 0 ? config.smtpPort : 587
        let scheme = port == 465 ? "smtps" : "smtp"
        let url = "\(scheme)://\(host):\(port)"
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        var args = ["--silent", "--show-error", "--url", url,
                    "--mail-from", from, "--mail-rcpt", draft.to, "--upload-file", "-"]
        if port != 465 { args.insert("--ssl-reqd", at: 3) }
        if !config.smtpUser.isEmpty {
            args.append(contentsOf: ["--user", "\(config.smtpUser):\(config.smtpPassword)"])
        }
        proc.arguments = args
        let input = Pipe()
        let output = Pipe()
        proc.standardInput = input
        proc.standardOutput = output
        proc.standardError = output
        try proc.run()
        let message = headers(from: from, draft: draft) + draft.body
        input.fileHandleForWriting.write(Data(message.utf8))
        try? input.fileHandleForWriting.close()
        let outData = output.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        if proc.terminationStatus != 0 {
            let msg = String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw SendError.message(msg.isEmpty ? "SMTP send failed (curl exit \(proc.terminationStatus))" : msg)
        }
    }
}
