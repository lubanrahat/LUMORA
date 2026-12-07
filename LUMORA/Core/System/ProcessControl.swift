//
//  ProcessControl.swift
//  LUMORA
//
//  Minimal process inspection and termination. LUMORA sends SIGTERM only after an
//  explicit confirmation and never targets PID 1 or itself.
//

import Foundation
import Darwin

enum ProcessControl {
    static func executablePath(for pid: pid_t) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else { return nil }
        return String(decodingCChars: buffer)
    }

    static func canTerminate(pid: pid_t) -> Bool {
        pid > 1 && pid != getpid()
    }

    static func terminate(pid: pid_t) -> Result<Void, Error> {
        guard canTerminate(pid: pid) else {
            return .failure(PlaybookError(message: "LUMORA does not terminate this process."))
        }
        if kill(pid, SIGTERM) == 0 {
            return .success(())
        }
        let code = errno
        let message: String
        switch code {
        case EPERM:
            message = "macOS did not allow LUMORA to quit this process. It may belong to another user or require administrator rights."
        case ESRCH:
            message = "The process already exited."
        default:
            message = String(cString: strerror(code))
        }
        return .failure(PlaybookError(message: message))
    }
}
