import Foundation

/// Unpacks "deflate" data (RFC 1951), the usual method of ZIP files, piece by piece:
/// it needs the same memory for a file of any size.
struct Inflater {
    /// The data is damaged or ends too early.
    struct DataError: Error {}

    /// Puts the next packed bytes into the buffer and returns how many there were, 0 at the end.
    typealias Source = (UnsafeMutableRawBufferPointer) throws -> Int
    /// Takes the next piece of unpacked data.
    typealias Sink = (UnsafeRawBufferPointer) throws -> Void

    private static let pieceSize = 256 << 10

    /// Deflate64 differs in three things only: it refers back 64 KB instead of 32, has two more codes for
    /// these distances, and its last length code stands for copies of up to 64 KB.
    private let is64: Bool
    /// Later data can refer back this far.
    private let window: Int

    private let source: Source
    private let sink: Sink
    private let input: UnsafeMutableRawBufferPointer
    private let output: UnsafeMutableRawBufferPointer

    /// The part of `input` that was not read yet.
    private var next = 0
    private var end = 0
    /// The next bits of the data, the first one lowest, and how many of them are valid.
    private var bits: UInt64 = 0
    private var bitCount = 0
    /// Used part of `output`; what is before `delivered` went to `sink`.
    private var filled = 0
    private var delivered = 0

    private var literals = CodeTable()
    private var distances = CodeTable()

    static func run(is64: Bool = false, from source: @escaping Source, to sink: @escaping Sink) throws {
        var inflater = Inflater(is64, source, sink)
        defer {
            inflater.input.deallocate()
            inflater.output.deallocate()
        }
        try inflater.unpack()
    }

    private init(_ is64: Bool, _ source: @escaping Source, _ sink: @escaping Sink) {
        self.is64 = is64
        self.source = source
        self.sink = sink
        window = is64 ? 64 << 10 : 32 << 10
        input = .allocate(byteCount: Inflater.pieceSize, alignment: 16)
        output = .allocate(byteCount: window + Inflater.pieceSize, alignment: 16)
    }

    private mutating func unpack() throws {
        var isLast = false
        while !isLast {
            try refill()
            isLast = try take(1) == 1
            switch try take(2) {
            case 0:
                try copyStored()
            case 1:
                try unpackCodes(CodeTable.fixedLiterals, CodeTable.fixedDistances)
            case 2:
                try readTables()
                try unpackCodes(literals, distances)
            default:
                throw DataError()
            }
        }
        try deliver()
    }

    // MARK: Bits

    /// Loads 56 to 63 bits, or all that are left.
    @inline(__always)
    private mutating func refill() throws {
        if end - next >= 8 {
            // Bits above `bitCount` are loaded a second time later. They are the same then, so "or" does no harm.
            let word = UInt64(littleEndian: input.loadUnaligned(fromByteOffset: next, as: UInt64.self))
            bits |= word &<< UInt64(bitCount)
            next += (63 - bitCount) >> 3
            bitCount |= 56
        } else {
            try refillByByte()
        }
    }

    @inline(never)
    private mutating func refillByByte() throws {
        while bitCount < 56 {
            if next == end, try !readInput() { return }
            bits |= UInt64(input[next]) &<< UInt64(bitCount)
            next += 1
            bitCount += 8
        }
    }

    /// False at the end of the packed data.
    private mutating func readInput() throws -> Bool {
        next = 0
        end = 0
        end = try min(source(input), input.count)
        return end > 0
    }

    /// The next bits as a number, at most 16 of them.
    @inline(__always)
    private mutating func take(_ count: Int) throws -> Int {
        guard count <= bitCount else { throw DataError() }
        let value = Int(truncatingIfNeeded: bits) & ((1 &<< count) - 1)
        bits = bits &>> UInt64(count)
        bitCount -= count
        return value
    }

    @inline(__always)
    private mutating func symbol(_ table: CodeTable) throws -> Int {
        let code = table.find(bits)
        guard code.length > 0, code.length <= bitCount else { throw DataError() }
        bits = bits &>> UInt64(code.length)
        bitCount -= code.length
        return code.symbol
    }

    // MARK: Blocks

    /// A block that was not packed.
    private mutating func copyStored() throws {
        _ = try take(bitCount & 7) // it starts at a whole byte
        try refill()
        let size = try take(16)
        guard try take(16) == size ^ 0xFFFF else { throw DataError() }
        var left = size
        while left > 0, bitCount > 0 {
            try append(UInt8(truncatingIfNeeded: take(8)))
            left -= 1
        }
        guard left > 0 else { return }
        bits = 0 // what was loaded beyond `bitCount` is copied from `input` now
        while left > 0 {
            if next == end, try !readInput() { throw DataError() }
            if filled == output.count { try deliver() }
            let count = min(left, end - next, output.count - filled)
            let from = UnsafeRawBufferPointer(rebasing: input[next..<(next + count)])
            UnsafeMutableRawBufferPointer(rebasing: output[filled...]).copyMemory(from: from)
            next += count
            filled += count
            left -= count
        }
    }

    /// Reads the code lengths of a block, which are packed themselves.
    private mutating func readTables() throws {
        let literalCount = try take(5) + 257, distanceCount = try take(5) + 1, lengthCount = try take(4) + 4
        guard literalCount <= 286, distanceCount <= (is64 ? 32 : 30) else { throw DataError() }
        var lengths = [UInt8](repeating: 0, count: 19)
        for k in [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15].prefix(lengthCount) {
            try refill()
            lengths[k] = try UInt8(truncatingIfNeeded: take(3))
        }
        var lengthCodes = CodeTable()
        guard lengthCodes.set(lengths[...]) else { throw DataError() }

        lengths = [UInt8](repeating: 0, count: literalCount + distanceCount)
        var k = 0
        while k < lengths.count {
            try refill()
            let length = try symbol(lengthCodes)
            if length < 16 {
                lengths[k] = UInt8(truncatingIfNeeded: length)
                k += 1
                continue
            }
            var count = 0
            var repeated: UInt8 = 0
            if length == 16 {
                guard k > 0 else { throw DataError() }
                repeated = lengths[k - 1]
                count = 3 + (try take(2))
            } else {
                count = length == 17 ? 3 + (try take(3)) : 11 + (try take(7))
            }
            guard count <= lengths.count - k else { throw DataError() }
            for _ in 0..<count {
                lengths[k] = repeated
                k += 1
            }
        }
        guard lengths[256] > 0, literals.set(lengths[..<literalCount]), distances.set(lengths[literalCount...]) else {
            throw DataError()
        }
    }

    /// Single bytes, and copies of earlier data given by length and distance, until the end of the block.
    private mutating func unpackCodes(_ literals: CodeTable, _ distances: CodeTable) throws {
        while true {
            if bitCount < 32 { try refill() } // enough for a code and the bits that belong to it
            let code = try symbol(literals)
            if code < 256 {
                try append(UInt8(truncatingIfNeeded: code))
                continue
            }
            if code == 256 { return }

            var length = code - 254 // 257 stands for three bytes
            if code == 285 {
                length = is64 ? 3 + (try take(16)) : 258
            } else if code > 264 {
                guard code < 285 else { throw DataError() }
                let extra = (code - 261) >> 2
                length = 3 + ((4 + ((code - 257) & 3)) << extra) + (try take(extra))
            }

            if bitCount < 32 { try refill() }
            var distance = try symbol(distances) + 1
            if distance > 4 {
                guard distance <= (is64 ? 32 : 30) else { throw DataError() }
                let extra = (distance - 3) >> 1
                distance = 1 + ((2 + ((distance - 1) & 1)) << extra) + (try take(extra))
            }
            try copy(length, from: distance)
        }
    }

    // MARK: Output

    @inline(__always)
    private mutating func append(_ byte: UInt8) throws {
        if filled == output.count { try deliver() }
        output[filled] = byte
        filled += 1
    }

    @inline(__always)
    private mutating func copy(_ length: Int, from distance: Int) throws {
        guard distance <= filled else { throw DataError() }
        var left = length
        while left > 0 {
            if filled == output.count { try deliver() }
            let count = min(left, output.count - filled)
            // Byte by byte: with a short distance the copy repeats what it has just written.
            for i in filled..<(filled + count) { output[i] = output[i - distance] }
            filled += count
            left -= count
        }
    }

    /// Hands over what is new, and keeps the end of it because later data may refer back to it.
    private mutating func deliver() throws {
        if filled > delivered { try sink(UnsafeRawBufferPointer(rebasing: output[delivered..<filled])) }
        let kept = min(filled, window)
        output.copyMemory(from: UnsafeRawBufferPointer(rebasing: output[(filled - kept)..<filled]))
        filled = kept
        delivered = kept
    }
}

/// Codes of different lengths (Huffman codes), and the symbol that each stands for.
private struct CodeTable {
    private static let quickBits = 10
    /// For each pattern of the next 10 bits: 16 * symbol + length of the code, or 0 when the code is longer.
    private var quick = [UInt16](repeating: 0, count: 1 << quickBits)
    /// How many codes there are of each length, and their symbols in the order of the codes.
    private var counts = [Int](repeating: 0, count: 16)
    private var symbols: [UInt16] = []

    /// The tables of blocks that bring none of their own.
    static let fixedLiterals: CodeTable = {
        var table = CodeTable()
        var lengths = [UInt8](repeating: 8, count: 288)
        for i in 144..<256 { lengths[i] = 9 }
        for i in 256..<280 { lengths[i] = 7 }
        _ = table.set(lengths[...])
        return table
    }()
    static let fixedDistances: CodeTable = {
        var table = CodeTable()
        _ = table.set([UInt8](repeating: 5, count: 32)[...])
        return table
    }()

    /// `lengths`: length of the code of each symbol, 0 for a symbol that does not occur. False when they do not fit together.
    mutating func set(_ lengths: ArraySlice<UInt8>) -> Bool {
        for i in 0..<16 { counts[i] = 0 }
        for length in lengths { counts[Int(length & 15)] += 1 }
        let used = lengths.count - counts[0]
        counts[0] = 0

        var free = 1
        for length in 1...15 {
            free = 2 * free - counts[length]
            if free < 0 { return false }
        }
        // Unused codes are allowed only where a block has no more than one distance.
        guard free == 0 || used == 0 || (used == 1 && counts[1] == 1) else { return false }

        var nextCode = [Int](repeating: 0, count: 16)
        var place = [Int](repeating: 0, count: 16)
        for length in 1...15 {
            nextCode[length] = (nextCode[length - 1] + counts[length - 1]) << 1
            place[length] = place[length - 1] + counts[length - 1]
        }
        for i in 0..<quick.count { quick[i] = 0 }
        symbols = [UInt16](repeating: 0, count: used)
        for (symbol, l) in lengths.enumerated() where l > 0 {
            let length = Int(l & 15)
            symbols[place[length]] = UInt16(truncatingIfNeeded: symbol)
            place[length] += 1
            let code = nextCode[length]
            nextCode[length] += 1
            guard length <= CodeTable.quickBits else { continue }
            var pattern = 0 // the first bit of a code is its highest, but the lowest in the data
            for bit in 0..<length where (code >> bit) & 1 == 1 { pattern |= 1 << (length - 1 - bit) }
            while pattern < quick.count {
                quick[pattern] = UInt16(truncatingIfNeeded: (symbol << 4) | length)
                pattern += 1 << length
            }
        }
        return true
    }

    /// The code at the start of `bits`. Length 0 when there is no such code.
    @inline(__always)
    func find(_ bits: UInt64) -> (symbol: Int, length: Int) {
        let entry = Int(quick[Int(truncatingIfNeeded: bits) & ((1 << CodeTable.quickBits) - 1)])
        return entry > 0 ? (entry >> 4, entry & 15) : findLong(bits)
    }

    @inline(never)
    private func findLong(_ bits: UInt64) -> (symbol: Int, length: Int) {
        var code = 0, first = 0, index = 0
        for length in 1...15 {
            code |= Int(truncatingIfNeeded: bits &>> UInt64(length - 1)) & 1
            let count = counts[length]
            if code - first < count { return (Int(symbols[index + code - first]), length) }
            index += count
            first = (first + count) << 1
            code <<= 1
        }
        return (0, 0)
    }
}
