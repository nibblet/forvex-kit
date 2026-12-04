import Foundation
import Testing
@testable import ForvexCore

@Suite("Home market: rules")
struct CoreAreaRuleTests {
    @Test("A ZIP is five digits, with or without the +4")
    func zips() {
        #expect(CoreArea.normalizedZip("28205") == "28205")
        #expect(CoreArea.normalizedZip(" 28205-1234 ") == "28205")
        #expect(CoreArea.normalizedZip("2820") == nil)
        #expect(CoreArea.normalizedZip("28205-12") == nil)
        #expect(CoreArea.normalizedZip("Charlotte") == nil)
        #expect(CoreArea.normalizedZip("２８２０５") == nil)
        #expect(CoreArea.normalizedZip(nil) == nil)
    }

    @Test("A state becomes its two-letter code either way it is written")
    func states() {
        #expect(CoreArea.stateCode("NC") == "NC")
        #expect(CoreArea.stateCode("ky") == "KY")
        #expect(CoreArea.stateCode("North Carolina") == "NC")
        #expect(CoreArea.stateCode("district of columbia") == "DC")
        #expect(CoreArea.stateCode("Ontario") == nil)
        #expect(CoreArea.stateCode("ZZ") == nil)
        #expect(CoreArea.stateCode("") == nil)
    }

    @Test("The title reads city, state ZIP and drops what is missing")
    func titles() {
        #expect(CoreArea(zip: "28205", city: "Charlotte", state: "NC").title == "Charlotte, NC 28205")
        #expect(CoreArea(zip: "28205").title == "28205")
        #expect(CoreArea(zip: "", city: "Charlotte", state: "NC").title == "Charlotte, NC")
    }

    @Test("Save needs a ZIP: the picked place's, the typed one, or a ZIP on its own")
    func candidates() {
        let city = CoreArea(zip: "", city: "Charlotte", state: "NC")
        #expect(CoreArea.candidate(picked: city, zipText: "", query: "Charlotte, NC") == nil)
        #expect(CoreArea.candidate(picked: city, zipText: "28205", query: "Charlotte, NC")?.zip == "28205")
        let address = CoreArea(zip: "40208", city: "Louisville", state: "KY")
        #expect(CoreArea.candidate(picked: address, zipText: "", query: "") == address)
        #expect(CoreArea.candidate(picked: nil, zipText: "", query: "40208-1111") == CoreArea(zip: "40208"))
        #expect(CoreArea.candidate(picked: nil, zipText: "", query: "Louisville") == nil)
    }
}

@Suite("Home market: API")
struct CoreHomeMarketClientTests {
    let workspace = UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!

    @Test("The save body uses the server's snake_case names and a lower-case id")
    func body() throws {
        let area = CoreArea(zip: "28205", city: "Charlotte", state: "NC", timeZone: "America/New_York",
                            latitude: 35.2, longitude: -80.8)
        let data = try CoreHomeMarketClient.body(workspaceId: workspace, area: area)
        let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(json["workspace_id"] as? String == "6f9619ff-8b86-d011-b42d-00c04fc964ff")
        #expect(json["zip"] as? String == "28205")
        #expect(json["time_zone"] as? String == "America/New_York")
        #expect(json["latitude"] as? Double == 35.2)
    }

    @Test("A reply with a market decodes; nothing set and an editor means setup")
    func replies() throws {
        let set = Data("""
        {"location":{"zip":"28205","city":"Charlotte","state":"NC","market_id":"16740",
        "market_label":"Charlotte-Concord-Gastonia, NC-SC","time_zone":"America/New_York",
        "latitude":35.2,"longitude":-80.8,"set_at":"2026-12-04T12:00:00Z"},"can_edit":true}
        """.utf8)
        let reply = try CoreHomeMarketClient.decode(status: 200, data: set)
        #expect(reply.location?.marketLabel == "Charlotte-Concord-Gastonia, NC-SC")
        #expect(reply.location?.title == "Charlotte, NC 28205")
        #expect(reply.location?.area.zip == "28205")
        #expect(reply.needsSetup == false)

        let empty = try CoreHomeMarketClient.decode(status: 200, data: Data(#"{"location":null,"can_edit":true}"#.utf8))
        #expect(empty.needsSetup)
        let member = try CoreHomeMarketClient.decode(status: 200, data: Data(#"{"location":null,"can_edit":false}"#.utf8))
        #expect(member.needsSetup == false)
    }

    @Test("A ZIP outside the table still saves, with national defaults named")
    func outsideTable() {
        let market = CoreHomeMarket(zip: "00000")
        #expect(market.marketLine == "Outside the market table: national defaults")
    }

    @Test("A server error carries its code and message")
    func failure() {
        let data = Data(#"{"error":{"code":"workspace_forbidden","message":"Only an owner or admin can set the home market."}}"#.utf8)
        #expect(throws: CoreHomeMarketClient.Failure(status: 403, code: "workspace_forbidden",
                                                     message: "Only an owner or admin can set the home market.")) {
            try CoreHomeMarketClient.decode(status: 403, data: data)
        }
        #expect(throws: CoreHomeMarketClient.Failure(status: 502, code: "server_error",
                                                     message: "The home market could not be saved. Try again.")) {
            try CoreHomeMarketClient.decode(status: 502, data: Data("<html>".utf8))
        }
    }
}
