// Low-level file helpers shared by sorting and importing.
//
// Rules for everything in this app:
//  - never overwrite a file
//  - never follow a symbolic link found on a card or drive
//  - only remove an original after its copy on another drive has been read back and compared
import CryptoKit
import Foundation

enum Folder {
    static let delete = "to delete", ready = "ready to send", edit = "to edit"
    static let all: Set<String> = [delete, ready, edit]
}

let jpgExts: Set<String> = ["jpg", "jpeg", "heic", "heif", "hif", "jxl", "png", "tif", "tiff"]
let rawExts: Set<String> = ["nef", "nrw", "cr2", "cr3", "crw", "arw", "srf", "sr2", "raf", "dng", "orf",
                            "rw2", "pef", "srw", "x3f", "3fr", "fff", "iiq", "rwl", "rwz", "gpr", "erf", "mef", "mos", "mrw", "kdc", "dcr", "raw"]
let videoExts: Set<String> = ["mov", "mp4", "m4v", "avi", "mts", "m2ts", "mpg", "mpeg", "3gp", "mxf", "mkv", "wmv",
                              "nev", "crm", "r3d", "braw", "insv", "insp", "360", "lrv", "lrf", "wav", "mp3", "aac", "m4a"]

struct SortError: LocalizedError {
    let errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

enum Files {
    static let partialSuffix = ".photosorter-partial"
    /// Called before every move. Only tests set this, to pull a drive out at the worst moment.
    static var willMove: ((URL, URL) throws -> Void)?

    /// Where a copy is built before it gets its real name. Short, so that very long file names still work.
    static func partial(for u: URL) -> URL {
        let h = SHA256.hash(data: Data(u.lastPathComponent.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
        return u.deletingLastPathComponent().appendingPathComponent(".\(h)\(partialSuffix)")
    }
    private static var fm: FileManager { .default }

    /// The one true path of an existing item, so that /tmp and /private/tmp compare equal.
    static func canonical(_ u: URL) -> URL {
        guard let p = realpath(u.path, nil) else { return u.standardizedFileURL }
        defer { free(p) }
        return URL(fileURLWithPath: String(cString: p))
    }

    /// True if anything is at this path, including a broken symbolic link.
    static func exists(_ u: URL) -> Bool { (try? fm.attributesOfItem(atPath: u.path)) != nil }

    static func isRegularFile(_ u: URL) -> Bool {
        (try? fm.attributesOfItem(atPath: u.path))?[.type] as? FileAttributeType == .typeRegular
    }

    /// Makes a folder, and refuses one that is really a link to somewhere else.
    static func makeFolder(_ u: URL) throws {
        try fm.createDirectory(at: u, withIntermediateDirectories: true)
        guard (try fm.attributesOfItem(atPath: u.path))[.type] as? FileAttributeType == .typeDirectory else {
            throw SortError("“\(u.lastPathComponent)” is a link to another place, not a folder. Rename it and try again.")
        }
    }

    private static func mount(_ u: URL) -> URL? {
        let c = u.pathComponents
        return c.count > 2 && c[1] == "Volumes" ? URL(fileURLWithPath: "/Volumes/" + c[2]) : nil
    }

    /// Tells two drives with the same name apart. Nil for the Mac's own disk, and for drives without an ID.
    static func volumeID(_ u: URL) -> String? {
        mount(u).flatMap { try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString }
    }

    /// True if the file sits on a drive that is not connected, as opposed to a file that was removed.
    static func isOffline(_ u: URL, volume: String? = nil) -> Bool {
        guard let m = mount(u) else { return false }
        if !fm.fileExists(atPath: m.path) { return true }
        return volume != nil && volumeID(u) != volume     // another drive with the same name
    }

    static func size(_ u: URL) -> Int64? { ((try? fm.attributesOfItem(atPath: u.path))?[.size] as? NSNumber)?.int64Value }

    /// Renames without ever replacing a file, even one that appears at the last moment. Returns 0 or an error number.
    private static func rename(_ a: URL, _ b: URL) -> Int32 {
        if renamex_np(a.path, b.path, UInt32(RENAME_EXCL)) == 0 { return 0 }
        guard errno == ENOTSUP || errno == EINVAL else { return errno }
        if exists(b) { return EEXIST }                    // this drive format has no such rename
        return Darwin.rename(a.path, b.path) == 0 ? 0 : errno
    }
    private static func reason(_ e: Int32, _ u: URL) -> SortError {
        e == EEXIST ? SortError("\(u.lastPathComponent) already exists. Nothing was overwritten.") : SortError("\(u.lastPathComponent): \(String(cString: strerror(e)))")
    }

    /// Asks the drive itself, and not only macOS, to finish writing.
    static func flush(_ u: URL) {
        let f = Darwin.open(u.path, O_RDONLY)
        guard f >= 0 else { return }
        if fcntl(f, F_FULLFSYNC) != 0 { fsync(f) }
        close(f)
    }

    /// Copies to a new name, reads the copy back from the drive and compares it. The original is only read.
    static func copy(_ a: URL, _ b: URL, expect: Int64? = nil) throws {
        let part = partial(for: b)
        try? fm.removeItem(at: part)
        do {
            guard fm.createFile(atPath: part.path, contents: nil) else { throw SortError("Could not write to “\(b.deletingLastPathComponent().lastPathComponent)”.") }
            let w = try FileHandle(forWritingTo: part)
            defer { try? w.close() }
            _ = fcntl(w.fileDescriptor, F_NOCACHE, 1)     // so that reading back really asks the drive
            var n: Int64 = 0
            let source = try hash(a) { try w.write(contentsOf: $0); n += Int64($0.count) }
            if let expect, n != expect { throw SortError("\(a.lastPathComponent) could only be read in part.") }
            if fcntl(w.fileDescriptor, F_FULLFSYNC) != 0 { try w.synchronize() }
            guard try hash(part) == source else { throw SortError("\(a.lastPathComponent) did not copy correctly. The original is untouched.") }
            copyfile(a.path, part.path, nil, copyfile_flags_t(COPYFILE_XATTR))     // Finder tags and comments
            let at = try fm.attributesOfItem(atPath: a.path)
            try fm.setAttributes(at.filter { $0.key == .modificationDate || $0.key == .creationDate }, ofItemAtPath: part.path)
            let e = rename(part, b)
            if e != 0 { throw reason(e, b) }
        } catch { try? fm.removeItem(at: part); throw error }
    }

    /// Renames within a drive. Between drives: copy, read back, compare, and only then remove the original.
    static func move(_ a: URL, _ b: URL) throws {
        try willMove?(a, b)
        guard isRegularFile(a) else { throw SortError("\(a.lastPathComponent) is no longer there.") }
        if (try? fm.attributesOfItem(atPath: a.path))?[.immutable] as? Bool == true { throw SortError("\(a.lastPathComponent) is locked. Unlock it in Finder, under Get Info.") }
        let e = rename(a, b)
        if e == 0 { return }
        guard e == EXDEV else { throw reason(e, b) }
        try copy(a, b)
        flush(b.deletingLastPathComponent())
        do { try fm.removeItem(at: a) } catch { try? fm.removeItem(at: b); throw error }    // still in one place only
    }

    /// SHA-256 of the file as it is on the disk, not in the memory cache.
    static func hash(_ u: URL, each: (Data) throws -> Void = { _ in }) throws -> SHA256.Digest {
        let r = try FileHandle(forReadingFrom: u)
        defer { try? r.close() }
        _ = fcntl(r.fileDescriptor, F_NOCACHE, 1)
        var h = SHA256()
        while try autoreleasepool(invoking: { () throws -> Bool in
            guard let d = try r.read(upToCount: 4 << 20), !d.isEmpty else { return false }
            h.update(data: d); try each(d); return true
        }) {}
        return h.finalize()
    }

    /// Folders that are too broad or too important to sort. Returns the reason, or nil if the folder is fine.
    static func reasonNotToSort(_ u: URL) -> String? {
        let p = canonical(u).path, home = canonical(fm.homeDirectoryForCurrentUser).path
        let system = ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private/etc", "/private/var/db", home + "/Library"]
        if ["/", "/Users", "/Volumes", "/private", home].contains(p) || system.contains(where: { p == $0 || p.hasPrefix($0 + "/") }) {
            return "This folder holds more than photos. Choose the folder your photos are in."
        }
        if Folder.all.contains(canonical(u).lastPathComponent.lowercased()) {
            return "This folder was made by Photo Sorter. Open the folder it is in to change these photos."
        }
        if canonical(u).pathComponents.contains(where: { $0.lowercased().hasSuffix(".photoslibrary") }) {
            return "This is a Photos library. Export the photos to a folder first, then sort that folder."
        }
        return nil
    }

    static func supportFolder() -> URL {
        fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Photo Sorter")
    }
    static func importFolder() -> URL {
        fm.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Photo Sorter")
    }
}
