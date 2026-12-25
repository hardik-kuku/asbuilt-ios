import Foundation

/// Finds the rooms that walls enclose.
///
/// Areas go into contracts, so a wrong one is worse than none: when a side is missing, no room is reported.
/// The outline runs along the scanned wall faces. An assumed wall thickness therefore does not change the area.
public enum RoomFinder {
    /// Wall ends rarely meet exactly. Larger gaps are not closed.
    static let largestGap = 0.35
    /// Smaller than this is a shaft or a drawing fault.
    static let smallestRoom = 0.5
    /// Walls that turn less than this against each other run on as one.
    private static let straight = sin(15 * Double.pi / 180)

    private struct Wall {
        let element: BoxElement
        let along: Vec3, normal: Vec3
        /// Ends of the centre line, as positions along it from the centre.
        var from: Double, to: Double
        let half: Double

        func point(_ t: Double) -> Vec3 {
            let p = element.center + along * t
            return Vec3(p.x, p.y, 0)
        }
    }

    private struct Edge {
        let a: Int, b: Int
        /// Nil: closes a small gap between two walls in line.
        let wall: Int?
    }

    /// Largest room first.
    public static func rooms(in elements: [BoxElement]) -> [RoomSpace] {
        var walls: [Wall] = elements.compactMap { (e: BoxElement) -> Wall? in
            let a = Vec3(e.xAxis.x, e.xAxis.y, 0)
            guard e.kind == .wall, e.isValid, !e.isLeftOut, a.length > 1e-6, e.length > 0.05 else { return nil }
            let along = a.normalized
            return Wall(element: e, along: along, normal: Vec3(-along.y, along.x, 0), from: -e.length / 2, to: e.length / 2, half: e.thickness / 2)
        }
        guard walls.count >= 3, walls.count <= 3000 else { return [] }
        let links = joinEnds(&walls)
        let graph = network(walls, links)
        var found: [RoomSpace] = []
        for loop in loops(graph.nodes, graph.edges) {
            if let room = room(loop, graph.nodes, walls, elements) { found.append(room) }
        }
        found.sort { $0.area > $1.area }
        for i in found.indices {
            // A lift shaft or a core inside a room is not cut out of it.
            let inside = found.indices.filter { $0 != i && found[$0].area < found[i].area && contains(found[i], found[$0].labelPoint) }
            if !inside.isEmpty {
                let area = inside.reduce(0.0) { $0 + found[$1].area }
                found[i].confidence = [found[i].confidence, String(format: "includes %.2f m² of closed areas inside it", area)].compactMap { $0 }.joined(separator: "; ")
            }
        }
        return found.enumerated().map { (k, r) -> RoomSpace in
            var out = r
            out.name = "Room \(k + 1)"
            return out
        }
    }

    private static func contains(_ r: RoomSpace, _ p: PlanPoint) -> Bool { PlanPolygon.contains(r.outline, p.x, p.y) }

    private static func crossing(_ a: Wall, _ b: Wall) -> (a: Double, b: Double)? {
        let c = a.along.x * b.along.y - a.along.y * b.along.x
        guard abs(c) >= straight else { return nil }
        let v = b.element.center - a.element.center
        return (a: (v.x * b.along.y - v.y * b.along.x) / c, b: (v.x * a.along.y - v.y * a.along.x) / c)
    }

    /// Moves every wall end to the nearest crossing with another wall. Returns pairs of ends in line that are close.
    private static func joinEnds(_ walls: inout [Wall]) -> [(Int, Bool, Int, Bool)] {
        let old = walls
        var links: [(Int, Bool, Int, Bool)] = []
        for i in old.indices {
            for atEnd in [false, true] {
                let t = atEnd ? old[i].to : old[i].from
                var best: Double?, least = Double.infinity
                for j in old.indices where j != i {
                    guard let c = crossing(old[i], old[j]) else { continue }
                    let reach = largestGap + old[j].half, slack = largestGap + old[i].half
                    let gap = abs(c.a - t)
                    if gap <= reach, gap < least, c.b >= old[j].from - slack, c.b <= old[j].to + slack {
                        least = gap
                        best = c.a
                    }
                }
                if let best {
                    if atEnd { walls[i].to = best } else { walls[i].from = best }
                    continue
                }
                let p = old[i].point(t)
                for j in old.indices where j != i && crossing(old[i], old[j]) == nil {
                    for otherEnd in [false, true] {
                        let q = old[j].point(otherEnd ? old[j].to : old[j].from)
                        if (p - q).length <= largestGap { links.append((i, atEnd, j, otherEnd)) }
                    }
                }
            }
        }
        return links
    }

    /// Splits the walls where they meet. Places closer than 5 cm are one node.
    private static func network(_ walls: [Wall], _ links: [(Int, Bool, Int, Bool)]) -> (nodes: [Vec3], edges: [Edge]) {
        var nodes: [Vec3] = []
        func node(_ p: Vec3) -> Int {
            if let k = nodes.firstIndex(where: { ($0 - p).length < 0.05 }) { return k }
            nodes.append(p)
            return nodes.count - 1
        }
        var cuts = walls.map { [$0.from, $0.to] }
        for i in walls.indices {
            for j in walls.indices where j > i {
                guard let c = crossing(walls[i], walls[j]) else { continue }
                let slack = 1e-6
                guard c.a >= walls[i].from - slack, c.a <= walls[i].to + slack, c.b >= walls[j].from - slack, c.b <= walls[j].to + slack else { continue }
                cuts[i].append(c.a)
                cuts[j].append(c.b)
            }
        }
        var edges: [Edge] = [], known = Set<[Int]>()
        func add(_ a: Int, _ b: Int, _ wall: Int?) {
            if a != b, known.insert([min(a, b), max(a, b)]).inserted { edges.append(Edge(a: a, b: b, wall: wall)) }
        }
        for i in walls.indices {
            let at = cuts[i].sorted().map { node(walls[i].point($0)) }
            for k in 1..<at.count { add(at[k - 1], at[k], i) }
        }
        for (i, e, j, f) in links { add(node(walls[i].point(e ? walls[i].to : walls[i].from)), node(walls[j].point(f ? walls[j].to : walls[j].from)), nil) }
        return (nodes, edges)
    }

    /// Smallest closed ways through the network, counter-clockwise, as edges with their direction.
    private static func loops(_ nodes: [Vec3], _ all: [Edge]) -> [[(edge: Edge, forward: Bool)]] {
        // Walls that end in the open cannot close a room.
        var edges = all
        while true {
            var degree = [Int](repeating: 0, count: nodes.count)
            for e in edges { degree[e.a] += 1; degree[e.b] += 1 }
            let kept = edges.filter { degree[$0.a] > 1 && degree[$0.b] > 1 }
            if kept.count == edges.count { break }
            edges = kept
        }
        // Half edges 2k (a to b) and 2k + 1 (b to a), sorted around each node by direction.
        func start(_ h: Int) -> Int { h % 2 == 0 ? edges[h / 2].a : edges[h / 2].b }
        func angle(_ h: Int) -> Double {
            let v = nodes[start(h ^ 1)] - nodes[start(h)]
            return atan2(v.y, v.x)
        }
        var around = [[Int]](repeating: [], count: nodes.count)
        for h in 0..<(2 * edges.count) { around[start(h)].append(h) }
        for n in around.indices { around[n].sort { angle($0) < angle($1) } }
        var used = [Bool](repeating: false, count: 2 * edges.count)
        var out: [[(edge: Edge, forward: Bool)]] = []
        for first in used.indices where !used[first] {
            var way: [Int] = [], h = first
            while !used[h] {
                used[h] = true
                way.append(h)
                // At the next node take the direction just clockwise of the way back: that keeps the room on the left.
                let back = h ^ 1, list = around[start(back)]
                guard let k = list.firstIndex(of: back) else { break }
                h = list[(k + list.count - 1) % list.count]
            }
            let corners = way.map { PlanPoint(nodes[start($0)].x, nodes[start($0)].y) }
            if PlanPolygon.signedArea(corners) >= smallestRoom { out.append(way.map { (edge: edges[$0 / 2], forward: $0 % 2 == 0) }) }
        }
        return out
    }

    private static func room(_ loop: [(edge: Edge, forward: Bool)], _ nodes: [Vec3], _ walls: [Wall], _ elements: [BoxElement]) -> RoomSpace? {
        /// One wall face along the room: a point on it, its direction, and the nodes where it begins and ends.
        struct Face { var wall: Int; var point: Vec3; var along: Vec3; var from: Vec3; var to: Vec3; var isGuess: Bool; var isSeen: Bool }
        var faces: [Face] = []
        for step in loop {
            guard let w = step.edge.wall else { continue }
            let from = nodes[step.forward ? step.edge.a : step.edge.b], to = nodes[step.forward ? step.edge.b : step.edge.a]
            let wall = walls[w]
            let along = (to - from).dot(wall.along) >= 0 ? wall.along : -wall.along
            let inward = Vec3(-along.y, along.x, 0) // the room is on the left
            if let last = faces.last, last.wall == w, last.along.dot(along) > 0 {
                faces[faces.count - 1].to = to
                continue
            }
            let side = PlanTools.scannedSide(of: wall.element, among: elements)
            let isSeen = inward.dot(wall.normal) * side > 0
            let p = Vec3(wall.element.center.x, wall.element.center.y, 0) + inward * wall.half
            faces.append(Face(wall: w, point: p, along: along, from: from, to: to,
                              isGuess: !isSeen && wall.element.isThicknessAssumed, isSeen: isSeen))
        }
        if faces.count > 1, let first = faces.first, let last = faces.last, first.wall == last.wall, first.along.dot(last.along) > 0 {
            faces[0].from = last.from
            faces.removeLast()
        }
        guard faces.count >= 3 else { return nil }
        // Every face was scanned from the other side: the closed core of a building, seen from outside only.
        let lengths = faces.map { ($0.to - $0.from).length }
        let whole = lengths.reduce(0, +), seen = zip(faces, lengths).filter { $0.0.isSeen || !$0.0.isGuess }.reduce(0.0) { $0 + $1.1 }
        guard seen >= 0.5 * whole else { return nil }

        var outline: [PlanPoint] = []
        for (k, f) in faces.enumerated() {
            let g = faces[(k + 1) % faces.count]
            let c = f.along.x * g.along.y - f.along.y * g.along.x
            if abs(c) >= straight {
                let v = g.point - f.point
                let p = f.point + f.along * ((v.x * g.along.y - v.y * g.along.x) / c)
                outline.append(PlanPoint(p.x, p.y))
            } else {
                // In line, or back along the other side of a wall: a step from one face to the next.
                for (face, node) in [(f, f.to), (g, g.from)] {
                    let p = face.point + face.along * (node - face.point).dot(face.along)
                    outline.append(PlanPoint(p.x, p.y))
                }
            }
        }
        guard PlanPolygon.signedArea(outline) >= smallestRoom else { return nil }
        let members = Set(faces.map(\.wall)).map { walls[$0].element }
        let floor = members.map(\.bottom).min() ?? 0
        let tops = members.map(\.top)
        var notes: [String] = []
        var ceiling: Double?
        if let low = tops.min(), let high = tops.max(), high - low <= 0.05 {
            ceiling = (low + high) / 2
            notes.append("ceiling height from the walls")
        } else {
            notes.append("walls end at different heights, so no ceiling height is given")
        }
        if faces.contains(where: \.isGuess) { notes.append("one side of a wall was not scanned; its thickness is assumed") }
        var room = RoomSpace(name: "Room", outline: outline, floor: floor, ceiling: ceiling, confidence: notes.joined(separator: "; "))
        // The same place gives the same ID in the next export.
        let place = room.labelPoint
        let anchor = BoxElement(kind: .slab, name: "room", center: Vec3((place.x * 2).rounded() / 2, (place.y * 2).rounded() / 2, 0), xAxis: Vec3(1, 0, 0),
                                length: 1, height: 1, thickness: 1)
        room.id = BoxElement.withIDs([anchor])[0].id
        return room
    }
}
