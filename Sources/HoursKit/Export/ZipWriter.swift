import Foundation

/// A minimal ZIP writer, stored (uncompressed) entries only.
///
/// An .xlsx is a ZIP of XML parts. Rather than take a dependency or shell out
/// to /usr/bin/zip, the container is written here — it is small, and stored
/// mode means no deflate implementation is needed. Excel, Numbers and Sheets
/// all open stored-mode archives.
enum ZipWriter {

    struct Entry {
        let path: String
        let data: Data
    }

    static func archive(entries: [Entry], modified: Date = Date()) -> Data {
        var output = Data()
        var directory = Data()
        let (dosTime, dosDate) = dosTimestamp(modified)

        for entry in entries {
            let nameBytes = Array(entry.path.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            let offset = UInt32(output.count)

            // Local file header
            output.append(le32(0x0403_4b50))
            output.append(le16(20))            // version needed
            output.append(le16(0))             // flags
            output.append(le16(0))             // method: stored
            output.append(le16(dosTime))
            output.append(le16(dosDate))
            output.append(le32(crc))
            output.append(le32(size))          // compressed size
            output.append(le32(size))          // uncompressed size
            output.append(le16(UInt16(nameBytes.count)))
            output.append(le16(0))             // extra length
            output.append(contentsOf: nameBytes)
            output.append(entry.data)

            // Central directory header
            directory.append(le32(0x0201_4b50))
            directory.append(le16(20))         // version made by
            directory.append(le16(20))         // version needed
            directory.append(le16(0))
            directory.append(le16(0))
            directory.append(le16(dosTime))
            directory.append(le16(dosDate))
            directory.append(le32(crc))
            directory.append(le32(size))
            directory.append(le32(size))
            directory.append(le16(UInt16(nameBytes.count)))
            directory.append(le16(0))          // extra
            directory.append(le16(0))          // comment
            directory.append(le16(0))          // disk number start
            directory.append(le16(0))          // internal attributes
            directory.append(le32(0))          // external attributes
            directory.append(le32(offset))
            directory.append(contentsOf: nameBytes)
        }

        let directoryOffset = UInt32(output.count)
        let directorySize = UInt32(directory.count)
        output.append(directory)

        // End of central directory
        output.append(le32(0x0605_4b50))
        output.append(le16(0))                 // this disk
        output.append(le16(0))                 // disk with directory
        output.append(le16(UInt16(entries.count)))
        output.append(le16(UInt16(entries.count)))
        output.append(le32(directorySize))
        output.append(le32(directoryOffset))
        output.append(le16(0))                 // comment length

        return output
    }

    // MARK: Byte helpers

    private static func le16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xff), UInt8((value >> 8) & 0xff)])
    }

    private static func le32(_ value: UInt32) -> Data {
        Data([
            UInt8(value & 0xff),
            UInt8((value >> 8) & 0xff),
            UInt8((value >> 16) & 0xff),
            UInt8((value >> 24) & 0xff)
        ])
    }

    private static func dosTimestamp(_ date: Date) -> (time: UInt16, date: UInt16) {
        let c = Calendar(identifier: .gregorian)
            .dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let year = max(1980, c.year ?? 1980)
        let time = UInt16((c.hour ?? 0) << 11 | (c.minute ?? 0) << 5 | ((c.second ?? 0) / 2))
        let day = UInt16((year - 1980) << 9 | (c.month ?? 1) << 5 | (c.day ?? 1))
        return (time, day)
    }

    // MARK: CRC32

    private static let crcTable: [UInt32] = {
        (0..<256).map { i -> UInt32 in
            var c = UInt32(i)
            for _ in 0..<8 {
                c = (c & 1) == 1 ? (0xEDB8_8320 ^ (c >> 1)) : (c >> 1)
            }
            return c
        }
    }()

    private static func crc32(_ data: Data) -> UInt32 {
        var c: UInt32 = 0xFFFF_FFFF
        for byte in data {
            c = crcTable[Int((c ^ UInt32(byte)) & 0xff)] ^ (c >> 8)
        }
        return c ^ 0xFFFF_FFFF
    }
}
