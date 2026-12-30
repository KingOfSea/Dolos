import Foundation

struct CallLogEntry: Identifiable, Equatable {
    let id: Int
    let timestamp: Date
    let process: String
    let caller: String
    let pid: Int32
    let method: String
    let fingerprint: String
    let value: String

    var fingerprintTitle: String { CallLogStore.fingerprintTitles[fingerprint] ?? "设备指纹" }
    var timeText: String { CallLogStore.timeFormatter.string(from: timestamp) }
}

enum CallLogStore {
    private struct Record: Decodable {
        let timestamp: String
        let pid: Int32
        let process: String
        let caller: String?
        let method: String
        let fingerprint: String
        let value: String?
    }

    static let fingerprintTitles: [String: String] = [
        "IOPlatformUUID": "硬件 UUID",
        "IOPlatformSerialNumber": "设备序列号",
        "serial-number": "设备序列号",
        "mlb-serial-number": "主板序列号",
        "unique-chip-id": "芯片 ECID",
        "unique-device-id": "芯片 ECID",
        "model": "设备机型",
        "model-number": "设备机型",
        "hw.model": "设备机型",
        "hw.machine": "设备机型",
        "kern.hostname": "主机名",
        "UUID": "磁盘 / 卷 UUID",
        "ATTR_VOL_UUID": "磁盘 / 卷 UUID",
        "IOMACAddress": "网卡 MAC",
        "kIOMACAddress": "网卡 MAC",
        "local-mac-address": "网络设备 MAC",
        "mac-address-wifi0": "Wi-Fi 出厂 MAC",
        "mac-address-bluetooth0": "蓝牙 MAC",
        "bluetoothInternalControllerInfo": "蓝牙 MAC",
        "Serial Number": "SSD 序列号",
        "Serial": "电池序列号",
        "SerialNumber": "部件序列号",
        "coverglass-serial-number": "屏幕盖板序列号",
        "raw-panel-serial-number": "屏幕面板序列号",
        "ambient-light-sensor-serial-num": "环境光传感器序列号",
    ]

    static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    private static let fractionalISO: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private static let plainISO = ISO8601DateFormatter()

    static func fileURL(directory: URL, date: Date) -> URL {
        directory.appendingPathComponent(dayFormatter.string(from: date) + ".jsonl")
    }

    /// Read only the file selected by the user. A bounded tail keeps a busy process
    /// from making the log window allocate an unbounded amount of memory.
    static func load(directory: URL, date: Date, maximumEntries: Int = 5000) -> [CallLogEntry] {
        let url = fileURL(directory: directory, date: date)
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let offset = size > 4_000_000 ? size - 4_000_000 : 0
        try? handle.seek(toOffset: offset)
        var data = (try? handle.readToEnd()) ?? Data()
        if offset > 0, let newline = data.firstIndex(of: 0x0A) { data = data.suffix(from: data.index(after: newline)) }
        let decoder = JSONDecoder()
        var entries: [CallLogEntry] = []
        for (index, line) in data.split(separator: 0x0A, omittingEmptySubsequences: true).enumerated() {
            guard let record = try? decoder.decode(Record.self, from: Data(line)),
                  let timestamp = fractionalISO.date(from: record.timestamp) ?? plainISO.date(from: record.timestamp),
                  Calendar.current.isDate(timestamp, inSameDayAs: date) else { continue }
            entries.append(CallLogEntry(id: index, timestamp: timestamp, process: record.process,
                                        caller: record.caller ?? record.process, pid: record.pid,
                                        method: record.method, fingerprint: record.fingerprint,
                                        value: record.value ?? ""))
        }
        return entries.sorted { $0.timestamp == $1.timestamp ? $0.id > $1.id : $0.timestamp > $1.timestamp }
            .prefix(maximumEntries).map { $0 }
    }

    static func search(_ entries: [CallLogEntry], query: String) -> [CallLogEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return entries }
        return entries.filter { entry in
            [entry.process, entry.caller, String(entry.pid), entry.method,
             entry.fingerprint, entry.fingerprintTitle, entry.value]
                .contains { $0.localizedCaseInsensitiveContains(needle) }
        }
    }
}
