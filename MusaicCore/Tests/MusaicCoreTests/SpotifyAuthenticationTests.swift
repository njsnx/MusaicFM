import Foundation
import Testing
@testable import MusaicCore

struct SpotifyAuthenticationTests {
    private let redirect = URL(string: "musaicfm://spotify")!
    private let state = "fixture-state"

    @Test(arguments: ["musaicfm://spotify", "musaicfm://spotify/", "MUSAICFM://spotify", "musaicfm://spotify:0"])
    func acceptedCallbackPreservesAuthorizationCode(_ base: String) throws {
        let callback = try #require(URL(string: base + "?state=fixture-state&code=fixture-code"))
        #expect(try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state) == "fixture-code")
    }

    @Test(arguments: [
        "other://spotify?state=fixture-state&code=fixture-code",
        "musaicfm://other?state=fixture-state&code=fixture-code",
        "musaicfm://spotify:443?state=fixture-state&code=fixture-code",
        "musaicfm://spotify/other?state=fixture-state&code=fixture-code",
        "musaicfm://user@spotify?state=fixture-state&code=fixture-code",
        "musaicfm://spotify?state=fixture-state&code=fixture-code#fragment"
    ])
    func unexpectedOriginCannotExchangeCodes(_ raw: String) throws {
        let callback = try #require(URL(string: raw))
        #expect(throws: SpotifyCallbackError.unexpectedCallback) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
    }

    @Test func nilCallbackIsRejected() {
        #expect(throws: SpotifyCallbackError.unexpectedCallback) {
            try SpotifyCallbackValidator.validate(callbackURL: nil, redirectURL: redirect, expectedState: state)
        }
    }

    @Test(arguments: [
        "state=fixture-state&state=fixture-state&code=code",
        "state=fixture-state&code=one&code=two",
        "state=fixture-state&code=one&unknown=one&unknown=two"
    ])
    func duplicateParametersAreRejectedIncludingUnknownNames(_ query: String) throws {
        let callback = try #require(URL(string: "musaicfm://spotify?" + query))
        #expect(throws: SpotifyCallbackError.duplicateParameter) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
    }

    @Test(arguments: ["code=code", "state=wrong&code=code", "error=access_denied"])
    func unverifiedStateCannotAuthorizeOrReportTrustedDenial(_ query: String) throws {
        let callback = try #require(URL(string: "musaicfm://spotify?" + query))
        #expect(throws: SpotifyCallbackError.stateMismatch) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
    }

    @Test func emptyExpectedStateIsNeverAccepted() throws {
        let callback = try #require(URL(string: "musaicfm://spotify?state=&code=code"))
        #expect(throws: SpotifyCallbackError.stateMismatch) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: "")
        }
    }

    @Test func verifiedDenialAndContradictoryResultsAreDistinct() throws {
        let denial = try #require(URL(string: "musaicfm://spotify?state=fixture-state&error=access_denied"))
        #expect(throws: SpotifyCallbackError.accessDenied) {
            try SpotifyCallbackValidator.validate(callbackURL: denial, redirectURL: redirect, expectedState: state)
        }
        let conflict = try #require(URL(string: "musaicfm://spotify?state=fixture-state&code=code&error=access_denied"))
        #expect(throws: SpotifyCallbackError.contradictoryResponse) {
            try SpotifyCallbackValidator.validate(callbackURL: conflict, redirectURL: redirect, expectedState: state)
        }
    }

    @Test(arguments: ["state=fixture-state", "state=fixture-state&code="])
    func missingOrEmptyCodeCannotReachExchange(_ query: String) throws {
        let callback = try #require(URL(string: "musaicfm://spotify?" + query))
        #expect(throws: SpotifyCallbackError.missingCode) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
    }

    @Test func fixedPathCallbacksDoNotAcquireRootSlashException() throws {
        let callback = try #require(URL(string: "musaicfm://spotify/?state=fixture-state&code=code"))
        let fixed = try #require(URL(string: "musaicfm://spotify/callback"))
        #expect(throws: SpotifyCallbackError.unexpectedCallback) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: fixed, expectedState: state)
        }
    }

    @Test func maliciousProviderTextNeverAppearsInErrors() throws {
        let callback = try #require(URL(string: "musaicfm://spotify?state=fixture-state&error=untrusted-text&error_description=private-provider-content"))
        let error = #expect(throws: SpotifyCallbackError.providerError) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
        #expect(error?.rawValue == 8)
        #expect(error?.localizedDescription.contains("untrusted-text") == false)
        #expect(error?.localizedDescription.contains("private-provider-content") == false)
        #expect(error?.localizedDescription.contains(state) == false)
    }

    @Test func knownProviderErrorRemainsActionableWithoutUntrustedDescription() throws {
        let callback = try #require(URL(string: "musaicfm://spotify?state=fixture-state&error=invalid_request&error_description=private-provider-content"))
        let error = #expect(throws: SpotifyCallbackError.self) {
            try SpotifyCallbackValidator.validate(callbackURL: callback, redirectURL: redirect, expectedState: state)
        }
        #expect(error?.rawValue == 8)
        #expect(error?.localizedDescription.contains("invalid_request") == true)
        #expect(error?.localizedDescription.contains("private-provider-content") == false)
        let bridged = try #require(error) as NSError
        #expect(bridged.domain == "com.obrhoff.MusaicFM.Auth")
        #expect(bridged.code == 8)
        #expect(bridged.localizedDescription.contains("invalid_request"))
    }

    @Test func pkceMatchesRFC7636S256Example() {
        #expect(SpotifyPKCE.challenge(for: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
    }

    @Test func generatedVerifierHasRequiredLengthAndAlphabet() throws {
        let first = try SpotifyPKCE.randomVerifier()
        let second = try SpotifyPKCE.randomVerifier()
        #expect(first.count == 43)
        #expect(second.count == 43)
        #expect(first != second)
        #expect(first.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    }
}
