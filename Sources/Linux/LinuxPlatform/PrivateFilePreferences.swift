import Foundation
import Glibc
import ProxmoxCore

/// Preferences in one JSON file in the user's XDG config folder. The folder
/// and file are readable and writable only by that user.
public final class PrivateFilePreferences: ConnectionPreferencesBackend {
    public static var defaultDirectory: URL {
        let environment = ProcessInfo.processInfo.environment
        // The XDG specification says to ignore a relative path.
        if let path = environment["XDG_CONFIG_HOME"], path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true).appendingPathComponent("proxvm-manager", isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/proxvm-manager", isDirectory: true)
    }

    /// Receives a message for the user when the file cannot be read or saved.
    public var onFailure: ((String) -> Void)?
    /// Set when existing settings could not be read at startup.
    public private(set) var loadFailure: String?

    private let directory: URL
    private var values: [String: Any] = [:]
    private var file: URL { directory.appendingPathComponent("settings.json") }

    public init(directory: URL = PrivateFilePreferences.defaultDirectory) {
        self.directory = directory
        guard access(file.path, F_OK) == 0 else { return }
        if let data = Self.readOwnFile(file, in: directory),
           let saved = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            values = saved
        } else {
            loadFailure = "The saved settings in \(file.path) could not be used, because it is damaged or belongs to another user. Certificates you approved earlier are unknown until you approve them again, so check the fingerprint carefully."
        }
    }

    public func object(forKey key: String) -> Any? { values[key] }

    public func set(_ value: Any?, forKey key: String) {
        values[key] = value
        save()
    }

    public func removeObjects(forKeys keys: [String]) -> Bool {
        for key in keys { values.removeValue(forKey: key) }
        guard access(file.path, F_OK) == 0 else { return true }
        if (try? writeValues()) != nil { return true }
        // Writing can fail on a full disk. Deleting needs no space, and an
        // approval the user took back must not return after a restart.
        return unlink(file.path) == 0
    }

    private func writeValues() throws {
        try replaceFile(with: JSONSerialization.data(withJSONObject: values, options: [.prettyPrinted, .sortedKeys]))
    }

    /// Settings from another user could contain approvals this user never gave,
    /// so the folder and the file must both belong to this user.
    private static func readOwnFile(_ file: URL, in directory: URL) -> Data? {
        var folder = stat()
        guard stat(directory.path, &folder) == 0, folder.st_uid == getuid() else { return nil }
        chmod(directory.path, 0o700)

        // Non-blocking, so that something other than a file cannot stop the app.
        let descriptor = open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        var status = stat()
        guard fstat(descriptor, &status) == 0, status.st_uid == getuid(), status.st_mode & S_IFMT == S_IFREG else { return nil }
        fchmod(descriptor, 0o600)
        return try? handle.readToEnd()
    }

    private func save() {
        do {
            try writeValues()
        } catch {
            onFailure?("The settings could not be saved in \(directory.path). They are remembered only until you quit.")
        }
    }

    /// Writes a new private file and renames it into place, so the settings are
    /// never readable by others or left half written.
    private func replaceFile(with data: Data) throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard chmod(directory.path, 0o700) == 0 else { throw CocoaError(.fileWriteNoPermission) }

        let temporary = directory.appendingPathComponent(".settings-\(UUID().uuidString)").path
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        do {
            let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard rename(temporary, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
        } catch {
            unlink(temporary)
            throw error
        }
    }
}
