// sign_update.swift — Ed25519 signing for Kofein update archives.
//
//   swift Tools/sign_update.swift --generate     create the signing key in the login keychain (once),
//                                                writes the public key to Resources/update_public_key.txt
//   swift Tools/sign_update.swift --public       print the public key (base64)
//   swift Tools/sign_update.swift <file.zip>     write <file.zip>.sig (base64 Ed25519 signature)
//   swift Tools/sign_update.swift --verify <file.zip>   verify <file.zip>.sig against the public key file
//   swift Tools/sign_update.swift --export <file>       passphrase-encrypted backup of the private key
//   swift Tools/sign_update.swift --import <file>       restore that backup into the keychain (new Mac)
//
// The private key lives in the keychain item "kofein-update-ed25519". Keep an encrypted backup
// (--export) somewhere safe: without it you can't ship updates that existing installs will accept.
import CryptoKit
import Foundation
import Security

let service = "kofein-update-ed25519"
let account = "kofein"
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
let pubFile = root.appendingPathComponent("Resources/update_public_key.txt")

func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

func loadKey() -> Curve25519.Signing.PrivateKey? {
    let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                            kSecAttrAccount as String: account, kSecReturnData as String: true]
    var out: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
    return try? Curve25519.Signing.PrivateKey(rawRepresentation: d)
}

let args = Array(CommandLine.arguments.dropFirst())

/// Reads a passphrase from the terminal without echo.
func passphrase(_ prompt: String) -> String {
    guard let p = getpass(prompt), let s = String(validatingCString: p), s.count >= 12 else {
        fail("Passphrase must be at least 12 characters.")
    }
    return s
}

/// AES-GCM key from passphrase via iterated SHA-256 (PBKDF-like; CryptoKit has no PBKDF2).
func derive(_ pass: String, salt: Data) -> SymmetricKey {
    var d = Data(pass.utf8) + salt
    for _ in 0..<200_000 { d = Data(SHA256.hash(data: d)) + salt }
    return SymmetricKey(data: SHA256.hash(data: d))
}

switch args.first {
case "--export":
    // Encrypted backup of the private key: store the file anywhere (USB stick, Dropbox, iCloud Drive);
    // without the passphrase it's useless.
    guard args.count == 2 else { fail("usage: --export <backup-file>") }
    guard let key = loadKey() else { fail("No key in keychain.") }
    let p1 = passphrase("Backup passphrase (min 12 chars): ")
    guard passphrase("Repeat passphrase: ") == p1 else { fail("Passphrases don't match.") }
    var salt = Data(count: 16); _ = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
    let box = try! AES.GCM.seal(key.rawRepresentation, using: derive(p1, salt: salt))
    let out = "kofein-update-key-v1\n" + salt.base64EncodedString() + "\n" + box.combined!.base64EncodedString() + "\n"
    let url = URL(fileURLWithPath: args[1])
    try! out.write(to: url, atomically: true, encoding: .utf8)
    chmod(url.path, 0o600)
    print("Encrypted backup written to \(url.path). Public key: \(key.publicKey.rawRepresentation.base64EncodedString())")
case "--import":
    guard args.count == 2 else { fail("usage: --import <backup-file>") }
    if loadKey() != nil { fail("A key already exists in the keychain. Refusing to overwrite.") }
    let lines = (try? String(contentsOfFile: args[1], encoding: .utf8))?.split(separator: "\n").map(String.init) ?? []
    guard lines.count >= 3, lines[0] == "kofein-update-key-v1", let salt = Data(base64Encoded: lines[1]),
          let combined = Data(base64Encoded: lines[2]) else { fail("Not a Kofein key backup.") }
    let pass = passphrase("Backup passphrase: ")
    guard let raw = try? AES.GCM.open(AES.GCM.SealedBox(combined: combined), using: derive(pass, salt: salt)),
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: raw) else { fail("Wrong passphrase or corrupted file.") }
    let shipped = (try? String(contentsOf: pubFile, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    if let shipped, shipped != key.publicKey.rawRepresentation.base64EncodedString() {
        fail("This key does not match Resources/update_public_key.txt — refusing to import.")
    }
    let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                              kSecAttrAccount as String: account, kSecAttrLabel as String: "Kofein update signing key (Ed25519)",
                              kSecValueData as String: key.rawRepresentation]
    guard SecItemAdd(add as CFDictionary, nil) == errSecSuccess else { fail("SecItemAdd failed") }
    print("Imported into the keychain.")
case "--generate":
    if loadKey() != nil { fail("Key already exists in the keychain (\(service)). Refusing to overwrite.") }
    let key = Curve25519.Signing.PrivateKey()
    let add: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                              kSecAttrAccount as String: account, kSecAttrLabel as String: "Kofein update signing key (Ed25519)",
                              kSecValueData as String: key.rawRepresentation]
    let st = SecItemAdd(add as CFDictionary, nil)
    guard st == errSecSuccess else { fail("SecItemAdd failed: \(st)") }
    let pub = key.publicKey.rawRepresentation.base64EncodedString()
    try! (pub + "\n").write(to: pubFile, atomically: true, encoding: .utf8)
    print("Generated. Public key: \(pub)\nWritten to \(pubFile.path). Back up the keychain item '\(service)'.")
case "--public":
    guard let key = loadKey() else { fail("No key in keychain. Run --generate first.") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case "--verify":
    guard args.count == 2 else { fail("usage: --verify <file.zip>") }
    let file = URL(fileURLWithPath: args[1])
    guard let pubB64 = try? String(contentsOf: pubFile, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
          let pubData = Data(base64Encoded: pubB64), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: pubData),
          let sigB64 = try? String(contentsOf: URL(fileURLWithPath: file.path + ".sig"), encoding: .utf8),
          let sig = Data(base64Encoded: sigB64.trimmingCharacters(in: .whitespacesAndNewlines)),
          let data = try? Data(contentsOf: file) else { fail("Missing file, signature or public key.") }
    if pub.isValidSignature(sig, for: data) { print("OK: valid signature") } else { fail("INVALID signature") }
case .some(let path) where !path.hasPrefix("-"):
    guard let key = loadKey() else { fail("No key in keychain. Run --generate first.") }
    let file = URL(fileURLWithPath: path)
    guard let data = try? Data(contentsOf: file) else { fail("Can't read \(path)") }
    let sig = try! key.signature(for: data).base64EncodedString()
    try! (sig + "\n").write(to: URL(fileURLWithPath: file.path + ".sig"), atomically: true, encoding: .utf8)
    print("Signed: \(file.lastPathComponent).sig")
default:
    fail("usage: sign_update.swift --generate | --public | --verify <zip> | --export <file> | --import <file> | <zip>")
}
