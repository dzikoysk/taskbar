import AppKit
import EventKit
import Foundation
import Darwin

struct ExtensionAccess {
    let grants: Set<String>

    static func privileged(_ permission: String) -> Bool {
        !["storage", "system:battery", "settings:battery"].contains(permission) &&
        !["open:", "network:", "usage:", "published:"].contains(where: permission.hasPrefix)
    }

    static func absolute(_ path: String) throws -> URL {
        guard !path.utf8.contains(0), path.hasPrefix("/") || path.hasPrefix("~/") || path == "~" else {
            throw ScriptFailure("Use an absolute path or ~/")
        }
        let expanded = (path as NSString).expandingTildeInPath
        return URL(fileURLWithPath: expanded, isDirectory: false).standardizedFileURL
    }

    func file(_ path: String, write: Bool = false) throws -> (URL, String) {
        let target = try Self.absolute(path)
        let prefix = write ? "files:write:" : "files:read:"
        for permission in grants where permission.hasPrefix(prefix) {
            let rule = String(permission.dropFirst(prefix.count))
            let tree = rule.hasSuffix("/**")
            let root = try Self.absolute(tree ? String(rule.dropLast(2)) : rule)
            let base = root.path == "/" ? "/" : root.path + "/"
            guard target.path == root.path || (tree && target.path.hasPrefix(base)) else { continue }
            let resolvedRoot = root.resolvingSymlinksInPath().path
            let resolved = target.resolvingSymlinksInPath().path
            guard resolvedRoot == root.path, resolved == target.path else { continue }
            return (target, permission)
        }
        throw ScriptFailure("Access denied. Grant \(prefix)\(path) or its containing folder with /**.")
    }
}

enum ExtensionSystem {
    static func list(_ url: URL, hidden: Bool) throws -> [[String: Any]] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey, .addedToDirectoryDateKey]
        let files = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
            options: hidden ? [] : [.skipsHiddenFiles])
        return files.compactMap { file in
            guard let info = try? file.resourceValues(forKeys: keys) else { return nil }
            return ["name": file.lastPathComponent, "path": url.appending(component: file.lastPathComponent).path,
                    "directory": info.isDirectory == true && info.isPackage != true, "size": info.fileSize ?? 0,
                    "modified": (info.contentModificationDate?.timeIntervalSince1970 ?? 0) * 1000,
                    "added": (info.addedToDirectoryDate?.timeIntervalSince1970 ?? 0) * 1000]
        }
    }

    static func read(_ url: URL) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { throw ScriptFailure("Cannot open file") }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size <= 16_777_216 else { throw ScriptFailure("Expected a regular file up to 16 MB") }
        let data = try file.read(upToCount: 16_777_217) ?? Data()
        guard data.count <= 16_777_216, let text = String(data: data, encoding: .utf8) else {
            throw ScriptFailure("Expected UTF-8 data up to 16 MB")
        }
        return text
    }

    static func calendar(_ args: [String]) throws -> Any {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
            throw ScriptFailure("Allow Calendar access in Taskbar Settings")
        }
        let store = EKEventStore()
        if args.isEmpty {
            return store.calendars(for: .event).map { ["id": $0.calendarIdentifier, "title": $0.title, "source": $0.source.title] }
        }
        guard args.count == 2, let from = Double(args[0]), let to = Double(args[1]), from.isFinite, to.isFinite,
              to > from, to - from <= 366 * 86400000 else { throw ScriptFailure("Invalid event date range") }
        let predicate = store.predicateForEvents(withStart: Date(timeIntervalSince1970: from / 1000),
            end: Date(timeIntervalSince1970: to / 1000), calendars: nil)
        return store.events(matching: predicate).map { event -> [String: Any] in
            ["id": event.eventIdentifier ?? "", "title": event.title ?? "", "calendar": event.calendar.calendarIdentifier,
             "start": event.startDate.timeIntervalSince1970 * 1000, "end": event.endDate.timeIntervalSince1970 * 1000,
             "allDay": event.isAllDay, "url": event.url?.absoluteString ?? "", "location": event.location ?? "",
             "notes": event.notes ?? ""]
        }
    }

    static func stats() -> [String: Any] {
        let info = ProcessInfo.processInfo
        var load = [Double](repeating: 0, count: 3)
        _ = getloadavg(&load, 3)
        let disk = try? FileManager.default.attributesOfFileSystem(forPath: NSHomeDirectory())
        var vm = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout.size(ofValue: vm) / MemoryLayout<integer_t>.size)
        let host = mach_host_self()
        _ = withUnsafeMutablePointer(to: &vm) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        var cpu = host_cpu_load_info()
        count = mach_msg_type_number_t(MemoryLayout.size(ofValue: cpu) / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &cpu) { ptr in
            ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        var addresses: UnsafeMutablePointer<ifaddrs>?
        var network: [[String: Any]] = []
        if getifaddrs(&addresses) == 0 {
            defer { freeifaddrs(addresses) }
            var cursor = addresses
            while let address = cursor?.pointee {
                cursor = address.ifa_next
                guard address.ifa_addr?.pointee.sa_family == sa_family_t(AF_LINK), let data = address.ifa_data else { continue }
                let traffic = data.assumingMemoryBound(to: if_data.self).pointee
                network.append(["name": String(cString: address.ifa_name), "received": traffic.ifi_ibytes, "sent": traffic.ifi_obytes])
            }
        }
        return ["memory": info.physicalMemory, "freeMemory": UInt64(vm.free_count) * UInt64(getpagesize()),
                "cores": info.activeProcessorCount, "load": load, "uptime": info.systemUptime,
                "cpuTicks": [cpu.cpu_ticks.0, cpu.cpu_ticks.1, cpu.cpu_ticks.2, cpu.cpu_ticks.3],
                "diskFree": disk?[.systemFreeSize] as? NSNumber ?? 0, "diskSize": disk?[.systemSize] as? NSNumber ?? 0,
                "network": network]
    }
}
