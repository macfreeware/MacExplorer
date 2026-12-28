import Foundation
import Darwin

/// Klasörün içindeki bütün dosyaların toplam boyutu (Boyut sütunundaki dosya boyutlarının toplamı).
/// Çekirdeğin toplu okuma çağrısını kullanır (`getattrlistbulk`): dosyalar tek tek sorulmaz.
public enum FolderSize {
    public struct Total: Equatable, Sendable {
        public var bytes: Int64 = 0
        /// macOS'un gizlilik izni olmadığı için okunamayan bir yer var: toplam eksik.
        public var isRefused = false

        public init(bytes: Int64 = 0, isRefused: Bool = false) {
            self.bytes = bytes
            self.isRefused = isRefused
        }
    }

    /// İptal edilirse ya da klasör okunamazsa nil. Dosya izinleri yüzünden okunamayan iç klasörler atlanır. Başka diskler
    /// (bağlı birimler) sayılmaz; iCloud'dan inmemiş klasörler indirilmez. `opensPhotos`: Fotoğraflar arşivinin içine
    /// girilsin mi; Tam Disk Erişimi yokken girilmez, çünkü macOS izin penceresi açabilir.
    public static func measure(_ url: URL, opensPhotos: () -> Bool = { true }, isCancelled: () -> Bool = { false }) -> Total? {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) }

        let capacity = 128 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 8)
        defer { buffer.deallocate() }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        var total = Total()
        var pending = [url.path]
        var isRoot = true
        while let path = pending.popLast() {
            if isCancelled() { return nil }
            if isPhotoLibrary(path), !opensPhotos() {
                total.isRefused = true
                isRoot = false
                continue
            }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                // Gizlilik izni yoksa EPERM, dosya izinleri yetmiyorsa EACCES gelir.
                if errno == EPERM { total.isRefused = true } else if isRoot { return nil }
                isRoot = false
                continue
            }
            isRoot = false
            defer { close(fd) }
            while true {
                let count = getattrlistbulk(fd, &request, buffer, capacity, 0)
                guard count > 0 else {
                    if count < 0, errno == EPERM { total.isRefused = true }
                    break
                }
                if isCancelled() { return nil }
                var entry = buffer
                for _ in 0..<count {
                    let length = Int(entry.loadUnaligned(as: UInt32.self))
                    let returned = entry.loadUnaligned(fromByteOffset: 4, as: attribute_set_t.self)
                    var field = entry + 4 + MemoryLayout<attribute_set_t>.size
                    defer { entry += length }
                    if returned.commonattr & attrgroup_t(bitPattern: ATTR_CMN_ERROR) != 0 { continue }
                    var name = ""
                    if returned.commonattr & attrgroup_t(ATTR_CMN_NAME) != 0 {
                        let reference = field.loadUnaligned(as: attrreference_t.self)
                        name = String(cString: (field + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
                        field += MemoryLayout<attrreference_t>.size
                    }
                    guard returned.commonattr & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 else { continue }
                    let type = field.loadUnaligned(as: fsobj_type_t.self)
                    field += MemoryLayout<fsobj_type_t>.size
                    if type == VDIR.rawValue {
                        let mounted = returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0
                            && field.loadUnaligned(as: UInt32.self) & UInt32(DIR_MNTSTATUS_MNTPOINT) != 0
                        if !mounted, !name.isEmpty { pending.append(path == "/" ? "/" + name : path + "/" + name) }
                    } else if type == VREG.rawValue, returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
                        total.bytes += field.loadUnaligned(as: Int64.self)
                    }
                }
            }
        }
        return total
    }

    private static func isPhotoLibrary(_ path: String) -> Bool { path.lowercased().hasSuffix(".photoslibrary") }

    /// macOS'un gizlilik izinleri: Tam Disk Erişimi yokken hangi klasör ölçülebilir. Kullanıcı istemeden izin penceresi
    /// açılmasın diye ölçmeden önce bakılır.
    public enum Access: Equatable, Sendable {
        case free
        /// Masaüstü, Belgeler, İndirilenler: macOS ilk girişte bir kez sorar. Kullanıcı klasörü açtıysa (`askingFolder`) ölçülür.
        case onceOpened
        /// Kitaplık, Çöp Sepeti ve bunları içeren ana klasör ile üstü.
        case fullDiskAccess
    }

    public static func access(to url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Access {
        let path = url.standardizedFileURL.path, home = home.standardizedFileURL.path
        if path == "/" || path == home || home.hasPrefix(path + "/") { return .fullDiskAccess }
        if ["/Library", "/.Trash"].contains(where: { path == home + $0 || path.hasPrefix(home + $0 + "/") }) { return .fullDiskAccess }
        return askingFolders.contains { path == home + "/" + $0 } ? .onceOpened : .free
    }

    private static let askingFolders = ["Desktop", "Documents", "Downloads"]

    /// Klasör Masaüstü, Belgeler ya da İndirilenler'in kendisi veya içindeyse o klasörün adı: içi listelendiyse izin vardır.
    public static func askingFolder(of url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = url.standardizedFileURL.path, home = home.standardizedFileURL.path
        return askingFolders.first { path == home + "/" + $0 || path.hasPrefix(home + "/" + $0 + "/") }
    }
}
