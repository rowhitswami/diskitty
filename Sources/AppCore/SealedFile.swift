import CryptoKit
import Foundation

/// The key that locks backups. It never leaves the user's hands: this Mac keeps it, and the recovery code is the same key on paper.
public struct BackupKey: Equatable, Sendable {
    let secret: Data

    public init() {
        // Swift's own generator is the system's secure one.
        secret = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    }

    public init?(secret: Data) {
        guard secret.count == 16 else { return nil }
        self.secret = secret
    }

    public var bytes: Data { secret }

    /// Tells one key from another, and says nothing about either.
    public var name: String { SHA256.hash(data: Data("name of a key".utf8) + secret).prefix(8).map { String(format: "%02x", $0) }.joined() }

    /// No I, L, O or U, so it can be read out loud and typed from paper.
    private static let letters = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// Seven groups of four. The last two letters catch typing mistakes.
    public var code: String {
        let bits = Self.bits(secret) + [0, 0] + Self.check(secret)
        let text = stride(from: 0, to: bits.count, by: 5).map { Self.letters[Self.number(bits[$0..<$0 + 5])] }
        return stride(from: 0, to: text.count, by: 4).map { String(text[$0..<$0 + 4]) }.joined(separator: "-")
    }

    private static func bits(_ data: Data) -> [UInt8] {
        data.flatMap { byte in (0..<8).map { i -> UInt8 in (byte >> (7 - i)) & 1 } }
    }

    private static func number(_ bits: ArraySlice<UInt8>) -> Int { bits.reduce(0) { $0 * 2 + Int($1) } }

    public init?(code: String) {
        var bits: [UInt8] = []
        for letter in code.uppercased() where letter.isLetter || letter.isNumber {
            let clean: Character = letter == "O" ? "0" : letter == "I" || letter == "L" ? "1" : letter
            guard let value = Self.letters.firstIndex(of: clean) else { return nil }
            bits += (0..<5).map { i -> UInt8 in UInt8((value >> (4 - i)) & 1) }
        }
        guard bits.count == 140, bits[128] == 0, bits[129] == 0 else { return nil }
        let data = Data(stride(from: 0, to: 128, by: 8).map { UInt8(Self.number(bits[$0..<$0 + 8])) })
        guard Array(bits[130...]) == Self.check(data) else { return nil }
        secret = data
    }

    private static func check(_ data: Data) -> [UInt8] {
        Array(bits(Data(SHA256.hash(data: Data("recovery code".utf8) + data))).prefix(10))
    }

    func forFile(_ salt: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), salt: salt, info: Data("locked backup 1".utf8), outputByteCount: 32)
    }
}

/// A file only the key can open. Any change to it, or a missing piece, is noticed.
///
/// Layout: a title line, 32 random bytes, then blocks of 1 MB, each sealed with ChaCha20-Poly1305.
/// A block's number and whether it's the last one are part of its seal, so blocks can't be cut off, swapped or repeated.
enum SealedFile {
    enum Problem: Error { case notABackup, wrongKeyOrDamaged }

    private static let title = Data("LOCKED BACKUP 1\n".utf8)
    private static let block = 1 << 20

    /// Returns a fingerprint of what went in, to compare with what comes out.
    @discardableResult
    static func seal(_ source: URL, to target: URL, key: BackupKey) throws -> Data {
        let salt = Data((0..<32).map { _ in UInt8.random(in: .min ... .max) })
        let fileKey = key.forFile(salt)
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        let output = try FileHandle(forWritingTo: target)
        defer { try? output.close() }
        try output.write(contentsOf: title + salt)
        var hash = SHA256(), number: UInt64 = 0
        var next = try read(input, block)
        while true {
            let current = next
            next = current.count < block ? Data() : try read(input, block)
            hash.update(data: current)
            let isLast = next.isEmpty
            let box = try ChaChaPoly.seal(current, using: fileKey, nonce: nonce(number, isLast), authenticating: title + salt)
            try output.write(contentsOf: box.ciphertext + box.tag)
            if isLast { break }
            number += 1
        }
        try output.synchronize()
        return Data(hash.finalize())
    }

    /// Without a target it only checks that everything can be read.
    @discardableResult
    static func open(_ source: URL, to target: URL?, key: BackupKey) throws -> Data {
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        let start = try read(input, title.count + 32)
        guard start.count == title.count + 32, start.prefix(title.count) == title else { throw Problem.notABackup }
        let fileKey = key.forFile(Data(start.suffix(32)))
        var output: FileHandle?
        if let target {
            guard FileManager.default.createFile(atPath: target.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
            output = try FileHandle(forWritingTo: target)
        }
        defer { try? output?.close() }
        var hash = SHA256(), number: UInt64 = 0
        var next = try read(input, block + 16)
        while true {
            let current = next
            next = current.count < block + 16 ? Data() : try read(input, block + 16)
            guard current.count >= 16 else { throw Problem.wrongKeyOrDamaged }
            let isLast = next.isEmpty
            guard let box = try? ChaChaPoly.SealedBox(nonce: nonce(number, isLast), ciphertext: current.dropLast(16), tag: current.suffix(16)),
                  let plain = try? ChaChaPoly.open(box, using: fileKey, authenticating: Data(start)) else { throw Problem.wrongKeyOrDamaged }
            hash.update(data: plain)
            try output?.write(contentsOf: plain)
            if isLast { break }
            number += 1
        }
        return Data(hash.finalize())
    }

    /// Whether the first block opens with this key.
    static func starts(_ source: URL, _ key: BackupKey) -> Bool {
        guard let input = try? FileHandle(forReadingFrom: source) else { return false }
        defer { try? input.close() }
        guard let start = try? read(input, title.count + 32), start.count == title.count + 32, start.prefix(title.count) == title,
              let first = try? read(input, block + 16), first.count >= 16 else { return false }
        let fileKey = key.forFile(Data(start.suffix(32)))
        return [false, true].contains { isLast in
            guard let nonce = try? nonce(0, isLast), let box = try? ChaChaPoly.SealedBox(nonce: nonce, ciphertext: first.dropLast(16), tag: first.suffix(16)) else { return false }
            return (try? ChaChaPoly.open(box, using: fileKey, authenticating: Data(start))) != nil
        }
    }

    /// Every file has a key of its own, so counting up never repeats a nonce.
    private static func nonce(_ number: UInt64, _ isLast: Bool) throws -> ChaChaPoly.Nonce {
        try ChaChaPoly.Nonce(data: withUnsafeBytes(of: number.bigEndian) { Data($0) } + [isLast ? 1 : 0, 0, 0, 0])
    }

    private static func read(_ file: FileHandle, _ count: Int) throws -> Data {
        var data = Data()
        while data.count < count, let more = try file.read(upToCount: count - data.count), !more.isEmpty { data += more }
        return data
    }
}
