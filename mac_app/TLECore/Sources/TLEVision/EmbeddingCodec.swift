// Float32 ⇄ packed float16 conversion for stored embeddings (half the size, same ranking).

import Accelerate
import Foundation

public enum EmbeddingCodec {
    /// Packs float32 values as float16 (native little-endian on Apple platforms).
    public static func encode(_ values: [Float]) -> Data {
        guard !values.isEmpty else { return Data() }
        var out = Data(count: values.count * 2)
        values.withUnsafeBufferPointer { src in
            out.withUnsafeMutableBytes { dst in
                guard let srcPtr = src.baseAddress, let dstPtr = dst.baseAddress else { return }
                var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: srcPtr), height: 1,
                                      width: vImagePixelCount(values.count), rowBytes: values.count * 4)
                var d = vImage_Buffer(data: dstPtr, height: 1,
                                      width: vImagePixelCount(values.count), rowBytes: values.count * 2)
                vImageConvert_PlanarFtoPlanar16F(&s, &d, 0)
            }
        }
        return out
    }

    /// Unpacks float16 bytes into float32 values.
    public static func decode(_ data: Data) -> [Float] {
        let n = data.count / 2
        var out = [Float](repeating: 0, count: n)
        guard n > 0 else { return out }
        decode(data, into: &out, offset: 0, count: n)
        return out
    }

    /// Unpacks `count` float16 values starting at value index `offset` of `data` into `out`.
    static func decode(_ data: Data, into out: inout [Float], offset: Int, count: Int) {
        guard count > 0, offset >= 0, (offset + count) * 2 <= data.count, count <= out.count else { return }
        out.withUnsafeMutableBufferPointer { dst in
            guard let dstPtr = dst.baseAddress else { return }
            decode(data, into: dstPtr, offset: offset, count: count)
        }
    }

    /// Unpacks `count` float16 values starting at value index `offset` of `data` directly into `dst`.
    static func decode(_ data: Data, into dst: UnsafeMutablePointer<Float>, offset: Int, count: Int) {
        guard count > 0, offset >= 0, (offset + count) * 2 <= data.count else { return }
        data.withUnsafeBytes { src in
            guard let srcPtr = src.baseAddress else { return }
            var s = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: srcPtr + offset * 2), height: 1,
                                  width: vImagePixelCount(count), rowBytes: count * 2)
            var d = vImage_Buffer(data: dst, height: 1,
                                  width: vImagePixelCount(count), rowBytes: count * 4)
            vImageConvert_Planar16FtoPlanarF(&s, &d, 0)
        }
    }

    /// Scales `v` to unit length (no-op for the zero vector).
    public static func normalized(_ v: [Float]) -> [Float] {
        var norm: Float = 0
        vDSP_svesq(v, 1, &norm, vDSP_Length(v.count))
        norm = norm.squareRoot()
        guard norm > 0 else { return v }
        return vDSP.divide(v, norm)
    }

    public static func dot(_ a: [Float], _ b: [Float]) -> Float {
        vDSP.dot(a, b)
    }
}
