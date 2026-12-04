import Foundation

// The workspace's home market: where the person works, asked once per workspace at setup by
// every forVEX app and shared between them. The phone picks a place with `CoreAreaSetupView`
// (Apple's address search, nothing sent anywhere), then saves it through forvex-apps-api
// (`PUT /api/workspace/location`), which places the ZIP in a market and stores it on
// `core.workspaces`. See docs/LOCATION.md.

/// A place the person picked: what the phone knows before the server places the market.
public struct CoreArea: Codable, Equatable, Hashable, Sendable {
    /// Five digits. Required: the server places the market from it.
    public var zip: String
    public var city: String?
    /// Two-letter code, upper case.
    public var state: String?
    /// IANA name, e.g. "America/New_York".
    public var timeZone: String?
    public var latitude: Double?
    public var longitude: Double?

    public init(
        zip: String,
        city: String? = nil,
        state: String? = nil,
        timeZone: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil
    ) {
        self.zip = zip
        self.city = city
        self.state = state
        self.timeZone = timeZone
        self.latitude = latitude
        self.longitude = longitude
    }

    /// "Charlotte, NC 28205", or as much of it as is known.
    public var title: String {
        CoreArea.title(city: city, state: state, zip: zip)
    }

    /// True when the ZIP is five digits, so the area can be saved.
    public var isComplete: Bool {
        CoreArea.normalizedZip(zip) != nil
    }

    enum CodingKeys: String, CodingKey {
        case zip, city, state, latitude, longitude
        case timeZone = "time_zone"
    }

    // MARK: Rules (pure, tested)

    /// The five-digit ZIP in `text` ("28205", " 28205-1234 "), or nil.
    public static func normalizedZip(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count <= 2, let first = parts.first, first.count == 5,
              first.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        if parts.count == 2 {
            let plus = parts[1]
            guard plus.count == 4, plus.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        }
        return String(first)
    }

    /// The two-letter code for a state written either way ("nc", "North Carolina"), or nil.
    public static func stateCode(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let upper = trimmed.uppercased()
        if upper.count == 2, stateNames[upper] != nil { return upper }
        let key = trimmed.lowercased().replacingOccurrences(of: ".", with: "")
        return stateNames.first { $0.value.lowercased() == key }?.key
    }

    /// What the setup step saves: the picked place with its ZIP (or the typed one when the place
    /// has several), or a typed five-digit ZIP on its own. Nil while there is nothing to save.
    public static func candidate(picked: CoreArea?, zipText: String, query: String) -> CoreArea? {
        if var area = picked {
            guard let zip = normalizedZip(area.zip.isEmpty ? zipText : area.zip) else { return nil }
            area.zip = zip
            return area
        }
        if let zip = normalizedZip(query) {
            return CoreArea(zip: zip)
        }
        return nil
    }

    static func title(city: String?, state: String?, zip: String?) -> String {
        let place = [city, state]
            .compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: ", ")
        let code = zip?.trimmingCharacters(in: .whitespaces) ?? ""
        return [place, code].filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// US states, DC and Puerto Rico: the places the market table covers.
    static let stateNames: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California",
        "CO": "Colorado", "CT": "Connecticut", "DE": "Delaware", "DC": "District of Columbia",
        "FL": "Florida", "GA": "Georgia", "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois",
        "IN": "Indiana", "IA": "Iowa", "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana",
        "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota",
        "MS": "Mississippi", "MO": "Missouri", "MT": "Montana", "NE": "Nebraska", "NV": "Nevada",
        "NH": "New Hampshire", "NJ": "New Jersey", "NM": "New Mexico", "NY": "New York",
        "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma",
        "OR": "Oregon", "PA": "Pennsylvania", "PR": "Puerto Rico", "RI": "Rhode Island",
        "SC": "South Carolina", "SD": "South Dakota", "TN": "Tennessee", "TX": "Texas",
        "UT": "Utah", "VT": "Vermont", "VA": "Virginia", "WA": "Washington",
        "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
    ]
}

/// The workspace's home market as the server stored it (`core.workspace_location_json`).
public struct CoreHomeMarket: Codable, Equatable, Sendable {
    public var zip: String
    public var city: String?
    public var state: String?
    /// A CBSA code for a metro, "nonmetro-XX" outside one. Nil when the ZIP isn't in the table.
    public var marketId: String?
    /// e.g. "Charlotte-Concord-Gastonia, NC-SC". Nil when the ZIP isn't in the table.
    public var marketLabel: String?
    public var timeZone: String?
    public var latitude: Double?
    public var longitude: Double?
    public var setAt: String?

    public init(
        zip: String,
        city: String? = nil,
        state: String? = nil,
        marketId: String? = nil,
        marketLabel: String? = nil,
        timeZone: String? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        setAt: String? = nil
    ) {
        self.zip = zip
        self.city = city
        self.state = state
        self.marketId = marketId
        self.marketLabel = marketLabel
        self.timeZone = timeZone
        self.latitude = latitude
        self.longitude = longitude
        self.setAt = setAt
    }

    enum CodingKeys: String, CodingKey {
        case zip, city, state, latitude, longitude
        case marketId = "market_id"
        case marketLabel = "market_label"
        case timeZone = "time_zone"
        case setAt = "set_at"
    }

    /// "Charlotte, NC 28205": the place the person picked.
    public var title: String {
        CoreArea.title(city: city, state: state, zip: zip)
    }

    /// The Settings row's subtitle: the market, or a note that local data falls back to defaults.
    public var marketLine: String {
        marketLabel ?? "Outside the market table: national defaults"
    }

    /// The same place, to start the setup step from when the person changes it.
    public var area: CoreArea {
        CoreArea(zip: zip, city: city, state: state, timeZone: timeZone, latitude: latitude, longitude: longitude)
    }
}

/// `GET` and `PUT /api/workspace/location` on forvex-apps-api. Each app passes its API base URL
/// and a closure that returns the current Supabase access token.
public struct CoreHomeMarketClient: Sendable {
    public struct Failure: Error, Equatable, Sendable {
        public let status: Int
        public let code: String
        public let message: String
    }

    /// The reply of both calls. `location` is nil until someone sets it; `canEdit` says whether
    /// this person may (owner or admin), so a member is never asked.
    public struct Reply: Decodable, Equatable, Sendable {
        public let location: CoreHomeMarket?
        public let canEdit: Bool

        enum CodingKeys: String, CodingKey {
            case location
            case canEdit = "can_edit"
        }

        public init(location: CoreHomeMarket?, canEdit: Bool) {
            self.location = location
            self.canEdit = canEdit
        }

        /// True when the setup step should show: nothing set yet and this person may set it.
        public var needsSetup: Bool { location == nil && canEdit }
    }

    private let baseURL: URL
    private let accessToken: @Sendable () async throws -> String
    private let session: URLSession

    public init(baseURL: URL, session: URLSession = .shared, accessToken: @escaping @Sendable () async throws -> String) {
        self.baseURL = baseURL
        self.session = session
        self.accessToken = accessToken
    }

    public func get(workspaceId: UUID) async throws -> Reply {
        var components = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "workspace_id", value: workspaceId.uuidString.lowercased())]
        guard let url = components?.url else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        return try await send(request)
    }

    public func set(workspaceId: UUID, area: CoreArea) async throws -> Reply {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "PUT"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try CoreHomeMarketClient.body(workspaceId: workspaceId, area: area)
        return try await send(request)
    }

    var endpoint: URL {
        baseURL.appendingPathComponent("api/workspace/location")
    }

    static func body(workspaceId: UUID, area: CoreArea) throws -> Data {
        struct Body: Encodable {
            let workspace_id: String
            let zip: String
            let city: String?
            let state: String?
            let time_zone: String?
            let latitude: Double?
            let longitude: Double?
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(Body(
            workspace_id: workspaceId.uuidString.lowercased(),
            zip: area.zip,
            city: area.city,
            state: area.state,
            time_zone: area.timeZone,
            latitude: area.latitude,
            longitude: area.longitude
        ))
    }

    static func decode(status: Int, data: Data) throws -> Reply {
        if (200..<300).contains(status) {
            return try JSONDecoder().decode(Reply.self, from: data)
        }
        struct ErrorBody: Decodable {
            struct Inner: Decodable { let code: String?; let message: String? }
            let error: Inner?
        }
        let parsed = try? JSONDecoder().decode(ErrorBody.self, from: data)
        throw Failure(
            status: status,
            code: parsed?.error?.code ?? "server_error",
            message: parsed?.error?.message ?? "The home market could not be saved. Try again."
        )
    }

    private func send(_ request: URLRequest) async throws -> Reply {
        var request = request
        request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return try CoreHomeMarketClient.decode(status: status, data: data)
    }
}
