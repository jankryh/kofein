// KofeinCore — pure, UI-free logic shared by the app (compiled together with main.swift by build.sh)
// and unit-tested via SwiftPM (`swift test`).
import CryptoKit
import Foundation

/// Semantic-ish version comparison: "1.10.0" > "1.9.3". Missing components count as 0.
func versionIsNewer(_ a: String, than b: String) -> Bool {
    let pa = a.split(separator: ".").map { Int($0) ?? 0 }
    let pb = b.split(separator: ".").map { Int($0) ?? 0 }
    for i in 0..<max(pa.count, pb.count) {
        let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
        if x != y { return x > y }
    }
    return false
}

/// Anti-downgrade rule for updates: strictly newer version, or the same version with a higher build.
func updateIsAcceptable(newVersion: String, newBuild: Int, currentVersion: String, currentBuild: Int) -> Bool {
    versionIsNewer(newVersion, than: currentVersion) || (newVersion == currentVersion && newBuild > currentBuild)
}

/// Parses "17:30" / "1730" / "9:05" into the next occurrence of that clock time after `now`.
func nextOccurrence(of hhmm: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
    let digits = hhmm.filter(\.isNumber)
    guard digits.count == 3 || digits.count == 4, let v = Int(digits) else { return nil }
    let h = v / 100, m = v % 100
    guard (0..<24).contains(h), (0..<60).contains(m) else { return nil }
    guard let today = calendar.date(bySettingHour: h, minute: m, second: 0, of: now) else { return nil }
    return today > now ? today : calendar.date(byAdding: .day, value: 1, to: today)
}

/// Duration requested via the URL scheme. nil = indefinite. Accepts seconds / minutes / hours / until=HH:MM.
func sessionSeconds(from q: [String: String], now: Date = Date(), calendar: Calendar = .current) -> Int? {
    if let u = q["until"], let date = nextOccurrence(of: u, now: now, calendar: calendar) { return max(Int(date.timeIntervalSince(now)), 60) }
    var total = 0
    if let s = q["seconds"].flatMap(Int.init), s > 0 { total += s }
    if let m = q["minutes"].flatMap(Int.init), m > 0 { total += m * 60 }
    if let h = q["hours"].flatMap(Int.init), h > 0 { total += h * 3600 }
    return total > 0 ? min(total, 7 * 24 * 3600) : nil
}

/// "Custom duration" input: "90" = minutes, "1:30" = h:mm. Returns minutes (1 … 7 days) or nil.
func parseCustomMinutes(_ v: String) -> Int? {
    let parts = v.trimmingCharacters(in: .whitespaces).split(separator: ":")
    let minutes: Int?
    if parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<60).contains(m) { minutes = h * 60 + m }
    else if parts.count == 1 { minutes = Int(parts[0]) }
    else { minutes = nil }
    guard let minutes, minutes > 0, minutes <= 7 * 24 * 60 else { return nil }
    return minutes
}

/// Compact menu-bar countdown: "1:05" or "45m" (rounded up to the minute).
func compactCountdown(_ seconds: Int) -> String {
    let total = (max(seconds, 0) + 59) / 60
    let h = total / 60, m = total % 60
    return h > 0 ? String(format: "%d:%02d", h, m) : "\(m)m"
}

/// Ed25519 signature check for update archives.
func verifyEd25519(data: Data, signatureB64: String, publicKeyB64: String) -> Bool {
    guard let raw = Data(base64Encoded: publicKeyB64.trimmingCharacters(in: .whitespacesAndNewlines)),
          let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw),
          let sig = Data(base64Encoded: signatureB64.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
    return key.isValidSignature(sig, for: data)
}

/// Closed-lid safety cut-off decision (pure; the app feeds it live power/thermal state).
enum LidTrip: Equatable {
    case battery(Int), thermal, lowPower, maxTime(Int)
}

func lidTrip(onBattery: Bool, batteryPercent: Int?, batteryFloor: Int, thermalSerious: Bool,
             lowPowerMode: Bool, maxHours: Int, since: Date?, now: Date = Date()) -> LidTrip? {
    if onBattery, let p = batteryPercent, p < batteryFloor { return .battery(p) }
    if thermalSerious { return .thermal }
    if onBattery, lowPowerMode { return .lowPower }
    if maxHours > 0, let since, now.timeIntervalSince(since) > Double(maxHours) * 3600 { return .maxTime(maxHours) }
    return nil
}
