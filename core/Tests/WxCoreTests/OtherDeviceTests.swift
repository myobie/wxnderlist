import Foundation
import Testing
@testable import WxCore

/// Where to get Wxnderlist matches the shared fixture (fixtures/other_devices.json).
struct OtherDeviceTests {
    func fixture() throws -> JSONValue { try Fixtures.load("other_devices.json", as: JSONValue.self) }

    @Test func devicesMatchTheFixture() throws {
        let fixture = try fixture()
        let devices = fixture["devices"]?.arrayValue ?? []
        #expect(fixture["heading"]?.stringValue == OtherDevice.heading)
        #expect(devices.map { $0["id"]?.stringValue } == OtherDevice.all.map(\.id))
        #expect(devices.map { $0["name"]?.stringValue } == OtherDevice.all.map(\.name))
        #expect(devices.map { $0["note"]?.stringValue } == OtherDevice.all.map(\.note))
        #expect(devices.map { $0["url"]?.stringValue } == OtherDevice.all.map(\.url.absoluteString))
    }

    @Test func theWebIsTheServerYouAreOn() throws {
        for c in try fixture()["web_cases"]?.arrayValue ?? [] {
            let web = OtherDevice.web(server: c["server"]?.stringValue ?? "")
            #expect(web.note == c["address"]?.stringValue)
            #expect(web.url.absoluteString == c["url"]?.stringValue)
        }
    }

    @Test func howToGetToYourLists() throws {
        for c in try fixture()["sign_in_cases"]?.arrayValue ?? [] {
            #expect(OtherDevice.signIn(server: c["server"]?.stringValue ?? "", guest: c["guest"]?.boolValue == true) == c["text"]?.stringValue)
        }
    }

    @Test func makersMatchTheFixture() throws {
        let fixture = try Fixtures.load("makers.json", as: JSONValue.self)
        let people = fixture["people"]?.arrayValue ?? []
        #expect(fixture["line"]?.stringValue == Maker.line)
        #expect(people.map { $0["id"]?.stringValue } == Maker.all.map(\.id))
        #expect(people.map { $0["name"]?.stringValue } == Maker.all.map(\.name))
        #expect(people.map { $0["handle"]?.stringValue } == Maker.all.map(\.handle))
        #expect(people.map { $0["url"]?.stringValue } == Maker.all.map(\.url.absoluteString))
    }
}
