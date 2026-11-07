import Foundation

/// Talking to Polar's licence-key API, and nothing else.
///
/// Three unauthenticated endpoints: activate this Mac once, re-check it
/// periodically, and deactivate it when the licence is removed. The seam
/// between "what HTTP said" and "what that means for
/// the licence" is deliberate — every interesting case (revoked, activation
/// limit, outage, garbage body, a clock that says the response is from next
/// year) is reachable in a test without a network.

// MARK: - Transport

/// One HTTP round trip, as the gate needs to see it.
///
/// `unreachable` is every way of getting no answer at all — no route, DNS
/// failure, TLS failure, timeout. It is kept apart from a status code because
/// the two mean opposite things here: a status code is Polar's opinion about
/// the licence, and no answer is no opinion.
///
/// The content type is carried because a status code on its own is not
/// evidence of who sent it — see `PolarClient.isPolarRefusal`.
enum PolarResponse: Equatable {
    case http(status: Int, contentType: String?, body: Data)
    case unreachable(String)

    /// An answer that claims to be JSON, which is the only shape Polar speaks.
    static func json(_ status: Int, _ body: Data) -> PolarResponse {
        .http(status: status, contentType: "application/json", body: body)
    }

    /// An answer from a middlebox: Cloudflare's block page, a captive portal,
    /// a corporate proxy's "not on the allowlist". Never Polar.
    static func html(_ status: Int, _ body: Data = Data("<html>blocked</html>".utf8))
        -> PolarResponse
    {
        .http(status: status, contentType: "text/html; charset=UTF-8", body: body)
    }
}

/// Whether Remove Licence freed this Mac's place against the key's limit.
enum PolarDeactivateResult: Equatable, Sendable {
    /// `204`, or a `404` from Polar: the activation is gone either way.
    case deactivated
    /// No answer, or one that did not free it. The record goes anyway; the
    /// activation may still count against the key until it is removed in the
    /// customer portal.
    case unreachable(String)
}

protocol PolarTransport: Sendable {
    func post(_ url: URL, body: Data) async -> PolarResponse
}

/// The real one.
struct PolarURLSessionTransport: PolarTransport {
    var timeout: TimeInterval = PolarConfig.timeout

    func post(_ url: URL, body: Data) async -> PolarResponse {
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = body
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return .unreachable("no HTTP response")
            }
            return .http(
                status: http.statusCode,
                contentType: http.value(forHTTPHeaderField: "Content-Type"),
                body: data)
        } catch {
            return .unreachable(error.localizedDescription)
        }
    }
}

// MARK: - What came back

/// Polar's answer to "may this key be used here", reduced to the two refusals
/// that actually change the entitlement.
enum PolarRefusal: Equatable {
    /// `403`. On activate this is revoked, disabled, expired, unsupported —
    /// *or* the activation limit. Polar does not say which, so neither do we.
    case forbidden
    /// `404`. On activate, no such key. On validate, the key is gone, revoked,
    /// disabled or expired — *or* the stored activation no longer matches.
    case notFound
}

enum PolarActivateResult: Equatable {
    case activated(activationID: String)
    case refused(PolarRefusal)
    /// No answer, or one that could not be read. Never a licence failure.
    case unreachable(String)
}

enum PolarValidateResult: Equatable {
    case granted(PolarValidation)
    case refused(PolarRefusal)
    case unreachable(String)
    /// `400` — a usage increment over the allowance. We never send
    /// `increment_usage`, so reaching this is a bug in this file, not
    /// something wrong with the customer's licence. Treated as an outage.
    case bug(String)
}

/// The fields of `ValidatedLicenseKey` this app has a use for. Everything
/// else Polar returns is ignored on purpose: a field we do not read cannot
/// quietly start deciding whether somebody has Pro.
struct PolarValidation: Equatable {
    let benefitID: String
    let customerName: String
    let customerEmail: String
    /// The licence key's `created_at`. Kept for the record's sake only — see
    /// `LicenceRecord.licenceCreated`.
    let licenceCreated: Date
    /// Polar's own expiry. Read only so it can be complained about — see
    /// `LicenceRecord.expiresAt`.
    let expiresAt: Date?

    // `last_validated_at` is deliberately not read. It is an unauthenticated
    // timestamp, and the grace window is a deadline: one response carrying a
    // date in 2099 would pin the window open forever and survive revocation.
    // The window is measured against this Mac's own clock instead — see
    // `LicenceRecord.apply`.
}

// MARK: - Client

struct PolarClient {
    var transport: PolarTransport
    var organizationID: String = PolarConfig.organizationID

    /// Claim this Mac against a key. Once, ever, per Mac.
    ///
    /// Sends the key, the organisation, the Mac's visible name and the app
    /// name and version. Nothing else leaves — see `disclosure`.
    func activate(key: String, label: String, app: String, version: String) async
        -> PolarActivateResult
    {
        let body: [String: Any] = [
            "key": key,
            "organization_id": organizationID,
            "label": label,
            "meta": ["app": app, "version": version],
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else {
            return .unreachable("could not encode the request")
        }

        switch await transport.post(PolarConfig.activateURL, body: encoded) {
        case .unreachable(let why):
            return .unreachable(why)
        case .http(let status, let contentType, let data):
            switch status {
            case 200, 201:
                guard let object = try? JSONSerialization.jsonObject(with: data)
                        as? [String: Any],
                    let id = object["id"] as? String, !id.isEmpty
                else { return .unreachable("Polar's answer could not be read") }
                return .activated(activationID: id)
            case 403, 404:
                guard Self.isPolarRefusal(contentType: contentType, body: data) else {
                    return .unreachable(Self.notFromPolar(status))
                }
                return .refused(status == 403 ? .forbidden : .notFound)
            default: return .unreachable("Polar answered \(status)")
            }
        }
    }

    /// Re-check a licence that has already been activated here.
    func validate(key: String, activationID: String) async -> PolarValidateResult {
        let body: [String: Any] = [
            "key": key,
            "organization_id": organizationID,
            // Never make this conditional. Polar accepts `activation_id` as
            // optional, and omitting it turns a per-Mac activation check into
            // "anyone holding the key string" — which silently deletes the
            // activation limit without changing a single line of this file.
            "activation_id": activationID,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else {
            return .unreachable("could not encode the request")
        }

        switch await transport.post(PolarConfig.validateURL, body: encoded) {
        case .unreachable(let why):
            return .unreachable(why)
        case .http(let status, let contentType, let data):
            switch status {
            case 200:
                guard let parsed = Self.validation(from: data) else {
                    return .unreachable("Polar's answer could not be read")
                }
                return .granted(parsed)
            case 400:
                return .bug("Polar rejected the request body (400). We send no usage increment.")
            case 403, 404:
                guard Self.isPolarRefusal(contentType: contentType, body: data) else {
                    return .unreachable(Self.notFromPolar(status))
                }
                return .refused(status == 403 ? .forbidden : .notFound)
            default: return .unreachable("Polar answered \(status)")
            }
        }
    }

    /// Give this Mac's place against the key's activation limit back.
    ///
    /// The same three identifiers validate sends, and nothing else. A `404`
    /// from Polar — no such key or activation, or one not belonging to it —
    /// means there is nothing left to free, which is what was asked for.
    func deactivate(key: String, activationID: String) async -> PolarDeactivateResult {
        let body: [String: Any] = [
            "key": key, "organization_id": organizationID, "activation_id": activationID,
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: body) else {
            return .unreachable("could not encode the request")
        }
        switch await transport.post(PolarConfig.deactivateURL, body: encoded) {
        case .unreachable(let why):
            return .unreachable(why)
        case .http(204, _, _):
            return .deactivated
        case .http(404, let contentType, let data) where Self.isPolarRefusal(contentType: contentType, body: data):
            return .deactivated
        case .http(let status, _, _):
            return .unreachable("Polar answered \(status)")
        }
    }

    /// Whether a `403`/`404` is Polar talking about the licence, or a
    /// middlebox talking about the network.
    ///
    /// A status code is not authenticated and not necessarily Polar's.
    /// `api.polar.sh` sits behind Cloudflare, which answers `403` with an HTML
    /// page for WAF rules, rate limiting, IP reputation and error 1020 —
    /// routinely, to real people on a VPN, on Tor, behind shared corporate NAT
    /// or on a grubby ISP range. A TLS-inspecting corporate proxy answers `403`
    /// or `404` for "domain not on the allowlist". None of those is Polar
    /// saying anything about a licence, and believing them takes Pro away from
    /// somebody who paid for it, on a bad network, with no attacker involved.
    ///
    /// So a refusal has to look like Polar: a JSON content type and a body
    /// with an error object in it, which is what Polar's API actually returns.
    /// Anything else is an outage, and outages fail soft.
    static func isPolarRefusal(contentType: String?, body: Data) -> Bool {
        guard contentType?.lowercased().contains("application/json") == true,
            let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
        else { return false }
        return object["error"] != nil || object["detail"] != nil
    }

    static func notFromPolar(_ status: Int) -> String {
        "something between this Mac and Polar answered \(status) instead of Polar"
    }

    /// Exactly what an activation puts on the wire, in the order the licence
    /// pane shows it. Built from the same values `activate` sends, so the two
    /// cannot drift apart and quietly make the promise false.
    static func disclosure(key: String, label: String, app: String, version: String)
        -> [(String, String)]
    {
        [
            ("Licence key", key.isEmpty ? "—" : key),
            ("Organisation", PolarConfig.organizationID),
            ("This Mac", label),
            ("App", "\(app) \(version)"),
        ]
    }

    // MARK: -

    /// Parse a `ValidatedLicenseKey`.
    ///
    /// Hand-rolled rather than `Codable` so that a field arriving in a shape
    /// we did not expect makes that one field nil instead of throwing the
    /// whole response away — losing a customer's name is not a reason to
    /// treat a granted licence as unreadable. The two fields that *are*
    /// required are `benefit_id`, which decides entitlement, and the key's
    /// `created_at`, which the stored record must carry for older builds to
    /// open it; their absence is unreadable and fails soft.
    static func validation(from data: Data) -> PolarValidation? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let benefitID = object["benefit_id"] as? String, !benefitID.isEmpty,
            let created = instant(object["created_at"])
        else { return nil }

        // Polar documents `status` as always "granted" on a 200. Checked
        // anyway: a future status we do not understand must not be read as a
        // grant just because the HTTP code was 200.
        if let status = object["status"] as? String, status != "granted" { return nil }

        let customer = object["customer"] as? [String: Any]
        return PolarValidation(
            benefitID: benefitID,
            customerName: customer?["name"] as? String ?? "",
            customerEmail: customer?["email"] as? String ?? "",
            licenceCreated: created,
            expiresAt: instant(object["expires_at"]))
    }

    /// An RFC 3339 instant, with or without fractional seconds. Polar sends
    /// both shapes depending on the field, and `ISO8601DateFormatter` refuses
    /// whichever one it was not configured for.
    static func instant(_ value: Any?) -> Date? {
        guard let text = value as? String, !text.isEmpty else { return nil }
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractional.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }
}
