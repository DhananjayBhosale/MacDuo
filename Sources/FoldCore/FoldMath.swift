import Foundation

public enum FoldMath {
    public static func decodeReport(_ bytes: [UInt8]) -> Double? {
        guard bytes.count >= 3, bytes[0] == 1 else { return nil }
        let angle = Int(bytes[1]) | (Int(bytes[2]) << 8)
        guard (0...180).contains(angle) else { return nil }
        return Double(angle)
    }
}

public enum FoldFramePacing {
    public static func rate(maximum: Int, externalPower: Bool, lowPower: Bool, thermalPressure: Bool, moving: Bool) -> Int {
        let cap = thermalPressure ? 30 : (externalPower && !lowPower && moving ? 120 : 60)
        return max(1,min(maximum,cap))
    }
}
