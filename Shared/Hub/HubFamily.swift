import CommonCrypto
import CryptoKit
import Foundation

/// The family code ties the family's devices together, whoever's Apple Account each one uses.
/// Everything the hub sends is locked with a key made from it, so nobody without the code can read
/// it, Apple included.
struct HubFamily: Equatable {
    /// No letters or digits that look alike: no I, L, O, U, 0 or 1.
    static let alphabet = Array("23456789ABCDEFGHJKMNPQRSTVWXYZ")
    static let length = 12

    /// Twelve characters, no dashes.
    let code: String
    /// What the family's records are filed under. Says nothing about who it is.
    let id: String
    private let boxKey: SymmetricKey
    private let nameKey: SymmetricKey

    init?(code typed: String) {
        let code = Self.clean(typed)
        guard code.count == Self.length, let root = Self.stretch(code) else { return nil }
        self.code = code
        func derive(_ label: String) -> Data { Data(HMAC<SHA256>.authenticationCode(for: Data(label.utf8), using: SymmetricKey(data: root))) }
        id = derive("id").prefix(16).map { String(format: "%02x", $0) }.joined()
        boxKey = SymmetricKey(data: derive("box"))
        nameKey = SymmetricKey(data: derive("name"))
    }

    static func == (a: HubFamily, b: HubFamily) -> Bool { a.code == b.code }

    static func newCode() -> String { String((0..<length).map { _ in alphabet.randomElement()! }) }

    static func clean(_ typed: String) -> String { String(typed.uppercased().filter { alphabet.contains($0) }) }

    /// "ABCD-EFGH-JKMN", for reading out.
    static func pretty(_ code: String) -> String {
        stride(from: 0, to: code.count, by: 4).map { start in
            let from = code.index(code.startIndex, offsetBy: start)
            return String(code[from..<(code.index(from, offsetBy: 4, limitedBy: code.endIndex) ?? code.endIndex)])
        }.joined(separator: "-")
    }

    /// Slow on purpose, so guessing codes is hopeless.
    private static func stretch(_ code: String) -> Data? {
        let salt = Array("miru-family-v1".utf8), length = 32
        var out = [UInt8](repeating: 0, count: length)
        let status = CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), code, code.utf8.count, salt, salt.count,
                                          CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 210_000, &out, length)
        return status == kCCSuccess ? Data(out) : nil
    }

    func seal(_ data: Data) -> Data? { try? AES.GCM.seal(data, using: boxKey).combined }

    func open(_ box: Data) -> Data? {
        guard let sealed = try? AES.GCM.SealedBox(combined: box) else { return nil }
        return try? AES.GCM.open(sealed, using: boxKey)
    }

    /// A scrambled name, so a record's name gives nothing away. Each device has its own copy of a key.
    func name(_ text: String) -> String {
        HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: nameKey).map { String(format: "%02x", $0) }.joined()
    }

    static func passcodeHash(_ code: String) -> String { GrownUpCheck.hash(code, profile: "family-hub") }
}
