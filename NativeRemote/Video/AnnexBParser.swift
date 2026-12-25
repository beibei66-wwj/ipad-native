import Foundation

/// Splits one Annex-B access unit into NAL units. The PC streamer emits one
/// access unit per packet (delimited by AUD NALs) and repeats SPS/PPS before
/// every IDR, so each keyframe is self-contained for a late-joining client.
enum AnnexBParser {
    struct NALUnit {
        let type: UInt8
        let data: Data
    }

    static func nalUnits(in accessUnit: Data) -> [NALUnit] {
        let bytes = [UInt8](accessUnit)
        let count = bytes.count
        guard count >= 4 else { return [] }

        // Find every 00 00 01 start-code prefix. A leading zero of a four-byte
        // start code is treated as trailing_zero_8bits of the previous NAL and
        // removed by the trailing-zero trim below. This mirrors the JS parser
        // and handles the AUD splitter's occasional zero-byte overhang.
        var starts: [Int] = []
        var index = 0
        while index + 2 < count {
            if bytes[index] == 0, bytes[index + 1] == 0, bytes[index + 2] == 1 {
                starts.append(index)
                index += 3
            } else {
                index += 1
            }
        }
        guard !starts.isEmpty else { return [] }

        var result: [NALUnit] = []
        result.reserveCapacity(starts.count)
        for (startIndex, start) in starts.enumerated() {
            let nalStart = start + 3
            let rawEnd = startIndex + 1 < starts.count ? starts[startIndex + 1] : count
            guard nalStart < rawEnd else { continue }

            var nalEnd = rawEnd
            while nalEnd > nalStart, bytes[nalEnd - 1] == 0 {
                nalEnd -= 1
            }
            guard nalEnd > nalStart else { continue }

            let payload = accessUnit.subdata(in: (accessUnit.startIndex + nalStart)..<(accessUnit.startIndex + nalEnd))
            result.append(NALUnit(type: payload[payload.startIndex] & 0x1f, data: payload))
        }
        return result
    }
}
