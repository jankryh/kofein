// sign_update.swift — Ed25519 signing for Kofein update archives.
//
//   swift Tools/sign_update.swift --generate     create the signing key in the login keychain (once),
//                                                writes the public key to Resources/update_public_key.txt
//   swift Tools/sign_update.swift --public       print the public key (base64)
//   swift Tools/sign_update.swift <file.zip>     write <file.zip>.sig (base64 Ed25519 signature)
//   swift Tools/sign_update.swift --verify <file.zip>   verify <file.zip>.sig against the public key file
//
// The private key never leaves the keychain item "kofein-update-ed25519". Back it up (Keychain Access →
// login → kofein-update-ed25519 → export / copy to a password manager): without it you can't ship updates
// that existing installs will accept.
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
switch args.first {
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
    fail("usage: sign_update.swift --generate | --public | --verify <zip> | <zip>")
}
