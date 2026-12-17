import Foundation

enum NFCPatchInfoReader {
    static let maxAttempts = 5

    static func read(
        send: (_ round: Int, _ attempt: Int) async throws -> Data
    ) async throws -> Libre3NFCPatchInfo {
        var round = 1
        while true {
            let raw = try await sendUntilNotFiller(round: round, send: send)
            if let patchInfo = try? Libre3NFCPatchInfo(raw: raw) {
                return patchInfo
            }
            if round == maxAttempts {
                return try Libre3NFCPatchInfo(raw: raw)
            }
            round += 1
        }
    }

    static func isFillerReply(_ reply: Data) -> Bool {
        if reply == Data([0x00]) {
            return false
        }
        return reply.allSatisfy { $0 == 0x00 } || reply.allSatisfy { $0 == 0xa5 }
    }

    private static func sendUntilNotFiller(
        round: Int,
        send: (_ round: Int, _ attempt: Int) async throws -> Data
    ) async throws -> Data {
        var attempt = 1
        while true {
            let raw = try await send(round, attempt)
            if attempt == maxAttempts || !isFillerReply(raw) {
                return raw
            }
            attempt += 1
        }
    }
}
