import Foundation
import Darwin

/// Klasörün içindeki bütün dosyaların toplam boyutu (Boyut sütunundaki dosya boyutlarının toplamı).
/// Çekirdeğin toplu okuma çağrısını kullanır (`getattrlistbulk`): dosyalar tek tek sorulmaz.
public enum FolderSize {
    /// İptal edilirse ya da klasör okunamazsa nil. İçerideki izin verilmeyen klasörler atlanır. Başka diskler (bağlı
    /// birimler) sayılmaz; iCloud'dan inmemiş klasörler indirilmez.
    public static func measure(_ url: URL, isCancelled: () -> Bool = { false }) -> Int64? {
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

        var total: Int64 = 0
        var pending = [url.path]
        var isRoot = true
        while let path = pending.popLast() {
            if isCancelled() { return nil }
            let fd = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                if isRoot { return nil }
                continue
            }
            isRoot = false
            defer { close(fd) }
            while true {
                let count = getattrlistbulk(fd, &request, buffer, capacity, 0)
                guard count > 0 else { break }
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
                        total += field.loadUnaligned(as: Int64.self)
                    }
                }
            }
        }
        return total
    }

    /// Tam Disk Erişimi yokken ölçülürse macOS'un izin penceresi açacağı klasörler: ana klasör ve üstü, Masaüstü, Belgeler …
    /// ve Kitaplık'ın içi. Kullanıcı istemeden izin sorulmasın diye bunlar atlanır.
    public static func needsPermission(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        let path = url.standardizedFileURL.path, home = home.standardizedFileURL.path
        if path == "/" || path == home || home.hasPrefix(path + "/") || path.hasPrefix(home + "/Library/") { return true }
        // Fotoğraflar, Müzik ve TV arşivleri nerede olursa olsun izne bağlıdır.
        if ["photoslibrary", "musiclibrary", "tvlibrary"].contains(url.pathExtension.lowercased()) { return true }
        return ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures", ".Trash"].contains { path == home + "/" + $0 }
    }
}
