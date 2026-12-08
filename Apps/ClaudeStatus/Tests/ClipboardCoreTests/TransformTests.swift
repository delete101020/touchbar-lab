import Foundation
import Testing
@testable import ClipboardCore

private func b64url(_ s: String) -> String {
    Data(s.utf8).base64EncodedString()
        .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}

/// Obviously fake, unsigned tokens built here; never a real one.
private let fakeHeader = #"{"alg":"none","typ":"JWT"}"#
private let fakePayload = #"{"sub":"fake-user","name":"Fake Test User","iat":1765200000}"#
private let fakeJWT = "\(b64url(fakeHeader)).\(b64url(fakePayload))."
private let fakeSignedJWT = "\(b64url(fakeHeader)).\(b64url(fakePayload)).ZmFrZS1zaWduYXR1cmU"

private func apply(_ t: some ClipTransform, _ s: String) -> String? {
    t.apply(s, kind: ClipClassifier.classify(s))
}

private func offerIDs(_ s: String) -> [String] {
    ClipTransforms.offers(for: .text(s, kind: ClipClassifier.classify(s))).map(\.id)
}

@Suite struct JWTTests {
    @Test func decodesHeaderAndPayloadInOrder() throws {
        let out = try #require(apply(JWTDecode(), fakeJWT))
        #expect(out == """
        {
          "header": {
            "alg": "none",
            "typ": "JWT"
          },
          "payload": {
            "sub": "fake-user",
            "name": "Fake Test User",
            "iat": 1765200000
          }
        }
        """)
        #expect(apply(JWTDecode(), fakeSignedJWT) == out)
        #expect(apply(JWTDecode(), "  \(fakeJWT)\n") == out)
    }

    @Test(arguments: [
        "www.example.com", "1.2.3", "a.b.c", "hello.world.again",
        "\(b64url(fakeHeader)).\(b64url(fakePayload))",                       // two segments
        "\(b64url(fakeHeader)).\(b64url(fakePayload)).sig.extra",             // four
        "\(b64url("not json")).\(b64url(fakePayload)).sig",                  // header not JSON
        "\(b64url(#"{"typ":"JWT"}"#)).\(b64url(fakePayload)).sig",           // header without alg
        "\(b64url(fakeHeader)).\(b64url("[1,2]")).sig",                     // payload not an object
        "\(b64url(fakeHeader)).\(b64url(fakePayload)).si+g",                // non-url alphabet
        ".\(b64url(fakePayload)).sig",
    ])
    func rejectsMalformed(input: String) {
        #expect(apply(JWTDecode(), input) == nil)
    }
}

@Suite struct TimestampTests {
    @Test func secondsAndMillis() {
        #expect(apply(TimestampToDate(utc: true), "1765200000") == "2025-12-08T13:20:00Z")
        #expect(apply(TimestampToDate(utc: true), "1765200000123") == "2025-12-08T13:20:00.123Z")
        let berlinish = TimestampToDate(utc: false, timeZone: TimeZone(secondsFromGMT: 3600)!)
        #expect(berlinish.apply("1765200000", kind: .text) == "2025-12-08T14:20:00+01:00")
    }

    @Test(arguments: [
        "5551234567",      // phone-number-like, year 2145: out of range
        "0612345678",      // 1989: out of range
        "9999999999", "12345", "176520000", "17652000001", "1765200000.5", "176520000a",
        "-765200000", "1765200000 1765200000", "4102444800",
    ])
    func rejects(input: String) {
        #expect(apply(TimestampToDate(utc: true), input) == nil)
        #expect(apply(TimestampToDate(utc: false), input) == nil)
    }

    @Test func dateToTimestamp() {
        #expect(apply(DateToTimestamp(), "2025-12-08T13:20:00Z") == "1765200000")
        #expect(apply(DateToTimestamp(), "2025-12-08T14:20:00+01:00") == "1765200000")
        #expect(apply(DateToTimestamp(), "2025-12-08T13:20:00.500Z") == "1765200000.5")
        #expect(apply(DateToTimestamp(), "2025-12-08T13:20:00.000Z") == "1765200000")
    }

    @Test(arguments: [
        "2025-12-08", "2025-12-08T13:20:00", "2025-12-08 13:20:00Z", "2026-02-30T00:00:00Z",
        "2025-13-01T00:00:00Z", "2025-12-08T25:00:00Z", "2025-12-08T13:20:00+25:00", "08/12/2025",
        "yesterday", "Mon, 08 Dec 2025 13:20:00 GMT", "2025-12-08T13:20:00+0100",
    ])
    func dateRejects(input: String) {
        #expect(apply(DateToTimestamp(), input) == nil)
    }
}

@Suite struct JSONTransformTests {
    @Test func prettyPreservesKeyOrderAndLiterals() {
        let src = #"{"b":1.0,"a":[1,2,{},[]],"c":"x, y: {z} \"q\"","d":null}"#
        let pretty = apply(JSONFormat(minify: false), src)
        #expect(pretty == """
        {
          "b": 1.0,
          "a": [
            1,
            2,
            {},
            []
          ],
          "c": "x, y: {z} \\"q\\"",
          "d": null
        }
        """)
        #expect(apply(JSONFormat(minify: true), pretty!) == src)
    }

    @Test(arguments: ["{not json}", "42", "\"str\"", "[1,2,", "{\"a\":}", "null", "plain words"])
    func rejectsInvalid(input: String) {
        #expect(apply(JSONFormat(minify: false), input) == nil)
        #expect(apply(JSONFormat(minify: true), input) == nil)
    }

    @Test func offersOnlyWhatChangesSomething() {
        let ids = offerIDs(#"{"a":1}"#)
        #expect(ids.contains("json-pretty"))
        #expect(!ids.contains("json-minify"))   // already minified
        let ids2 = offerIDs("{\n  \"a\": 1\n}")
        #expect(ids2.contains("json-minify"))
        #expect(!ids2.contains("json-pretty"))  // already pretty
    }
}

@Suite struct Base64Tests {
    @Test func decodes() {
        #expect(apply(Base64Decode(), "SGVsbG8sIGZha2Ugd29ybGQh") == "Hello, fake world!")
        #expect(apply(Base64Decode(), b64url("fake?data>>here")) == "fake?data>>here")   // url-safe, unpadded
        #expect(apply(Base64Decode(), "SGVsbG8sIGZh\na2Ugd29ybGQh") == "Hello, fake world!")
    }

    @Test(arguments: [
        "Password", "Something", "deadbeefcafebabe", "3f9a0c7e2b1d4e6f", "1765200000", "hello world",
        Data((0..<32).map { UInt8($0) }).base64EncodedString(),                 // binary
        Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46]).base64EncodedString(),  // JPEG header
        "SGVsbG8=SGVs", "SGVsbG8sIGZha2Ugd29ybGQh=", "SGV+bG8_",              // malformed / mixed alphabets
        "abc",
    ])
    func rejects(input: String) {
        #expect(apply(Base64Decode(), input) == nil)
    }

    @Test func encodeRoundTrip() {
        let s = "fake ünïcødé text"
        let enc = apply(Base64Encode(), s)!
        #expect(apply(Base64Decode(), enc) == s)
    }
}

@Suite struct URLTransformTests {
    @Test func decodeAndEncode() {
        #expect(apply(URLDecode(), "a%20b%2Fc") == "a b/c")
        #expect(apply(URLDecode(), "https://example.com/?q=fake%20query") == "https://example.com/?q=fake query")
        #expect(apply(URLEncode(), "a b&c=d/é") == "a%20b%26c%3Dd%2F%C3%A9")
    }

    @Test(arguments: ["100% sure", "a%2", "plain", "%FF%FE", "50%off", "%zz"])
    func decodeRejects(input: String) {
        #expect(apply(URLDecode(), input) == nil)
    }

    @Test func encodeNotOfferedWhenUnchanged() {
        #expect(!offerIDs("abc-def_1.2~").contains("url-encode"))
        #expect(offerIDs("a b").contains("url-encode"))
    }
}

@Suite struct ColorTransformTests {
    @Test func converts() {
        #expect(apply(ColorConvert(), "#ff8800") == "rgb(255, 136, 0)")
        #expect(apply(ColorConvert(), "#F80") == "rgb(255, 136, 0)")
        #expect(apply(ColorConvert(), "rgb(255, 136, 0)") == "#FF8800")
        #expect(apply(ColorConvert(), "#ff880080") == "rgba(255, 136, 0, 0.502)")
        #expect(apply(ColorConvert(), "rgba(255, 136, 0, 0.5)") == "#FF880080")
    }

    @Test func onlyForColourKind() {
        #expect(apply(ColorConvert(), "ff8800") == nil)
        #expect(ColorConvert().apply("#ff8800", kind: .text) == nil)
    }
}

@Suite struct TransformRegistryTests {
    @Test func plainWordsGetOnlyGenericEncoders() {
        for s in ["hello", "Password", "deadbeefcafebabe", "3f9a0c7e2b1d4e6f", "Something"] {
            let offers = ClipTransforms.offers(for: .text(s, kind: ClipClassifier.classify(s)))
            #expect(offers.allSatisfy { $0.isGeneric }, "\(s): \(offers.map(\.id))")
        }
    }

    @Test func recognisedEntries() {
        #expect(offerIDs(fakeJWT).first == "jwt-decode")
        #expect(offerIDs("1765200000").prefix(2) == ["timestamp-local", "timestamp-utc"])
        #expect(offerIDs("2025-12-08T13:20:00Z").contains("date-timestamp"))
        #expect(offerIDs("#ff8800").contains("color-convert"))
        #expect(!offerIDs("5551234567").contains("timestamp-utc"))
    }

    @Test func imagesAndOversizedTextGetNothing() {
        let img = ClipContent.image(ClipImage(data: Data([1, 2, 3]), type: "public.png", pixelWidth: 1, pixelHeight: 1))
        #expect(ClipTransforms.offers(for: img).isEmpty)
        let big = "[" + String(repeating: "1,", count: ClipTransforms.maxInputBytes / 2) + "1]"
        #expect(ClipTransforms.offers(for: .text(big, kind: .json)).isEmpty)
    }

    @Test func idsAreUnique() {
        let ids = ClipTransforms.registry.map(\.id)
        #expect(Set(ids).count == ids.count)
    }
}
