//
//  CString.swift
//  LUMORA
//
//  Small helpers for turning NUL-terminated C buffers into Swift strings.
//  `String(cString: [CChar])` is deprecated in the current SDK, so these
//  decode explicitly and stop at the first NUL byte.
//

extension String {
    init(decodingCChars buffer: [CChar]) {
        var bytes = buffer.map { UInt8(bitPattern: $0) }
        if let terminator = bytes.firstIndex(of: 0) {
            bytes.removeSubrange(terminator...)
        }
        self = String(decoding: bytes, as: UTF8.self)
    }
}
