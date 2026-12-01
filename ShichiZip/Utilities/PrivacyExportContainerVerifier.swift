import Foundation

/// Reads serialized container fields independently of the bridge's entry listing.
/// It validates newly written files; it never rewrites an archive in place.
enum PrivacyExportContainerVerifier {
    private final class Reader {
        let handle: FileHandle
        let size: UInt64

        init(_ url: URL) throws {
            handle = try FileHandle(forReadingFrom: url)
            size = try handle.seekToEnd()
        }

        deinit { try? handle.close() }

        func bytes(_ offset: UInt64, _ count: Int) throws -> Data {
            guard count >= 0, offset <= size, UInt64(count) <= size - offset else {
                throw PrivacyExportError("verification")
            }
            if count == 0 { return Data() }
            try handle.seek(toOffset: offset)
            guard let data = try handle.read(upToCount: count), data.count == count else {
                throw PrivacyExportError("verification")
            }
            return data
        }
    }

    private static func integer(_ data: Data, _ offset: Int, _ length: Int) throws -> UInt64 {
        guard offset >= 0, length <= 8, offset <= data.count, length <= data.count - offset else {
            throw PrivacyExportError("verification")
        }
        return (0..<length).reduce(0) { $0 | UInt64(data[offset + $1]) << ($1 * 8) }
    }

    private static func extras(_ data: Data) throws -> [UInt64: Data] {
        var fields: [UInt64: Data] = [:]
        var offset = 0
        while offset < data.count {
            let tag = (try integer(data, offset, 2))
            let length = Int((try integer(data, offset + 2, 2)))
            offset += 4
            guard length <= data.count - offset, fields[tag] == nil,
                [UInt64(1), 0x9901].contains(tag)
            else {
                throw PrivacyExportError("verification", "ZIP extra field \(tag)")
            }
            let value = Data(data[offset..<(offset + length)])
            if tag == 0x9901 {
                guard length == 7, value[2] == 0x41, value[3] == 0x45 else {
                    throw PrivacyExportError("verification", "ZIP AES field")
                }
            }
            fields[tag] = value
            offset += length
        }
        return fields
    }

    static func verifyZIP(
        _ url: URL, entries: [String: PrivacyExportWorkspace.Entry],
        timestamp: Date, checkCancellation: () throws -> Void = {}
    ) throws {
        let reader = try Reader(url)
        guard reader.size >= 22 else { throw PrivacyExportError("verification") }
        // Our writer must produce no archive comment or trailing data.
        let end = try reader.bytes(reader.size - 22, 22)
        guard (try integer(end, 0, 4)) == 0x0605_4B50,
            (try integer(end, 4, 2)) == 0, (try integer(end, 6, 2)) == 0,
            (try integer(end, 8, 2)) == (try integer(end, 10, 2)), (try integer(end, 20, 2)) == 0
        else {
            throw PrivacyExportError("verification", "ZIP end record")
        }
        var count = (try integer(end, 10, 2))
        var centralSize = (try integer(end, 12, 4))
        var centralOffset = (try integer(end, 16, 4))
        var centralEnd = reader.size - 22
        if count == 0xFFFF || centralSize == 0xFFFF_FFFF || centralOffset == 0xFFFF_FFFF {
            guard reader.size >= 98 else { throw PrivacyExportError("verification") }
            let locator = try reader.bytes(reader.size - 42, 20)
            guard (try integer(locator, 0, 4)) == 0x0706_4B50,
                (try integer(locator, 4, 4)) == 0, (try integer(locator, 16, 4)) == 1
            else {
                throw PrivacyExportError("verification", "ZIP64 locator")
            }
            let position = (try integer(locator, 8, 8))
            let record = try reader.bytes(position, 56)
            guard (try integer(record, 0, 4)) == 0x0606_4B50,
                (try integer(record, 4, 8)) == 44,
                (try integer(record, 16, 4)) == 0, (try integer(record, 20, 4)) == 0,
                (try integer(record, 24, 8)) == (try integer(record, 32, 8)), position == reader.size - 98
            else {
                throw PrivacyExportError("verification", "ZIP64 end record")
            }
            count = (try integer(record, 32, 8))
            centralSize = (try integer(record, 40, 8))
            centralOffset = (try integer(record, 48, 8))
            centralEnd = position
        }
        guard count == entries.count, centralOffset <= centralEnd,
            centralSize == centralEnd - centralOffset
        else { throw PrivacyExportError("verification", "ZIP directory") }
        let components = Calendar(identifier: .gregorian).dateComponents(in: .current, from: timestamp)
        guard let year = components.year, (1980...2107).contains(year) else { throw PrivacyExportError("metadata") }
        let date = UInt64((year - 1980) << 9 | components.month! << 5 | components.day!)
        let time = UInt64(components.hour! << 11 | components.minute! << 5 | components.second! / 2)
        var offset = centralOffset
        var seen = Set<String>()
        var localRanges: [Range<UInt64>] = []
        for _ in 0..<count {
            try checkCancellation()
            let record = try reader.bytes(offset, 46)
            guard (try integer(record, 0, 4)) == 0x0201_4B50,
                (try integer(record, 12, 2)) == time, (try integer(record, 14, 2)) == date,
                (try integer(record, 32, 2)) == 0, (try integer(record, 34, 2)) == 0
            else {
                throw PrivacyExportError("verification", "ZIP entry metadata")
            }
            let nameSize = Int((try integer(record, 28, 2)))
            let extraSize = Int((try integer(record, 30, 2)))
            let nameData = try reader.bytes(offset + 46, nameSize)
            guard let rawName = String(data: nameData, encoding: .utf8) else {
                throw PrivacyExportError("verification")
            }
            let name = rawName.hasSuffix("/") ? String(rawName.dropLast()) : rawName
            guard let entry = entries[name], seen.insert(name).inserted,
                rawName.hasSuffix("/") == (entry.kind == .directory)
            else {
                throw PrivacyExportError("verification", name)
            }
            let flags = (try integer(record, 8, 2))
            // Non-ASCII names must have the UTF-8 flag; no legacy name extras.
            guard nameData.allSatisfy({ $0 < 0x80 }) || flags & 0x800 != 0 else {
                throw PrivacyExportError("verification", name)
            }
            let fields = try extras(reader.bytes(offset + 46 + UInt64(nameSize), extraSize))
            var packed = (try integer(record, 20, 4))
            let unpacked = (try integer(record, 24, 4))
            var localOffset = (try integer(record, 42, 4))
            var cursor = 0
            if unpacked == 0xFFFF_FFFF || packed == 0xFFFF_FFFF || localOffset == 0xFFFF_FFFF {
                guard let zip64 = fields[1] else { throw PrivacyExportError("verification") }
                if unpacked == 0xFFFF_FFFF {
                    _ = (try integer(zip64, cursor, 8))
                    cursor += 8
                }
                if packed == 0xFFFF_FFFF {
                    packed = (try integer(zip64, cursor, 8))
                    cursor += 8
                }
                if localOffset == 0xFFFF_FFFF { localOffset = (try integer(zip64, cursor, 8)) }
            }
            let storedMode = (try integer(record, 38, 4)) >> 16
            let type: UInt64 = entry.kind == .directory ? 0o40000 : entry.kind == .symbolicLink ? 0o120000 : 0o100000
            guard storedMode == type | UInt64(entry.mode) else {
                throw PrivacyExportError("verification", "ZIP mode: " + name)
            }
            let local = try reader.bytes(localOffset, 30)
            guard (try integer(local, 0, 4)) == 0x0403_4B50,
                (try integer(local, 6, 2)) == flags,
                (try integer(local, 8, 2)) == (try integer(record, 10, 2)),
                (try integer(local, 10, 2)) == time, (try integer(local, 12, 2)) == date,
                (try integer(local, 26, 2)) == nameSize
            else { throw PrivacyExportError("verification", "ZIP local header") }
            let localExtraSize = Int((try integer(local, 28, 2)))
            guard try reader.bytes(localOffset + 30, nameSize) == nameData else {
                throw PrivacyExportError("verification")
            }
            _ = try extras(reader.bytes(localOffset + 30 + UInt64(nameSize), localExtraSize))
            let dataOffset = localOffset + 30 + UInt64(nameSize + localExtraSize)
            guard dataOffset <= centralOffset, packed <= centralOffset - dataOffset else {
                throw PrivacyExportError("verification")
            }
            localRanges.append(localOffset..<(dataOffset + packed))
            offset += UInt64(46 + nameSize + extraSize)
            guard offset <= centralEnd else { throw PrivacyExportError("verification") }
        }
        guard offset == centralEnd else { throw PrivacyExportError("verification") }
        let sorted = localRanges.sorted { $0.lowerBound < $1.lowerBound }
        guard sorted.first?.lowerBound == 0 else { throw PrivacyExportError("verification") }
        if sorted.count > 1 {
            for index in 1..<sorted.count where sorted[index].lowerBound < sorted[index - 1].upperBound {
                throw PrivacyExportError("verification", "overlapping ZIP entries")
            }
        }
    }

    static func verifyTAR(_ url: URL, timestamp: Date, checkCancellation: () throws -> Void = {}) throws {
        let reader = try Reader(url)
        var offset: UInt64 = 0
        func string(_ data: Data, _ start: Int, _ count: Int) -> String {
            String(decoding: data[start..<(start + count)].prefix { $0 != 0 }, as: UTF8.self)
        }
        func number(_ data: Data, _ start: Int, _ count: Int) throws -> UInt64 {
            let value = string(data, start, count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard let result = UInt64(value.isEmpty ? "0" : value, radix: 8) else {
                throw PrivacyExportError("verification", "TAR number")
            }
            return result
        }
        while offset < reader.size {
            try checkCancellation()
            let header = try reader.bytes(offset, 512)
            if header.allSatisfy({ $0 == 0 }) {
                while offset < reader.size {
                    guard try reader.bytes(offset, Int(min(65536, reader.size - offset))).allSatisfy({ $0 == 0 }) else {
                        throw PrivacyExportError("verification")
                    }
                    offset += min(65536, reader.size - offset)
                }
                return
            }
            guard (try number(header, 108, 8)) == 0, (try number(header, 116, 8)) == 0,
                string(header, 265, 32).isEmpty, string(header, 297, 32).isEmpty
            else {
                throw PrivacyExportError("verification", "TAR owner")
            }
            let type = header[156]
            guard [UInt8(0), 48, 50, 53, 76, 75].contains(type) else {
                // PAX/global records can carry arbitrary metadata. Use the GNU
                // writer rather than silently accepting unreviewed extension keys.
                throw PrivacyExportError("verification", "TAR extension")
            }
            if type != 76, type != 75 {
                guard (try number(header, 136, 12)) == UInt64(timestamp.timeIntervalSince1970) else {
                    throw PrivacyExportError("verification", "TAR time")
                }
                let mode = (try number(header, 100, 8))
                guard mode == 0o644 || mode == 0o755 || (type == 50 && mode == 0o777) else {
                    throw PrivacyExportError("verification", "TAR mode")
                }
            }
            let size = (try number(header, 124, 12))
            guard size <= reader.size - offset - 512 else { throw PrivacyExportError("verification") }
            offset += 512 + ((size + 511) / 512) * 512
        }
        throw PrivacyExportError("verification", "TAR terminator")
    }
}
