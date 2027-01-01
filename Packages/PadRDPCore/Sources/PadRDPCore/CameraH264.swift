import Foundation

/// VideoToolbox emits length-prefixed NAL units and out-of-band parameter sets.
/// [MS-RDPECAM] §2.2.3.8.1 needs one Annex B picture with in-band SPS/PPS.
public enum CameraH264 {
    public static func annexB(_ avcc: Data, lengthBytes: Int, parameterSets: [Data]) -> Data? {
        guard [1, 2, 4].contains(lengthBytes), !avcc.isEmpty else { return nil }
        let startCode = Data([0, 0, 0, 1])
        var remaining = avcc
        var picture = Data(capacity: avcc.count)
        var idr = false
        var hasSlice = false
        while !remaining.isEmpty {
            guard remaining.count >= lengthBytes else { return nil }
            let count = remaining.prefix(lengthBytes).reduce(0) { ($0 << 8) | Int($1) }
            remaining = remaining.dropFirst(lengthBytes)
            guard count > 0, count <= remaining.count, let header = remaining.first else { return nil }
            let type = header & 0x1f
            if type == 5 { idr = true }
            if type == 1 || type == 5 { hasSlice = true }
            picture.append(startCode)
            picture.append(remaining.prefix(count))
            remaining = remaining.dropFirst(count)
        }
        guard hasSlice else { return nil }
        guard idr else { return picture }
        let kinds = parameterSets.compactMap { $0.first }.map { $0 & 0x1f }
        guard kinds.contains(7), kinds.contains(8) else { return nil }
        var result = Data()
        for unit in parameterSets where !unit.isEmpty {
            result.append(startCode)
            result.append(unit)
        }
        result.append(picture)
        return result
    }
}
