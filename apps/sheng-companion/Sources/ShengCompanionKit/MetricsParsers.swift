import Foundation

struct DisplayParsed: Equatable {
    var gpuName = ""
    var metalSupport = ""
    var resolution = ""
    var uiResolution = ""
    var hardwareModel = ""
    var hardwareChip = ""
    var hardwareMemory = ""
}

struct DiskUsageParsed: Equatable {
    var root = ""
    var data = ""
}

/// 所有解析函数都是纯函数，方便在 macOS CI 上用 XCTest 覆盖，不依赖真实设备输出。
enum MetricsParsers {
    static func splitSections(_ text: String) -> [String: String] {
        var sections: [String: String] = [:]
        var current = ""
        var lines: [String] = []
        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("==="), trimmed.hasSuffix("==="), trimmed.count > 6 {
                if !current.isEmpty {
                    sections[current] = lines.joined(separator: "\n")
                }
                let name = String(trimmed.dropFirst(3).dropLast(3))
                current = name
                lines = []
            } else if !current.isEmpty {
                lines.append(line)
            }
        }
        if !current.isEmpty {
            sections[current] = lines.joined(separator: "\n")
        }
        return sections
    }

    static func parseKV(_ text: String) -> [String: String] {
        var out: [String: String] = [:]
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
            if out[key] == nil {
                out[key] = value
            }
        }
        return out
    }

    static func parseUInt64(_ text: String?) -> UInt64? {
        guard let text else { return nil }
        let cleaned = text.trimmingCharacters(in: CharacterSet(charactersIn: " .\t\r\n"))
        return UInt64(cleaned)
    }

    static func parseVMStat(_ text: String) -> [String: UInt64] {
        var out: [String: UInt64] = [:]
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine)
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = String(line[..<colon]).trimmingCharacters(in: .whitespaces)
            let rawValue = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            let cleaned = rawValue.trimmingCharacters(in: CharacterSet(charactersIn: " .\t\r\n"))
            if let value = UInt64(cleaned) {
                out[key] = value
            }
        }
        return out
    }

    private static func parseMBToken(_ token: String) -> Double? {
        guard let last = token.last else { return nil }
        let unit = String(last).uppercased()
        let numberPart: String
        if unit == "K" || unit == "M" || unit == "G" || unit == "B" || unit == "T" {
            numberPart = String(token.dropLast())
        } else {
            numberPart = token
        }
        guard let number = Double(numberPart) else { return nil }
        switch unit {
        case "K": return number / 1024.0
        case "M": return number
        case "G": return number * 1024.0
        case "T": return number * 1024.0 * 1024.0
        case "B": return number / (1024.0 * 1024.0)
        default: return number
        }
    }

    static func parseSwap(_ text: String) -> (total: Double?, used: Double?, free: Double?) {
        let tokens = text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" }).map(String.init)
        func value(after keyword: String) -> Double? {
            guard let idx = tokens.firstIndex(of: keyword), idx + 2 < tokens.count, tokens[idx + 1] == "=" else {
                return nil
            }
            return parseMBToken(tokens[idx + 2])
        }
        return (value(after: "total"), value(after: "used"), value(after: "free"))
    }

    static func parseTop(_ text: String) -> (loadAverage: String, load1: Double?, user: Double?, sys: Double?, idle: Double?, processes: [ProcessSample]) {
        var loadAverage = ""
        var load1: Double?
        var user: Double?
        var sys: Double?
        var idle: Double?
        var processes: [ProcessSample] = []

        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine)
            if line.contains("Load Avg:") {
                if let range = line.range(of: "Load Avg:") {
                    loadAverage = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                    let parts = loadAverage.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespaces) }
                    if let first = parts.first {
                        load1 = Double(first)
                    }
                }
                continue
            }
            if line.contains("CPU usage:") {
                if let userRange = line.range(of: "CPU usage:") {
                    let rest = String(line[userRange.upperBound...])
                    let tokens = rest.split(separator: " ").map(String.init)
                    // 形如：12.34% user, 5.67% sys, 81.99% idle
                    for index in 0..<max(0, tokens.count - 1) {
                        guard tokens[index].hasSuffix("%") else { continue }
                        let value = Double(String(tokens[index].dropLast()))
                        let label = tokens[index + 1].trimmingCharacters(in: CharacterSet(charactersIn: ","))
                        switch label {
                        case "user": user = value
                        case "sys": sys = value
                        case "idle": idle = value
                        default: break
                        }
                    }
                }
                continue
            }
            if let sample = parseTopProcessLine(line) {
                if processes.count < 10 {
                    processes.append(sample)
                }
            }
        }
        return (loadAverage, load1, user, sys, idle, processes)
    }

    private static func parseTopProcessLine(_ line: String) -> ProcessSample? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, let first = trimmed.first, first.isNumber else { return nil }
        let tokens = trimmed.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        guard tokens.count >= 5,
              let pid = Int(tokens[0]),
              let cpu = Double(tokens[2]),
              tokens[3].contains(":") || tokens[3].contains("+") || tokens[3].contains(".") else {
            return nil
        }
        let name = tokens[1]
        guard name != "COMMAND" else { return nil }
        return ProcessSample(pid: pid, name: name, cpuPercent: cpu)
    }

    static func parseSpeedLimit(_ text: String) -> Int? {
        var value: Int?
        let pattern = #"CPU_Speed_Limit\s*=\s*(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        for match in matches where match.numberOfRanges >= 2 {
            if let parsed = Int(ns.substring(with: match.range(at: 1))) {
                value = parsed
            }
        }
        return value
    }

    static func parseMemoryPressure(_ text: String) -> Int? {
        let pattern = #"System-wide memory free percentage:\s*(\d+)%"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2 else { return nil }
        return Int(ns.substring(with: match.range(at: 1)))
    }

    static func parseBootTime(_ value: String) -> Date? {
        let pattern = #"sec\s*=\s*(\d+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: value, range: NSRange(location: 0, length: (value as NSString).length)),
              match.numberOfRanges >= 2 else { return nil }
        let secondsString = (value as NSString).substring(with: match.range(at: 1))
        guard let seconds = TimeInterval(secondsString) else { return nil }
        return Date(timeIntervalSince1970: seconds)
    }

    static func parseDF(_ text: String) -> DiskUsageParsed {
        var parsed = DiskUsageParsed()
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine)
            if line.hasPrefix("Filesystem") { continue }
            let parts = line.split(separator: " ", maxSplits: 8, omittingEmptySubsequences: true).map(String.init)
            guard parts.count >= 6 else { continue }
            let mount = (parts.last ?? "").trimmingCharacters(in: .whitespaces)
            let size = parts[1]
            let used = parts[2]
            let avail = parts[3]
            let capacity = parts.count > 4 ? parts[4] : ""
            let summary = "已用 \(used) / 共 \(size)（\(capacity)），可用 \(avail)"
            if mount == "/" {
                parsed.root = summary
            } else if mount == "/System/Volumes/Data" {
                parsed.data = summary
            }
        }
        return parsed
    }

    static func parseDisplays(_ text: String) -> DisplayParsed {
        var parsed = DisplayParsed()
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            guard let range = line.range(of: ": ") else { continue }
            let key = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            let value = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            switch key {
            case "Chipset Model":
                if parsed.gpuName.isEmpty { parsed.gpuName = value }
            case "Metal Support":
                if parsed.metalSupport.isEmpty { parsed.metalSupport = value }
            case "Resolution":
                if parsed.resolution.isEmpty { parsed.resolution = value }
            case "UI Looks like":
                if parsed.uiResolution.isEmpty { parsed.uiResolution = value }
            case "Model Name":
                if parsed.hardwareModel.isEmpty { parsed.hardwareModel = value }
            case "Chip":
                if parsed.hardwareChip.isEmpty { parsed.hardwareChip = value }
            case "Memory":
                if parsed.hardwareMemory.isEmpty { parsed.hardwareMemory = value }
            default:
                break
            }
        }
        return parsed
    }

    static func parseBatterySummary(_ text: String) -> String {
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.contains("%") {
                return line
            }
        }
        return ""
    }

    static func parseDefaultRoute(_ text: String) -> String {
        var fields: [String] = []
        for rawLine in text.split(separator: "\n") {
            let line = String(rawLine).trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("gateway:") || line.hasPrefix("interface:") {
                fields.append(line)
            }
        }
        return fields.joined(separator: " · ")
    }
}