import Darwin
import Foundation

struct CommunityUpdateDirectoryIdentity {
    private struct VolumeAttributes {
        var length: UInt32 = 0
        var uuid: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private static let flags = O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC
    private let details: stat
    let persistentValue: String?

    var recordedValue: String {
        persistentValue ?? "\(details.st_dev):\(details.st_ino)"
    }

    func matches(_ recorded: String) -> Bool {
        if recorded == persistentValue { return true }
        // Pending transactions created by an older app can still finish this boot.
        return recorded == "\(details.st_dev):\(details.st_ino)"
    }

    init?(at url: URL, matching expected: stat? = nil) {
        let fd = open(url.path, Self.flags)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        self.init(descriptor: fd, matching: expected)
    }

    init?(in directory: Int32, named name: String, matching expected: stat) {
        let fd = openat(directory, name, Self.flags)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        self.init(descriptor: fd, matching: expected)
    }

    private init?(descriptor: Int32, matching expected: stat?) {
        var current = stat()
        guard fstat(descriptor, &current) == 0, current.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR)
        else { return nil }
        if let expected, expected.st_dev != current.st_dev || expected.st_ino != current.st_ino {
            return nil
        }

        details = current
        // A BSD device number can be reassigned after reboot. Query the UUID from
        // the opened directory so it identifies the same filesystem as the inode.
        var request = attrlist()
        request.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        request.volattr = UInt32(ATTR_VOL_INFO) | UInt32(ATTR_VOL_UUID)
        var result = VolumeAttributes()
        let status = withUnsafeMutableBytes(of: &result) { buffer in
            fgetattrlist(descriptor, &request, buffer.baseAddress, buffer.count, 0)
        }
        if status == 0, result.length == MemoryLayout<VolumeAttributes>.size {
            let volume = UUID(uuid: result.uuid).uuidString.lowercased()
            persistentValue = volume == "00000000-0000-0000-0000-000000000000"
                ? nil : "\(volume):\(current.st_ino)"
        } else {
            persistentValue = nil
        }
    }
}
