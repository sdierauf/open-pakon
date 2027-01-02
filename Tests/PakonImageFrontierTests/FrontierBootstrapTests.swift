import Testing
@testable import PakonImageFrontier

@Suite("Frontier Bootstrap", .frontierEnvReader)
struct FrontierBootstrapTests {
    @Test("FrontierError formats message")
    func errorDescription() {
        let err = FrontierError.invalidData("bad header")
        #expect(err.errorDescription?.contains("bad header") == true)
    }
}
