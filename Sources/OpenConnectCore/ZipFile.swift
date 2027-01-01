import Compression
import Foundation

/// Reads files from a zip archive in memory, so private keys are not written to the disk.
public enum ZipFile {
    static let maxFileSize = 1 << 20

    /// The files whose name ends with `suffix`, without their folders.
    public static func files(in data: Data, suffix: String) throws -> [(name: String, data: Data)] {
        let broken = RequestError(message: "The zip file is damaged or not supported.")
        let bytes = [UInt8](data)
        func number(_ at: Int, _ size: Int) throws -> Int {
            guard at >= 0, at + size <= bytes.count else { throw broken }
            return (0..<size).reduce(0) { $0 | Int(bytes[at + $1]) << ($1 * 8) }
        }
        // The end record is in the last 22 bytes, or earlier when the archive has a comment.
        guard bytes.count >= 22, let end = try stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 65535), by: -1)
            .first(where: { try number($0, 4) == 0x0605_4B50 }) else { throw broken }
        var at = try number(end + 16, 4)
        var result: [(String, Data)] = []
        for _ in 0..<(try number(end + 10, 2)) {
            guard try number(at, 4) == 0x0201_4B50 else { throw broken }
            let flags = try number(at + 8, 2), method = try number(at + 10, 2)
            let packed = try number(at + 20, 4), size = try number(at + 24, 4)
            let nameLength = try number(at + 28, 2), local = try number(at + 42, 4)
            guard at + 46 + nameLength <= bytes.count else { throw broken }
            let path = String(decoding: bytes[(at + 46)..<(at + 46 + nameLength)], as: UTF8.self)
            at += 46 + nameLength + (try number(at + 30, 2)) + (try number(at + 32, 2))

            let name = path.split(separator: "/").last.map(String.init) ?? ""
            guard name.lowercased().hasSuffix(suffix), !name.hasPrefix("."), !path.hasPrefix("__MACOSX/"), !path.hasSuffix("/") else { continue }
            guard flags & 1 == 0 else { throw RequestError(message: "The zip file has a password.") }
            guard size <= maxFileSize, try number(local, 4) == 0x0403_4B50 else { throw broken }
            let start = local + 30 + (try number(local + 26, 2)) + (try number(local + 28, 2))
            guard start + packed <= bytes.count else { throw broken }
            let content = Array(bytes[start..<(start + packed)])
            switch method {
            case 0 where packed == size: result.append((name, Data(content)))
            case 8:
                var output = [UInt8](repeating: 0, count: size + 1) // one more, to notice a wrong size
                let count = compression_decode_buffer(&output, output.count, content, content.count, nil, COMPRESSION_ZLIB)
                guard count == size else { throw broken }
                result.append((name, Data(output.prefix(size))))
            default: throw broken
            }
        }
        return result
    }
}
