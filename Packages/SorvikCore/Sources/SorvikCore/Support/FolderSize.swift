import Foundation

enum FolderSize {
    /// Size on disk per path, from `du`. Paths it can't read are left out.
    static func measure(_ paths: [String]) async throws -> [String: Int64] {
        guard !paths.isEmpty else { return [:] }
        let result = try await ProcessRunner.run(URL(fileURLWithPath: "/usr/bin/du"), ["-sk"] + paths)
        var bytes: [String: Int64] = [:]
        for line in result.stdout.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1)
            guard parts.count == 2, let kb = Int64(parts[0].trimmingCharacters(in: .whitespaces)) else { continue }
            bytes[String(parts[1])] = kb * 1024
        }
        return bytes
    }
}
