import SceneKit

/// Photo colours for SceneKit. A scan stores colours as normal sRGB bytes; SceneKit reads a colour source as linear
/// light. Without this step every photo colour is shown too pale.
enum CloudColours {
    /// Linear value of every possible byte.
    static let linear: [Float] = (0...255).map { byte in
        let c = Double(byte) / 255
        return Float(c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4))
    }

    /// Colour source for `r, g, b, r, g, b…` bytes, one triple for each point.
    static func source(_ rgb: [UInt8]) -> SCNGeometrySource {
        let values = rgb.map { linear[Int($0)] }
        return SCNGeometrySource(data: values.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: values.count / 3,
                                 usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
    }
}
