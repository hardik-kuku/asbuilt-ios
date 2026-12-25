import SwiftUI
import SceneKit
import AsBuiltCore

enum ViewerTool: String, CaseIterable, Identifiable {
    case rotate, move, measure, elements, section, area, layers
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var icon: String {
        switch self {
        case .rotate: return "rotate.3d"
        case .move: return "arrow.up.and.down.and.arrow.left.and.right"
        case .measure: return "ruler"
        case .elements: return "cube"
        case .section: return "square.split.1x2"
        case .area: return "crop"
        case .layers: return "square.3.layers.3d"
        }
    }
}

enum StandardView: String, CaseIterable {
    case threeD = "3D", top = "Top", front = "Front", side = "Side"
}

/// Display data prepared off the main actor.
struct ViewerCloud: @unchecked Sendable {
    let cloud: PointCloud
    let layers: CloudLayers
    /// Per layer: point indices sorted by height, and the matching heights.
    let sorted: [(layer: CloudLayers.Layer, indices: [UInt32], heights: [Float])]
    let center: Vec3
    /// Half sizes along the main direction, up, and across.
    let half: Vec3

    init?(_ cloud: PointCloud) {
        guard let layers = CloudLayers(cloud) else { return nil }
        self.cloud = cloud
        self.layers = layers
        var buckets = [[UInt32]](repeating: [], count: CloudLayers.Layer.allCases.count)
        var u: [Double] = [], y: [Double] = [], v: [Double] = []
        let c = cos(layers.yaw), s = sin(layers.yaw)
        let step = max(1, cloud.count / 50_000)
        for i in 0..<cloud.count {
            let px = cloud.positions[3 * i], py = cloud.positions[3 * i + 1], pz = cloud.positions[3 * i + 2]
            guard px.isFinite, py.isFinite, pz.isFinite else { continue }
            buckets[layers.layer(x: px, y: py, z: pz).rawValue].append(UInt32(i))
            if i % step == 0 {
                u.append(Double(px) * c + Double(pz) * s); y.append(Double(py)); v.append(Double(pz) * c - Double(px) * s)
            }
        }
        guard !u.isEmpty else { return nil }
        func span(_ a: [Double]) -> (Double, Double) {
            let b = a.sorted()
            let k = b.count / 200
            return ((b[k] + b[b.count - 1 - k]) / 2, max(0.02, (b[b.count - 1 - k] - b[k]) / 2))
        }
        let (cu, hu) = span(u), (cy, hy) = span(y), (cv, hv) = span(v)
        center = Vec3(cu * c - cv * s, cy, cu * s + cv * c)
        half = Vec3(hu, hy, hv)
        sorted = CloudLayers.Layer.allCases.map { layer in
            let idx = buckets[layer.rawValue].sorted { cloud.positions[3 * Int($0) + 1] < cloud.positions[3 * Int($1) + 1] }
            return (layer, idx, idx.map { cloud.positions[3 * Int($0) + 1] })
        }
    }
}

/// Scene, camera and visibility state of the 3D view.
@MainActor
final class ViewerModel: ObservableObject {
    @Published private(set) var data: ViewerCloud?
    @Published var tool: ViewerTool = .rotate {
        didSet {
            drawElements()
            drawArea()
            // While the box is set, everything is shown, so that you see what it leaves out.
            if (tool == .area) != (oldValue == .area) { applyRegion() }
        }
    }
    @Published private(set) var standard: StandardView? = .threeD
    @Published var hidden: Set<CloudLayers.Layer> = [] { didSet { applyVisibility() } }
    /// Height (capture frame, metres) above which points are hidden.
    @Published var cutY: Double? { didSet { applyVisibility(); drawElements() } }
    @Published var photoColour = false { didSet { applyColours() } }
    /// Drawn elements, and the one that is selected (Z up, see `ElementEdits`).
    @Published private(set) var elements: [BoxElement] = []
    @Published private(set) var selected: UUID?

    /// The box that is being set, its side that moves, and the area that is in use.
    @Published private(set) var area: ScanArea?
    @Published private(set) var region: ScanRegion?
    private var side: ScanArea.Side?

    let scene = SCNScene()
    let cameraNode = SCNNode()
    weak var view: SCNView?
    private let markerRoot = SCNNode()
    private let elementRoot = SCNNode()
    private let areaRoot = SCNNode()
    /// Which points are inside the area, per layer. Counts up so that an old answer is not used.
    private var filterRun = 0
    private var layerNodes: [(layer: CloudLayers.Layer, node: SCNNode, element: SCNGeometryElement, photo: SCNGeometry, plain: SCNGeometry, heights: [Float])] = []
    private var markers: [Vec3] = []
    private var dark = false
    private var styled = false

    // Camera: looks at `target` from angles `theta` (about the vertical) and `pitch` (down).
    private var target = Vec3.zero
    private var theta = 0.0
    private var pitch = 0.5
    /// Half of the visible height at the target, in metres.
    private var scale = 3.0
    private static let fov = 50.0

    init() {
        cameraNode.camera = SCNCamera()
        cameraNode.camera?.fieldOfView = Self.fov
        cameraNode.camera?.projectionDirection = .vertical
        scene.rootNode.addChildNode(cameraNode)
        scene.rootNode.addChildNode(elementRoot)
        scene.rootNode.addChildNode(areaRoot)
        scene.rootNode.addChildNode(markerRoot)
    }

    func show(_ d: ViewerCloud) {
        data = d
        build(d.sorted)
        // Open with the inside visible; Layers shows that the ceiling is off.
        hidden = d.layers.ceilingY == nil ? [] : [.ceiling]
        go(to: .threeD, animated: false)
    }

    /// Points of each layer, sorted by height.
    private func build(_ parts: [(layer: CloudLayers.Layer, indices: [UInt32], heights: [Float])]) {
        guard let d = data else { return }
        layerNodes.forEach { $0.node.removeFromParentNode() }
        layerNodes = []
        let n = d.cloud.count
        let vs = SCNGeometrySource(data: d.cloud.positions.withUnsafeBytes { Data($0) }, semantic: .vertex, vectorCount: n,
                                   usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        let cs = CloudColours.source(d.cloud.colors)
        for part in parts where !part.indices.isEmpty {
            let el = SCNGeometryElement(data: part.indices.withUnsafeBytes { Data($0) }, primitiveType: .point,
                                        primitiveCount: part.indices.count, bytesPerIndex: 4)
            el.pointSize = 3
            el.minimumPointScreenSpaceRadius = 0.6
            el.maximumPointScreenSpaceRadius = 1.6
            let photo = SCNGeometry(sources: [vs, cs], elements: [el])
            photo.firstMaterial?.lightingModel = .constant
            let plain = SCNGeometry(sources: [vs], elements: [el])
            plain.firstMaterial?.lightingModel = .constant
            let node = SCNNode(geometry: photo)
            scene.rootNode.addChildNode(node)
            layerNodes.append((part.layer, node, el, photo, plain, part.heights))
        }
        applyColours()
        applyVisibility()
    }

    // MARK: Area

    func setArea(_ a: ScanArea?, moving s: ScanArea.Side? = nil) {
        area = a
        side = s
        drawArea()
    }

    /// Points outside are not shown and cannot be measured. The scan file does not change.
    func use(_ r: ScanRegion?) {
        guard r != region else { return }
        region = r
        if tool != .area { applyRegion() }
    }

    private func applyRegion() {
        guard let d = data else { return }
        filterRun += 1
        let run = filterRun
        guard tool != .area, let region else { return build(d.sorted) }
        Task { @MainActor in
            let inside = await Task.detached { () -> [(layer: CloudLayers.Layer, indices: [UInt32], heights: [Float])] in
                d.sorted.map { part in
                    var indices: [UInt32] = [], heights: [Float] = []
                    for (i, h) in zip(part.indices, part.heights) {
                        let k = 3 * Int(i)
                        let p = Vec3(Double(d.cloud.positions[k]), Double(d.cloud.positions[k + 1]), Double(d.cloud.positions[k + 2]))
                        if region.contains(p.zUp) { indices.append(i); heights.append(h) }
                    }
                    return (layer: part.layer, indices: indices, heights: heights)
                }
            }.value
            if run == filterRun { build(inside) }
        }
    }

    private func drawArea() {
        areaRoot.childNodes.forEach { $0.removeFromParentNode() }
        guard tool == .area, let area else { return }
        let source = SCNGeometrySource(vertices: area.corners.map { p in
            let q = p.yUp
            return SCNVector3(Float(q.x), Float(q.y), Float(q.z))
        })
        func add(_ indices: [UInt32], _ type: SCNGeometryPrimitiveType, _ opacity: CGFloat) {
            let g = SCNGeometry(sources: [source], elements: [SCNGeometryElement(indices: indices, primitiveType: type)])
            let m = SCNMaterial()
            m.lightingModel = .constant
            m.diffuse.contents = Theme.hex(0xDA483B)
            m.transparency = opacity
            m.isDoubleSided = true
            m.readsFromDepthBuffer = false
            m.writesToDepthBuffer = false
            g.materials = [m]
            let node = SCNNode(geometry: g)
            node.renderingOrder = 15
            areaRoot.addChildNode(node)
        }
        add(ScanArea.edges, .line, 1)
        if let side {
            let f = ScanArea.face(side).map(UInt32.init)
            add([f[0], f[1], f[2], f[0], f[2], f[3]], .triangles, 0.25)
        }
    }

    // MARK: Camera

    func go(to s: StandardView, animated: Bool = true) {
        guard let d = data else { return }
        let base = -d.layers.yaw
        switch s {
        case .threeD: theta = base + 0.6; pitch = 0.5
        case .top: theta = base; pitch = Double.pi / 2
        case .front: theta = base; pitch = 0
        case .side: theta = base + Double.pi / 2; pitch = 0
        }
        standard = s
        target = d.center
        fit()
        applyCamera(animated: animated)
    }

    /// Shows the whole scan from the current direction.
    func reset() {
        guard let d = data else { return }
        if let standard { go(to: standard) } else { target = d.center; fit(); applyCamera(animated: true) }
    }

    func rotate(dx: Double, dy: Double, animated: Bool = false) {
        theta -= dx
        pitch = max(-0.5, min(Double.pi / 2, pitch + dy))
        if standard != nil { standard = nil }
        applyCamera(animated: animated)
    }

    /// Moves the scan with the finger; distances are in screen points.
    func pan(dx: Double, dy: Double) {
        let h = max(1, Double(view?.bounds.height ?? 600))
        let k = 2 * scale / h
        target = target - axis(1, 0, 0) * (dx * k) + axis(0, 1, 0) * (dy * k)
        applyCamera(animated: false)
    }

    func zoom(_ factor: Double, animated: Bool = false) {
        scale = max(0.02, min(500, scale / max(0.01, factor)))
        applyCamera(animated: animated)
    }

    private var orientation: simd_quatd {
        simd_quatd(angle: theta, axis: SIMD3(0, 1, 0)) * simd_quatd(angle: -pitch, axis: SIMD3(1, 0, 0))
    }

    private func axis(_ x: Double, _ y: Double, _ z: Double) -> Vec3 {
        let v = orientation.act(SIMD3(x, y, z))
        return Vec3(v.x, v.y, v.z)
    }

    private var isFlat: Bool { standard == .top || standard == .front || standard == .side }

    private func fit() {
        guard let d = data else { return }
        let bounds = view?.bounds.size ?? .zero
        let aspect = bounds.height > 0 ? Double(bounds.width / bounds.height) : 0.75
        let c = cos(d.layers.yaw), s = sin(d.layers.yaw)
        let right = axis(1, 0, 0), up = axis(0, 1, 0), back = axis(0, 0, 1)
        let edges = [Vec3(c, 0, s) * d.half.x, Vec3(0, 1, 0) * d.half.y, Vec3(-s, 0, c) * d.half.z]
        func extent(_ a: Vec3) -> Double { edges.reduce(0) { $0 + abs($1.dot(a)) } }
        scale = max(extent(up), extent(right) / max(0.1, aspect)) * 1.08
        // Perspective: the near side looks larger, so step back by a share of the depth.
        if !isFlat { scale += extent(back) * tan(Self.fov * Double.pi / 360) * 0.6 }
    }

    func applyCamera(animated: Bool) {
        guard let camera = cameraNode.camera else { return }
        let size = data.map { $0.half.length } ?? 5
        let near = scale / tan(Self.fov * Double.pi / 360)
        let dist = isFlat ? max(near, size * 3) : near
        let p = target + axis(0, 0, 1) * dist
        SCNTransaction.begin()
        SCNTransaction.animationDuration = animated && !UIAccessibility.isReduceMotionEnabled ? 0.35 : 0
        camera.usesOrthographicProjection = isFlat
        camera.orthographicScale = scale
        camera.zFar = dist + size * 4 + target.length
        camera.zNear = max(0.01, camera.zFar / 10_000)
        cameraNode.simdPosition = SIMD3(Float(p.x), Float(p.y), Float(p.z))
        let q = orientation
        cameraNode.simdOrientation = simd_quatf(ix: Float(q.imag.x), iy: Float(q.imag.y), iz: Float(q.imag.z), r: Float(q.real))
        SCNTransaction.commit()
        placeMarkers()
    }

    // MARK: Points

    func setDark(_ value: Bool) {
        guard dark != value || !styled else { return }
        dark = value
        styled = true
        applyColours()
        placeMarkers()
    }

    private func applyColours() {
        // White walls and ceilings would not show on the white look, so photo colours always get the dark background.
        view?.backgroundColor = Theme.hex(dark || photoColour ? 0x0B0C11 : 0xECEEF4)
        for part in layerNodes {
            let hex: UInt32
            switch part.layer {
            case .floor, .ceiling: hex = dark ? 0x6C7188 : 0xB0B6CB
            case .upright: hex = dark ? 0xA9AEC2 : 0x7D84A8
            case .other: hex = dark ? 0xFFFFFF : 0x1F2557
            }
            part.plain.firstMaterial?.diffuse.contents = Theme.hex(hex)
            part.node.geometry = photoColour ? part.photo : part.plain
        }
    }

    private func applyVisibility() {
        for part in layerNodes {
            var count = part.heights.count
            if let cutY {
                var lo = 0, hi = count
                while lo < hi {
                    let mid = (lo + hi) / 2
                    if Double(part.heights[mid]) <= cutY { lo = mid + 1 } else { hi = mid }
                }
                count = lo
            }
            part.element.primitiveRange = NSRange(location: 0, length: max(1, count))
            part.node.isHidden = count == 0 || hidden.contains(part.layer)
        }
    }

    // MARK: Elements

    func setElements(_ e: [BoxElement], selected id: UUID?) {
        guard e != elements || id != selected else { return }
        elements = e
        selected = id
        drawElements()
    }

    /// Boxes and round sections, see-through so that the points behind them stay visible.
    private func drawElements() {
        elementRoot.childNodes.forEach { $0.removeFromParentNode() }
        guard tool == .elements else { return }
        for e in elements where ElementEdits.isShown(e) && (cutY.map { e.bottom <= $0 } ?? true) {
            let isSelected = e.id == selected
            let shape = ElementShape(e)
            let source = SCNGeometrySource(vertices: shape.points.map { p in
                let q = p.yUp
                return SCNVector3(Float(q.x), Float(q.y), Float(q.z))
            })
            let colour = Theme.hex(isSelected ? 0xDA483B : ElementEdits.isUnchecked(e) ? 0xE39A2D : dark || photoColour ? 0x8FA0FF : 0x3446B0)
            func add(_ indices: [UInt32], _ type: SCNGeometryPrimitiveType, _ opacity: CGFloat, _ order: Int) {
                let g = SCNGeometry(sources: [source], elements: [SCNGeometryElement(indices: indices, primitiveType: type)])
                let m = SCNMaterial()
                m.lightingModel = .constant
                m.diffuse.contents = colour
                m.transparency = opacity
                m.isDoubleSided = true
                m.writesToDepthBuffer = false
                // The outline of the selected element shows through walls.
                m.readsFromDepthBuffer = !(isSelected && type == .line)
                g.materials = [m]
                let node = SCNNode(geometry: g)
                node.renderingOrder = order
                elementRoot.addChildNode(node)
            }
            add(shape.triangles, .triangles, isSelected ? 0.4 : 0.14, 10)
            add(shape.edges, .line, 1, isSelected ? 12 : 11)
        }
    }

    /// Size of a fingertip at the scan, in metres.
    var touchSize: Double { min(0.15, max(0.01, 14 * 2 * scale / max(1, Double(view?.bounds.height ?? 600)))) }

    // MARK: Markers

    func setMarkers(_ m: [Vec3]) { markers = m; placeMarkers() }

    /// Red squares (always facing the camera) and a line, kept at a steady size on screen.
    private func placeMarkers() {
        markerRoot.childNodes.forEach { $0.removeFromParentNode() }
        func flat(_ g: SCNGeometry, _ colour: UIColor, _ order: Int) -> SCNNode {
            let mat = SCNMaterial()
            mat.lightingModel = .constant
            mat.diffuse.contents = colour
            mat.readsFromDepthBuffer = false
            mat.writesToDepthBuffer = false
            mat.isDoubleSided = true
            g.materials = [mat]
            let n = SCNNode(geometry: g)
            n.renderingOrder = order
            return n
        }
        let unit = CGFloat(2 * scale / max(1, Double(view?.bounds.height ?? 600)))
        let red = Theme.hex(0xDA483B)
        for p in markers {
            let holder = SCNNode()
            holder.simdPosition = SIMD3(Float(p.x), Float(p.y), Float(p.z))
            holder.simdOrientation = cameraNode.simdOrientation
            holder.addChildNode(flat(SCNPlane(width: 18 * unit, height: 18 * unit), .white, 20))
            holder.addChildNode(flat(SCNPlane(width: 13 * unit, height: 13 * unit), red, 21))
            markerRoot.addChildNode(holder)
        }
        if markers.count == 2 {
            let a = markers[0], b = markers[1], d = b - a
            guard d.length > 0.0005 else { return }
            let line = flat(SCNCylinder(radius: 1.2 * unit, height: CGFloat(d.length)), red, 19)
            let mid = (a + b) / 2, dir = d.normalized
            line.simdPosition = SIMD3(Float(mid.x), Float(mid.y), Float(mid.z))
            line.simdOrientation = simd_quatf(from: SIMD3(0, 1, 0), to: SIMD3(Float(dir.x), Float(dir.y), Float(dir.z)))
            markerRoot.addChildNode(line)
        }
    }

    /// World ray under a point of the view.
    func ray(at p: CGPoint) -> (origin: Vec3, direction: Vec3)? {
        guard let v = view else { return nil }
        let a = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 0))
        let b = v.unprojectPoint(SCNVector3(Float(p.x), Float(p.y), 1))
        let o = Vec3(Double(a.x), Double(a.y), Double(a.z))
        return (o, Vec3(Double(b.x), Double(b.y), Double(b.z)) - o)
    }
}

/// SceneKit view with the viewer's own gestures: one finger uses the current tool,
/// two fingers always move, pinch always zooms, tap places a measuring point.
struct ViewerCanvas: UIViewRepresentable {
    @ObservedObject var model: ViewerModel
    let onTap: (Vec3, Vec3) -> Void
    @Environment(\.colorScheme) private var scheme

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> SCNView {
        let v = SCNView()
        v.scene = model.scene
        v.pointOfView = model.cameraNode
        v.antialiasingMode = .multisampling2X
        let c = context.coordinator
        let one = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.drag(_:)))
        one.maximumNumberOfTouches = 1
        let two = UIPanGestureRecognizer(target: c, action: #selector(Coordinator.twoFinger(_:)))
        two.minimumNumberOfTouches = 2
        two.delegate = c
        let pinch = UIPinchGestureRecognizer(target: c, action: #selector(Coordinator.pinch(_:)))
        pinch.delegate = c
        let tap = UITapGestureRecognizer(target: c, action: #selector(Coordinator.tap(_:)))
        [one, two, pinch, tap].forEach(v.addGestureRecognizer)
        v.isAccessibilityElement = true
        v.accessibilityLabel = "3D scan"
        model.view = v
        return v
    }

    func updateUIView(_ v: SCNView, context: Context) {
        context.coordinator.onTap = onTap
        model.setDark(scheme == .dark)
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: ViewerModel
        var onTap: ((Vec3, Vec3) -> Void)?
        init(model: ViewerModel) { self.model = model }

        @objc func drag(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            if model.tool == .move { model.pan(dx: Double(t.x), dy: Double(t.y)) }
            else { model.rotate(dx: Double(t.x) * 0.006, dy: Double(t.y) * 0.006) }
        }

        @objc func twoFinger(_ g: UIPanGestureRecognizer) {
            let t = g.translation(in: g.view)
            g.setTranslation(.zero, in: g.view)
            model.pan(dx: Double(t.x), dy: Double(t.y))
        }

        @objc func pinch(_ g: UIPinchGestureRecognizer) {
            model.zoom(Double(g.scale))
            g.scale = 1
        }

        @objc func tap(_ g: UITapGestureRecognizer) {
            guard let r = model.ray(at: g.location(in: g.view)) else { return }
            onTap?(r.origin, r.direction)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            !(g is UITapGestureRecognizer) && !(other is UITapGestureRecognizer)
        }
    }
}
