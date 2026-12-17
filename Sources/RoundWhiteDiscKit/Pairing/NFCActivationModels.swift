import Foundation

enum NFCFrameCRC {
    // The body is the last bodyLength bytes of the frame: data, then their CRC16, little-endian.
    static func isValid(_ frame: Data, bodyLength: Int) -> Bool {
        guard frame.count >= bodyLength, bodyLength > 2 else {
            return false
        }
        let body = [UInt8](frame.suffix(bodyLength))
        let stored = UInt16(body[bodyLength - 2]) | (UInt16(body[bodyLength - 1]) << 8)
        return NFCActivationCommand.abbottCRC16(Data(body.dropLast(2))) == stored
    }
}

public struct Libre3NFCPatchInfo: Sendable, Equatable {
    public let inputRaw: Data
    public let raw: Data
    public let stateByte: UInt8
    public let productType: UInt8
    public let securityVersion: UInt16
    /// 1 Europe, 2 US, 4 Australia/Canada, 8 eastern rest-of-world (per DiaBLE).
    public let region: UInt16
    public let generation: UInt16
    public let wearDurationMinutes: UInt16
    public let warmupMinutes: UInt16
    public let firmwareVersion: String
    public let serialNumber: String

    public init(raw: Data) throws {
        let frame = Self.normalizeResponse(raw)
        guard frame.count >= 29, frame[0] == 0x00, frame[1] == 0xa5,
              NFCFrameCRC.isValid(frame, bodyLength: 26) else {
            throw Libre3NFCError.invalidPatchInfo(raw)
        }
        let body = frame.suffix(26)
        self.inputRaw = raw
        self.raw = frame
        self.securityVersion = Self.u16(body, 0)
        self.region = Self.u16(body, 2)
        self.generation = Self.u16(body, 4)
        self.wearDurationMinutes = Self.u16(body, 6)
        self.firmwareVersion = "\(Self.byte(body, 11)).\(Self.byte(body, 10)).\(Self.byte(body, 9)).\(Self.byte(body, 8))"
        self.productType = Self.byte(body, 12)
        self.warmupMinutes = UInt16(Self.byte(body, 13)) * 5
        self.stateByte = Self.byte(body, 14)
        let serialBytes = body.subdata(in: (body.startIndex + 15)..<(body.startIndex + 24))
        self.serialNumber = String(data: serialBytes, encoding: .ascii) ?? Self.hex(serialBytes)
    }

    public var recommendedCommandCode: NFCActivationCommandCode {
        stateByte == 0x01 ? .activate : .switchReceiver
    }

    static func isFillerReply(_ reply: Data) -> Bool {
        if reply == Data([0x00]) {
            return false
        }
        return reply.allSatisfy { $0 == 0x00 } || reply.allSatisfy { $0 == 0xa5 }
    }
}

private extension Libre3NFCPatchInfo {
    static func normalizeResponse(_ raw: Data) -> Data {
        var frame = raw
        if frame.first == 0xa5 {
            frame = Data([0x00]) + frame
        }
        if frame.count >= 2, frame[0] == 0x00, frame[1] == 0xa5 {
            var bodyStart = 2
            while bodyStart < frame.count, frame[bodyStart] == 0xa5 {
                bodyStart += 1
            }
            if bodyStart > 2 {
                return Data([0x00, 0xa5]) + frame.suffix(from: bodyStart)
            }
            return frame
        }
        return raw
    }

    static func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func u16(_ data: Data, _ offset: Int) -> UInt16 {
        let i = data.startIndex + offset
        return UInt16(data[i]) | (UInt16(data[i + 1]) << 8)
    }

    static func byte(_ data: Data, _ offset: Int) -> UInt8 {
        data[data.startIndex + offset]
    }
}

public struct Libre3NFCActivationResponse: Sendable, Equatable {
    public let raw: Data
    public let bleAddressLittleEndian: Data
    public let blePIN: Data
    public let activationTimeRaw: Data
    public let trailingCRC: Data

    public init(raw: Data) throws {
        let frame = Self.normalizeResponse(raw)
        guard frame.count == 19, frame[0] == 0x00, frame[1] == 0xa5, frame[2] == 0x00,
              NFCFrameCRC.isValid(frame, bodyLength: 16) else {
            throw Libre3NFCError.invalidActivationResponse(raw)
        }
        self.raw = frame
        self.bleAddressLittleEndian = frame.subdata(in: 3..<9)
        self.blePIN = frame.subdata(in: 9..<13)
        self.activationTimeRaw = frame.subdata(in: 13..<17)
        self.trailingCRC = frame.subdata(in: 17..<19)
    }

    public var bleAddressDisplay: String {
        bleAddressLittleEndian.reversed()
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    public func sensorState(
        serialNumber: String?,
        receiverID: Libre3ReceiverID? = nil,
        patchInfo: Libre3NFCPatchInfo? = nil,
        source: String? = "NFC activation response"
    ) throws -> Libre3SensorState {
        try Libre3SensorState(
            serialNumber: serialNumber,
            blePIN: blePIN,
            bleAddress: bleAddressDisplay,
            receiverID: receiverID,
            source: source,
            warmupDurationMinutes: patchInfo.map { Int($0.warmupMinutes) },
            wearDurationMinutes: patchInfo.map { Int($0.wearDurationMinutes) }
        )
    }
}

private extension Libre3NFCActivationResponse {
    static func normalizeResponse(_ raw: Data) -> Data {
        if raw.count >= 2, raw[0] == 0x00, raw[1] == 0xa5 {
            return raw
        }
        if raw.first == 0xa5 {
            return Data([0x00]) + raw
        }
        return raw
    }
}

public struct Libre3NFCScanResult: Sendable, Equatable {
    public let patchInfo: Libre3NFCPatchInfo
    public let commandCode: NFCActivationCommandCode?
    public let commandParameters: Data?
    public let activationResponse: Libre3NFCActivationResponse?

    public init(
        patchInfo: Libre3NFCPatchInfo,
        commandCode: NFCActivationCommandCode? = nil,
        commandParameters: Data? = nil,
        activationResponse: Libre3NFCActivationResponse? = nil
    ) {
        self.patchInfo = patchInfo
        self.commandCode = commandCode
        self.commandParameters = commandParameters
        self.activationResponse = activationResponse
    }
}

public enum Libre3NFCScanMode: Sendable, Equatable {
    case readPatchInfo
    case activateFreshSensor(receiverID: UInt32, timeSeconds: UInt32? = nil)
    case switchReceiver(receiverID: UInt32, timeSeconds: UInt32? = nil)
    case activateOrSwitchReceiver(receiverID: UInt32, timeSeconds: UInt32? = nil)
    case forceActivationCommand(commandCode: NFCActivationCommandCode, receiverID: UInt32, timeSeconds: UInt32? = nil)
}

public enum Libre3NFCError: Error, Sendable, Equatable {
    case readerUnavailable
    case sessionAlreadyActive
    case noTag
    case multipleTags
    case nonISO15693Tag
    case invalidPatchInfo(Data)
    case invalidActivationResponse(Data)
    case invalidActivationResponseForPatch(
        commandCode: NFCActivationCommandCode,
        patchInfo: Libre3NFCPatchInfo,
        raw: Data
    )
    case unexpectedSensorState(patchInfo: Libre3NFCPatchInfo)
}

extension Libre3NFCError: CustomStringConvertible, LocalizedError {
    public var description: String {
        switch self {
        case .readerUnavailable:
            return "readerUnavailable"
        case .sessionAlreadyActive:
            return "sessionAlreadyActive"
        case .noTag:
            return "noTag"
        case .multipleTags:
            return "multipleTags"
        case .nonISO15693Tag:
            return "nonISO15693Tag"
        case .invalidPatchInfo(let data):
            return "invalidPatchInfo(\(data.count) bytes: \(hex(data)))"
        case .invalidActivationResponse(let data):
            return "invalidActivationResponse(\(data.count) bytes: \(hex(data)))"
        case .invalidActivationResponseForPatch(let commandCode, let patchInfo, let raw):
            return String(
                format: "invalidActivationResponse(command=0x%02x raw=%@ patchState=0x%02x serial=%@ patchRaw=%@ patchInputRaw=%@)",
                commandCode.rawValue,
                hex(raw),
                patchInfo.stateByte,
                patchInfo.serialNumber,
                hex(patchInfo.raw),
                hex(patchInfo.inputRaw)
            )
        case .unexpectedSensorState(let patchInfo):
            return String(
                format: "unexpectedSensorState(0x%02x serial=%@ raw=%@ inputRaw=%@)",
                patchInfo.stateByte,
                patchInfo.serialNumber,
                hex(patchInfo.raw),
                hex(patchInfo.inputRaw)
            )
        }
    }

    public var errorDescription: String? {
        description
    }

    private func hex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }
}
