import Foundation

// SHA-256 and SHA-1 with CryptoKit's names, for names and checks of files. Written for tests, not for secrets or speed.

public struct SHA256Digest: Sequence, Hashable, Sendable {
    let bytes: [UInt8]
    public func makeIterator() -> IndexingIterator<[UInt8]> { bytes.makeIterator() }
}

public struct SHA256 {
    private var data: [UInt8] = []

    public init() {}
    public mutating func update<D: DataProtocol>(data new: D) { data.append(contentsOf: new) }
    public func finalize() -> SHA256Digest { Self.digest(data) }
    public static func hash<D: DataProtocol>(data: D) -> SHA256Digest { digest(Array(data)) }

    /// The first 32 bits of the fractional parts of the cube roots of the first 64 primes.
    private static let constants: [UInt32] = {
        var primes: [Int] = [], candidate = 2
        while primes.count < 64 {
            if primes.allSatisfy({ candidate % $0 != 0 }) { primes.append(candidate) }
            candidate += 1
        }
        return primes.map { prime in
            let root = cbrt(Double(prime))
            return UInt32((root - root.rounded(.down)) * 4_294_967_296)
        }
    }()

    private static func digest(_ message: [UInt8]) -> SHA256Digest {
        func rotated(_ x: UInt32, _ count: UInt32) -> UInt32 { x >> count | x << (32 - count) }
        var hash: [UInt32] = [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]
        for block in blocks(of: message) {
            var w = block
            for i in 16..<64 {
                let s0 = rotated(w[i - 15], 7) ^ rotated(w[i - 15], 18) ^ (w[i - 15] >> 3)
                let s1 = rotated(w[i - 2], 17) ^ rotated(w[i - 2], 19) ^ (w[i - 2] >> 10)
                w.append(w[i - 16] &+ s0 &+ w[i - 7] &+ s1)
            }
            var v = hash
            for i in 0..<64 {
                let s1 = rotated(v[4], 6) ^ rotated(v[4], 11) ^ rotated(v[4], 25)
                let choice = (v[4] & v[5]) ^ (~v[4] & v[6])
                let t1 = v[7] &+ s1 &+ choice &+ constants[i] &+ w[i]
                let s0 = rotated(v[0], 2) ^ rotated(v[0], 13) ^ rotated(v[0], 22)
                let majority = (v[0] & v[1]) ^ (v[0] & v[2]) ^ (v[1] & v[2])
                v = [t1 &+ s0 &+ majority, v[0], v[1], v[2], v[3] &+ t1, v[4], v[5], v[6]]
            }
            hash = zip(hash, v).map { $0 &+ $1 }
        }
        return SHA256Digest(bytes: bytes(of: hash))
    }
}

public enum Insecure {
    public enum SHA1 {
        public static func hash<D: DataProtocol>(data: D) -> [UInt8] {
            func rotated(_ x: UInt32, _ count: UInt32) -> UInt32 { x << count | x >> (32 - count) }
            var hash: [UInt32] = [0x67452301, 0xefcdab89, 0x98badcfe, 0x10325476, 0xc3d2e1f0]
            for block in blocks(of: Array(data)) {
                var w = block
                for i in 16..<80 { w.append(rotated(w[i - 3] ^ w[i - 8] ^ w[i - 14] ^ w[i - 16], 1)) }
                var (a, b, c, d, e) = (hash[0], hash[1], hash[2], hash[3], hash[4])
                for i in 0..<80 {
                    let mixed: UInt32, constant: UInt32
                    switch i {
                    case ..<20: (mixed, constant) = ((b & c) | (~b & d), 0x5a827999)
                    case ..<40: (mixed, constant) = (b ^ c ^ d, 0x6ed9eba1)
                    case ..<60: (mixed, constant) = ((b & c) | (b & d) | (c & d), 0x8f1bbcdc)
                    default: (mixed, constant) = (b ^ c ^ d, 0xca62c1d6)
                    }
                    let next = rotated(a, 5) &+ mixed &+ e &+ constant &+ w[i]
                    (a, b, c, d, e) = (next, a, rotated(b, 30), c, d)
                }
                hash = zip(hash, [a, b, c, d, e]).map { $0 &+ $1 }
            }
            return bytes(of: hash)
        }
    }
}

/// The message padded with its length, as blocks of 16 big-endian words.
private func blocks(of message: [UInt8]) -> [[UInt32]] {
    var padded = message + [0x80]
    while padded.count % 64 != 56 { padded.append(0) }
    padded += bytes(of: [UInt32(truncatingIfNeeded: (message.count * 8) >> 32), UInt32(truncatingIfNeeded: message.count * 8)])
    return stride(from: 0, to: padded.count, by: 64).map { block in
        stride(from: block, to: block + 64, by: 4).map { i in
            UInt32(padded[i]) << 24 | UInt32(padded[i + 1]) << 16 | UInt32(padded[i + 2]) << 8 | UInt32(padded[i + 3])
        }
    }
}

private func bytes(of words: [UInt32]) -> [UInt8] {
    words.flatMap { word in [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: word >> $0) } }
}
