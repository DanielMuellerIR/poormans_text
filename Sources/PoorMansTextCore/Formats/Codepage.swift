import Foundation
#if canImport(CoreFoundation)
import CoreFoundation
#endif

extension String.Encoding {
    init?(codepage: UInt32) {
        #if os(Windows)
        guard let value = WindowsCodepage.encodings[codepage] else { return nil }
        self.init(rawValue: value)
        #else
        let encoding = CFStringConvertWindowsCodepageToEncoding(codepage)
        guard encoding != kCFStringEncodingInvalidId else { return nil }
        self.init(rawValue: CFStringConvertEncodingToNSStringEncoding(encoding))
        #endif
    }
}

#if os(Windows)
enum WindowsCodepage {
    // Foundation unter Windows exportiert das CoreFoundation-Modul nicht.
    // Zuordnung der Codepages zu den NSStringEncoding-Werten der macOS-Referenz.
    static let encodings: [UInt32: UInt] = [
        37: 0x80000c02, 437: 0x80000400, 737: 0x80000405, 775: 0x80000406,
        850: 0x80000410, 851: 0x80000411, 852: 0x80000412, 855: 0x80000413,
        857: 0x80000414, 860: 0x80000415, 861: 0x80000416, 862: 0x80000417,
        863: 0x80000418, 864: 0x80000419, 865: 0x8000041a, 866: 0x8000041b,
        869: 0x8000041c, 874: 0x8000041d, 932: 0x8, 936: 0x80000421,
        949: 0x80000422, 950: 0x80000423, 1200: 0xa, 1201: 0x90000100,
        1250: 0xf, 1251: 0xb, 1252: 0xc, 1253: 0xd,
        1254: 0xe, 1255: 0x80000505, 1256: 0x80000506, 1257: 0x80000507,
        1258: 0x80000508, 1361: 0x80000510, 10000: 0x1e, 10001: 0x80000001,
        10002: 0x80000002, 10003: 0x80000003, 10004: 0x80000004, 10005: 0x80000005,
        10006: 0x80000006, 10007: 0x80000007, 10008: 0x80000019, 10010: 0x80000026,
        10017: 0x80000098, 10021: 0x80000015, 10029: 0x8000001d, 10079: 0x80000025,
        10081: 0x80000023, 10082: 0x80000024,
        12000: String.Encoding.utf32LittleEndian.rawValue, 12001: String.Encoding.utf32BigEndian.rawValue,
        20127: 0x1, 20866: 0x80000a02,
        21866: 0x80000a08, 28591: 0x5, 28592: 0x9, 28593: 0x80000203,
        28594: 0x80000204, 28595: 0x80000205, 28596: 0x80000206, 28597: 0x80000207,
        28598: 0x80000208, 28599: 0x80000209, 28600: 0x8000020a, 28601: 0x8000020b,
        28602: 0x8000020c, 28603: 0x8000020d, 28604: 0x8000020e, 28605: 0x8000020f,
        28606: 0x80000210, 50221: 0x15, 50225: 0x80000840, 50227: 0x80000830,
        51932: 0x3, 51936: 0x80000930, 51949: 0x80000940, 51950: 0x80000931,
        52936: 0x80000a05, 54936: 0x80000632, 65000: 0x84000100, 65001: 0x4,
        65005: 0x8c000100, 65006: 0x98000100,
    ]

    static func iana(_ name: String) -> UInt32? {
        let key = name.lowercased().replacingOccurrences(of: "_", with: "-")
        for prefix in ["windows-", "cp", "ibm"] where key.hasPrefix(prefix) {
            return UInt32(key.dropFirst(prefix.count))
        }
        if key.hasPrefix("iso-8859-"), let index = UInt32(key.dropFirst(9)), (1...16).contains(index) {
            return 28590 + index
        }
        return [
            "utf-8": 65001, "utf8": 65001, "utf-16": 1200, "utf-16le": 1200,
            "utf-16be": 1201, "utf-32le": 12000, "utf-32be": 12001,
            "ascii": 20127, "us-ascii": 20127, "latin1": 28591,
            "latin2": 28592, "shift-jis": 932, "sjis": 932, "euc-jp": 51932,
            "iso-2022-jp": 50221, "csiso2022jp": 50221,
            "gbk": 936, "gb2312": 936, "gb18030": 54936, "big5": 950, "euc-kr": 51949,
            "koi8-r": 20866, "koi8-u": 21866, "macintosh": 10000,
        ][key]
    }
}
#endif
