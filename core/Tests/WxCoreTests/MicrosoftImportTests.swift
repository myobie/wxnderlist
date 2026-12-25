import Foundation
import Testing
@testable import WxCore

/// The page the apps open is on the server the account is on, whatever its address looks like.
struct MicrosoftImportTests {
    @Test func thePageIsOnTheAccountsServer() {
        #expect(MicrosoftImport.page(server: "https://wx.example.com")?.absoluteString == "https://wx.example.com/import/microsoft")
        #expect(MicrosoftImport.page(server: "https://wx.example.com/")?.absoluteString == "https://wx.example.com/import/microsoft")
        #expect(MicrosoftImport.page(server: "http://localhost:4000")?.absoluteString == "http://localhost:4000/import/microsoft")
        #expect(MicrosoftImport.page(server: "") == nil)
    }
}
