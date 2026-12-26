import CZstd
import Foundation

// Owner: agent usage (ADR 0032). Decompresses the `.jsonl.zst` session logs Codex writes once a session finishes,
// using the vendored Zstandard decoder (Sources/CZstd). The input is untrusted: the decoder is upstream's fuzzed
// streaming decoder, the output is capped, and any error discards the whole file.

public enum ZstdFile {
    /// The most a compressed log may expand to. Larger files are skipped rather than read partly.
    public static var maximumOutput: Int { 256 << 20 }

    /// The decompressed contents of a Zstandard file, or nil when it is unreadable, malformed, truncated or would
    /// exceed `limit` bytes.
    public static func decompress(_ url: URL, limit: Int = maximumOutput) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return decompress(limit: limit) { count in
            // `read(upToCount:)` returns nil, not empty data, at the end of the file; only a thrown error fails.
            do { return try handle.read(upToCount: count) ?? Data() } catch { return nil }
        }
    }

    /// Decompresses in memory. For tests.
    public static func decompress(_ data: Data, limit: Int = maximumOutput) -> Data? {
        var offset = 0
        return decompress(limit: limit) { count in
            guard offset < data.count else { return Data() }
            let end = min(data.count, offset + count)
            defer { offset = end }
            return data.subdata(in: (data.startIndex + offset)..<(data.startIndex + end))
        }
    }

    private static func decompress(limit: Int, read: (Int) -> Data?) -> Data? {
        guard let stream = ZSTD_createDStream() else { return nil }
        defer { ZSTD_freeDStream(stream) }
        // Refuse frames that ask for a window over 128 MB, so a hostile header can't make the decoder allocate more.
        guard ZSTD_isError(ZSTD_DCtx_setParameter(stream, ZSTD_d_windowLogMax, 27)) == 0 else { return nil }
        let inputSize = ZSTD_DStreamInSize()
        let outputSize = ZSTD_DStreamOutSize()
        var output = Data()
        var chunk = [UInt8](repeating: 0, count: outputSize)
        // The decoder's last result: 0 when a frame has just ended, so the input may stop there.
        var last = 1
        var sawInput = false
        while true {
            guard let input = read(inputSize) else { return nil }
            if input.isEmpty { break }
            sawInput = true
            let ok: Bool = input.withUnsafeBytes { raw in
                var source = ZSTD_inBuffer(src: raw.baseAddress, size: raw.count, pos: 0)
                while source.pos < source.size {
                    let produced: Int? = chunk.withUnsafeMutableBytes { out in
                        var target = ZSTD_outBuffer(dst: out.baseAddress, size: out.count, pos: 0)
                        let result = ZSTD_decompressStream(stream, &target, &source)
                        guard ZSTD_isError(result) == 0 else { return nil }
                        last = result
                        return target.pos
                    }
                    guard let produced else { return false }
                    guard output.count + produced <= limit else { return false }
                    output.append(contentsOf: chunk[0..<produced])
                }
                return true
            }
            guard ok else { return nil }
        }
        // Flush whatever the decoder still holds after the last input.
        while last != 0 {
            var source = ZSTD_inBuffer(src: nil, size: 0, pos: 0)
            let produced: Int? = chunk.withUnsafeMutableBytes { out in
                var target = ZSTD_outBuffer(dst: out.baseAddress, size: out.count, pos: 0)
                let result = ZSTD_decompressStream(stream, &target, &source)
                guard ZSTD_isError(result) == 0 else { return nil }
                last = result
                return target.pos
            }
            // No progress with frames unfinished means the file was truncated.
            guard let produced, produced > 0 || last == 0 else { return nil }
            guard output.count + produced <= limit else { return nil }
            output.append(contentsOf: chunk[0..<produced])
        }
        return sawInput ? output : nil
    }
}
