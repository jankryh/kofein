import CryptoKit
import Foundation
import Testing
@testable import KofeinCore

@Suite("Versions & anti-downgrade")
struct VersionTests {
    @Test func ordering() {
        #expect(versionIsNewer("1.10.0", than: "1.9.3"))
        #expect(versionIsNewer("2.0", than: "1.99.99"))
        #expect(versionIsNewer("1.5.1", than: "1.5"))
        #expect(!versionIsNewer("1.5.0", than: "1.5"))
        #expect(!versionIsNewer("1.4.9", than: "1.5.0"))
        #expect(!versionIsNewer("1.5.0", than: "1.5.0"))
    }

    @Test func updateAcceptance() {
        #expect(updateIsAcceptable(newVersion: "1.6.0", newBuild: 1, currentVersion: "1.5.0", currentBuild: 12))
        #expect(updateIsAcceptable(newVersion: "1.5.0", newBuild: 13, currentVersion: "1.5.0", currentBuild: 12))
        #expect(!updateIsAcceptable(newVersion: "1.5.0", newBuild: 12, currentVersion: "1.5.0", currentBuild: 12))
        #expect(!updateIsAcceptable(newVersion: "1.4.0", newBuild: 99, currentVersion: "1.5.0", currentBuild: 12))
    }
}

@Suite("Time parsing")
struct TimeTests {
    var cal: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "Europe/Prague")!; return c }
    func date(_ h: Int, _ m: Int) -> Date { cal.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: h, minute: m))! }

    @Test func untilLaterToday() {
        let d = nextOccurrence(of: "17:30", now: date(10, 0), calendar: cal)!
        #expect(cal.component(.day, from: d) == 10 && cal.component(.hour, from: d) == 17)
    }

    @Test func untilWrapsToTomorrow() {
        let d = nextOccurrence(of: "9:05", now: date(10, 0), calendar: cal)!
        #expect(cal.component(.day, from: d) == 11 && cal.component(.minute, from: d) == 5)
    }

    @Test(arguments: ["25:00", "12:60", "abc", "1", "123456", ""])
    func invalidTimes(_ s: String) { #expect(nextOccurrence(of: s, now: date(10, 0), calendar: cal) == nil) }

    @Test func customMinutes() {
        #expect(parseCustomMinutes("90") == 90)
        #expect(parseCustomMinutes(" 1:30 ") == 90)
        #expect(parseCustomMinutes("0") == nil)
        #expect(parseCustomMinutes("1:75") == nil)
        #expect(parseCustomMinutes("-5") == nil)
        #expect(parseCustomMinutes("99999") == nil)
        #expect(parseCustomMinutes("x") == nil)
    }

    @Test func urlSchemeDurations() {
        #expect(sessionSeconds(from: [:]) == nil)
        #expect(sessionSeconds(from: ["minutes": "30"]) == 1800)
        #expect(sessionSeconds(from: ["hours": "1", "minutes": "30"]) == 5400)
        #expect(sessionSeconds(from: ["minutes": "-5"]) == nil)
        #expect(sessionSeconds(from: ["hours": "9999"]) == 7 * 24 * 3600)
        let now = date(10, 0)
        #expect(sessionSeconds(from: ["until": "10:30"], now: now, calendar: cal) == 1800)
    }

    @Test func countdown() {
        #expect(compactCountdown(45 * 60) == "45m")
        #expect(compactCountdown(3600 + 5 * 60) == "1:05")
        #expect(compactCountdown(59) == "1m")
        #expect(compactCountdown(3599) == "1:00")
        #expect(compactCountdown(-3) == "0m")
    }
}

@Suite("Update signatures")
struct SignatureTests {
    @Test func validAndTampered() throws {
        let key = Curve25519.Signing.PrivateKey()
        let pub = key.publicKey.rawRepresentation.base64EncodedString()
        let data = Data("Kofein.zip contents".utf8)
        let sig = try key.signature(for: data).base64EncodedString()
        #expect(verifyEd25519(data: data, signatureB64: sig, publicKeyB64: pub))
        #expect(!verifyEd25519(data: data + Data([0]), signatureB64: sig, publicKeyB64: pub))
        let other = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        #expect(!verifyEd25519(data: data, signatureB64: sig, publicKeyB64: other))
        #expect(!verifyEd25519(data: data, signatureB64: "garbage", publicKeyB64: pub))
    }

    @Test func shippedPublicKeyIsValid() throws {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/update_public_key.txt")
        let b64 = try String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = try #require(Data(base64Encoded: b64))
        #expect(throws: Never.self) { try Curve25519.Signing.PublicKey(rawRepresentation: raw) }
    }
}

@Suite("Closed-lid guards")
struct LidGuardTests {
    @Test func trips() {
        let now = Date()
        #expect(lidTrip(onBattery: true, batteryPercent: 15, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: false, maxHours: 0, since: now, now: now) == .battery(15))
        #expect(lidTrip(onBattery: false, batteryPercent: 15, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: false, maxHours: 0, since: now, now: now) == nil)
        #expect(lidTrip(onBattery: false, batteryPercent: 100, batteryFloor: 20, thermalSerious: true,
                        lowPowerMode: false, maxHours: 0, since: now, now: now) == .thermal)
        #expect(lidTrip(onBattery: true, batteryPercent: 80, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: true, maxHours: 0, since: now, now: now) == .lowPower)
        #expect(lidTrip(onBattery: false, batteryPercent: nil, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: true, maxHours: 0, since: now, now: now) == nil)
        #expect(lidTrip(onBattery: false, batteryPercent: nil, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: false, maxHours: 2, since: now.addingTimeInterval(-3 * 3600), now: now) == .maxTime(2))
        #expect(lidTrip(onBattery: false, batteryPercent: nil, batteryFloor: 20, thermalSerious: false,
                        lowPowerMode: false, maxHours: 2, since: now.addingTimeInterval(-3600), now: now) == nil)
    }
}
