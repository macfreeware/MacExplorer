import AppKit
import CMTP
import FTPKit
import Foundation
import MacExplorerCore
import UniformTypeIdentifiers

/// MTP (telefonda "Dosya aktarımı") ile açık bir telefon oturumu. Bir telefona aynı anda tek MTP oturumu açılabilir ve
/// libmtp iş parçacığı güvenli değildir: gezinme ve aktarımlar (her biri kendi MTPClient'ıyla) aynı oturumu paylaşır,
/// tüm çağrılar tek bir sırada yapılır. Aktarım sürerken gezinme bekler.
///
/// Yollar ADB ile aynıdır (`/storage/emulated/0/DCIM`): telefon ADB ile MTP arasında geçse de adresler geçerli kalır.
/// MTP yol değil nesne numarası kullanır; numaralar listelemelerden öğrenilip saklanır.
final class MTPDevice: @unchecked Sendable {
    /// Telefonun MTP kimliği (seri numarası) → oturum.
    private static let lock = NSLock()
    nonisolated(unsafe) private static var sessions: [String: MTPDevice] = [:]

    static func session(for id: String) -> MTPDevice {
        lock.withLock {
            if let existing = sessions[id] { return existing }
            let device = MTPDevice(id: id)
            sessions[id] = device
            return device
        }
    }

    /// Telefon çıkarıldı: oturum kapatılır.
    static func close(_ id: String) {
        guard let device = lock.withLock({ sessions.removeValue(forKey: id) }) else { return }
        device.queue.async { device.release() }
    }

    let id: String
    private let queue: DispatchQueue
    private var device: MTPLibrary.Device?
    /// Depolama yeri: kök yolu → MTP depolama numarası (dahili depolama /storage/emulated/0, SD kart /storage/<ad>).
    private var storages: [(root: String, id: UInt32, name: String, used: UInt64)] = []
    /// Yol → nesne (listelemelerden öğrenilir; değişince silinir).
    private var objects: [String: Entry] = [:]

    struct Entry {
        let id: UInt32
        let storage: UInt32
        let isDirectory: Bool
        let size: Int64
        let modified: Date
    }

    private init(id: String) {
        self.id = id
        queue = DispatchQueue(label: "MacExplorer.MTP.\(id)")
    }

    private var library: MTPLibrary {
        get throws {
            guard let library = MTPLibrary.shared else { throw FTPError.local(MTPText.libraryMissing) }
            return library
        }
    }

    /// Sıradaki tek iş parçacığında çalıştırır; telefon açık değilse önce açar.
    func run<T: Sendable>(_ body: @escaping @Sendable (MTPDevice, MTPLibrary, MTPLibrary.Device) throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    let library = try self.library
                    let device = try self.open(library)
                    cont.resume(returning: try body(self, library, device))
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    var isOpen: Bool { queue.sync { device != nil } }

    // MARK: Sıranın içinde

    private func open(_ library: MTPLibrary) throws -> MTPLibrary.Device {
        if let device { return device }
        var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
        var count: Int32 = 0
        guard library.detectRawDevices(&raw, &count) == LIBMTP_ERROR_NONE, let raw, count > 0 else {
            throw FTPError.connectionFailed(MTPText.notConnected)
        }
        defer { free(raw) }
        // Telefon USB konumundan bulunur (MTP'deki seri numarası USB'dekinden farklı olabilir).
        guard let location = AndroidDevices.registry.device(id)?.mtp,
              let index = (0..<Int(count)).first(where: { raw[$0].bus_location == location.bus && raw[$0].devnum == location.address })
        else { throw FTPError.connectionFailed(MTPText.notConnected) }
        // Açılamıyorsa telefonu başka bir uygulama (Android File Transfer, OpenMTP …) tutuyordur.
        guard let candidate = library.openRawDevice(raw + index) else { throw FTPError.connectionFailed(MTPText.busy) }
        do {
            try loadStorages(library, candidate)
        } catch {
            library.releaseDevice(candidate)
            throw error
        }
        device = candidate
        return candidate
    }

    /// Telefonun MTP'deki adı ("Galaxy S9+"); oturum açık değilse telefon kısa süre açılıp bırakılır.
    func friendlyName(at location: AndroidDevices.MTPLocation) async -> String? {
        guard let library = MTPLibrary.shared else { return nil }
        return await withCheckedContinuation { cont in
            queue.async {
                func name(_ device: MTPLibrary.Device) -> String? {
                    guard let pointer = library.friendlyName(device) else { return nil }
                    defer { free(pointer) }
                    let text = String(cString: pointer)
                    return text.isEmpty ? nil : text
                }
                if let device = self.device { return cont.resume(returning: name(device)) }
                var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
                var count: Int32 = 0
                guard library.detectRawDevices(&raw, &count) == LIBMTP_ERROR_NONE, let raw else { return cont.resume(returning: nil) }
                defer { free(raw) }
                guard let index = (0..<Int(count)).first(where: { raw[$0].bus_location == location.bus && raw[$0].devnum == location.address }),
                      let device = library.openRawDevice(raw + index) else { return cont.resume(returning: nil) }
                defer { library.releaseDevice(device) }
                cont.resume(returning: name(device))
            }
        }
    }

    private func loadStorages(_ library: MTPLibrary, _ device: MTPLibrary.Device) throws {
        _ = library.getStorage(device, 0)
        storages = []
        var storage = device.pointee.storage
        var cards = 0
        while let s = storage {
            let name = s.pointee.StorageDescription.map { String(cString: $0) } ?? ""
            let used = s.pointee.MaxCapacity > s.pointee.FreeSpaceInBytes ? s.pointee.MaxCapacity - s.pointee.FreeSpaceInBytes : 0
            if storages.isEmpty {
                storages.append((AndroidDevices.internalStorage, s.pointee.id, name, used))
            } else {
                // SD kart: ADB'deki adı (/storage/1234-ABCD) MTP'nin birim kimliğinde olabilir; yoksa sırayla.
                let volume = s.pointee.VolumeIdentifier.map { String(cString: $0) } ?? ""
                let card = volume.range(of: "[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}", options: .regularExpression).map { String(volume[$0]) }
                cards += 1
                storages.append(("/storage/" + (card ?? "sdcard\(cards)"), s.pointee.id, name, used))
            }
            storage = s.pointee.next
        }
        // Ekran kilitliyken ve "Yalnızca şarj" kipinde Android MTP'yi açık tutar ama depolamayı göstermez.
        if storages.isEmpty { throw FTPError.local(MTPText.locked) }
    }

    func release() {
        if let device, let library = MTPLibrary.shared { library.releaseDevice(device) }
        device = nil
        objects = [:]
        storages = []
    }

    /// Bağlantı koptuysa oturum bırakılır; bir sonraki çağrı yeniden açar.
    func failure(_ library: MTPLibrary, _ device: MTPLibrary.Device, _ fallback: String) -> FTPError {
        var texts: [String] = []
        var gone = false
        var item = library.errorStack(device)
        while let error = item {
            if error.pointee.errornumber == LIBMTP_ERROR_USB_LAYER || error.pointee.errornumber == LIBMTP_ERROR_NO_DEVICE_ATTACHED { gone = true }
            if let text = error.pointee.error_text { texts.append(String(cString: text)) }
            item = error.pointee.next
        }
        library.clearErrorStack(device)
        if gone {
            release()
            return .connectionFailed(MTPText.notConnected)
        }
        if RemoteSessions.isDebugRun, !texts.isEmpty { FileHandle.standardError.write(Data("MTP: \(texts.joined(separator: " | "))\n".utf8)) }
        return .local(fallback)
    }

    /// Klasörün içi; sanal üst klasörler (/, /storage, /storage/emulated) depolama yerlerinden üretilir.
    func children(_ path: String, _ library: MTPLibrary, _ device: MTPLibrary.Device) throws -> [(String, Entry)] {
        let clean = RemoteURL.clean(path)
        if let virtual = virtualChildren(clean) { return virtual.map { ($0, Entry(id: 0, storage: 0, isDirectory: true, size: 0, modified: .distantPast)) } }
        guard let (storage, parent) = try folder(clean, library, device) else { throw FTPError.local(MTPText.noSuchItem) }
        guard let list = library.filesAndFolders(device, storage, parent) else {
            // Boş klasör de nil döner; hata yığını doluysa gerçek hatadır.
            if library.errorStack(device) != nil { throw failure(library, device, MTPText.listFailed) }
            // Dolu depolamanın kökü boş görünüyorsa telefon "Telefon verilerine erişime izin verilsin mi?" onayını bekliyor:
            // Android onaydan önce depolamayı gösterir ama içini göstermez.
            if let storage = storages.first(where: { $0.root == clean }), storage.used > 100_000_000 {
                throw FTPError.local(MTPText.allowAccess)
            }
            return []
        }
        var result: [(String, Entry)] = []
        var file: MTPLibrary.File? = list
        while let f = file {
            let name = f.pointee.filename.map { String(cString: $0).precomposedStringWithCanonicalMapping } ?? ""
            let entry = Entry(id: f.pointee.item_id, storage: f.pointee.storage_id, isDirectory: f.pointee.filetype == LIBMTP_FILETYPE_FOLDER,
                              size: Int64(clamping: f.pointee.filesize), modified: Date(timeIntervalSince1970: TimeInterval(f.pointee.modificationdate)))
            if !name.isEmpty {
                result.append((name, entry))
                objects[RemotePath.join(clean, name)] = entry
            }
            let next = f.pointee.next
            library.destroyFile(f)
            file = next
        }
        return result
    }

    private func virtualChildren(_ path: String) -> [String]? {
        func names(under prefix: String) -> [String] {
            var seen: [String] = []
            for root in storages.map(\.root) where root.hasPrefix(prefix + "/") || prefix == "/" {
                let rest = root.dropFirst(prefix == "/" ? 1 : prefix.count + 1)
                if let first = rest.split(separator: "/").first.map(String.init), !seen.contains(first) { seen.append(first) }
            }
            return seen
        }
        if storages.contains(where: { $0.root == path }) { return nil }
        if path == "/" || storages.contains(where: { $0.root.hasPrefix(path + "/") }) { return names(under: path) }
        return nil
    }

    /// Klasörün depolama ve nesne numarası (depolamanın kökü: LIBMTP_FILES_AND_FOLDERS_ROOT).
    func folder(_ path: String, _ library: MTPLibrary, _ device: MTPLibrary.Device) throws -> (UInt32, UInt32)? {
        let clean = RemoteURL.clean(path)
        if let storage = storages.first(where: { $0.root == clean }) { return (storage.id, 0xFFFF_FFFF) }
        guard let entry = try lookup(clean, library, device), entry.isDirectory else { return nil }
        return (entry.storage, entry.id)
    }

    /// Yoldaki öğe; bilinmiyorsa üst klasör listelenip öğrenilir.
    func lookup(_ path: String, _ library: MTPLibrary, _ device: MTPLibrary.Device) throws -> Entry? {
        let clean = RemoteURL.clean(path)
        if let entry = objects[clean] { return entry }
        guard storages.contains(where: { clean.hasPrefix($0.root + "/") }) else { return nil }
        let parent = RemotePath.parent(clean)
        _ = try children(parent, library, device)
        return objects[clean]
    }

    func forget(_ path: String) {
        let clean = RemoteURL.clean(path)
        objects = objects.filter { $0.key != clean && !$0.key.hasPrefix(clean + "/") }
    }

    func remember(_ path: String, _ entry: Entry) { objects[RemoteURL.clean(path)] = entry }

    static func identifier(_ serial: String) -> String { ADB.identifier(serial) }

    /// Telefonun kendi küçük resmi (fotoğraf ve videolarda Android hazırlar; JPEG). İstenmiyorsa (hücre başka öğeye geçti)
    /// sırası gelince atlanır: klasör değişince eski istekler yenilerin önünü tıkamasın.
    func thumbnail(path: String, wanted: @escaping @Sendable () -> Bool) async -> Data? {
        let clean = RemoteURL.clean(path)
        return try? await run { session, library, device -> Data? in
            guard wanted(), let entry = try session.lookup(clean, library, device), !entry.isDirectory else { return nil }
            var data: UnsafeMutablePointer<UInt8>?
            var size: UInt32 = 0
            guard library.thumbnail(device, entry.id, &data, &size) == 0, let data, size > 0 else {
                library.clearErrorStack(device)   // küçük resmi olmayan dosya: hata değil
                return nil
            }
            defer { free(data) }
            return Data(bytes: data, count: Int(size))
        }
    }
}

/// Telefondaki fotoğraf ve videoların küçük resimleri (simge görünümleri). Telefon ADB ile açık olsa da USB'de MTP
/// arayüzü varsa oradan alınır; adresler iki yolda da aynıdır. Dosya indirilmez.
enum PhoneThumbnails {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var wanted: [String: Int] = [:]

    static func supports(_ url: URL) -> Bool {
        guard AndroidDevices.isAndroid(url), let type = UTType(filenameExtension: url.pathExtension) else { return false }
        return type.conforms(to: .image) || type.conforms(to: .movie)
    }

    /// MTP ile küçük resim alınabilecek telefonun kimliği.
    static func device(for url: URL) -> String? {
        guard MTPLibrary.shared != nil, let device = AndroidDevices.device(for: url), device.mtp != nil else { return nil }
        return device.id
    }

    @MainActor
    static func load(_ url: URL, device: String, completion: @escaping @MainActor (NSImage) -> Void) {
        let key = url.absoluteString
        lock.withLock { wanted[key, default: 0] += 1 }
        Task {
            let data = await MTPDevice.session(for: device).thumbnail(path: RemoteURL.path(of: url)) {
                lock.withLock { (wanted[key] ?? 0) > 0 }
            }
            let stillWanted = lock.withLock { () -> Bool in
                let count = wanted[key] ?? 0
                if count <= 1 { wanted[key] = nil } else { wanted[key] = count - 1 }
                return count > 0
            }
            guard stillWanted, let data, let image = NSImage(data: data) else { return }
            completion(image)
        }
    }

    /// Hücre başka öğeye geçti ya da havuza döndü.
    static func cancel(_ url: URL) {
        let key = url.absoluteString
        lock.withLock {
            let count = wanted[key] ?? 0
            if count <= 1 { wanted[key] = nil } else { wanted[key] = count - 1 }
        }
    }
}

/// Telefonla MTP üzerinden konuşan "istemci" (bkz. AndroidClient: aynı adresler, ADB ile).
final class MTPClient: RemoteClient, @unchecked Sendable {
    let config: FTPConfig
    let session: MTPDevice
    private let lock = NSLock()
    private var connected = false

    init(id: String) {
        session = MTPDevice.session(for: id)
        config = FTPConfig(host: id, serverProtocol: .ftp)
    }

    var isConnected: Bool { lock.withLock { connected } }
    var homeDirectory: String { AndroidDevices.internalStorage }

    func connect() async throws {
        _ = try await session.run { _, _, _ in true }
        lock.withLock { connected = true }
    }

    func disconnect() async { lock.withLock { connected = false } }

    func list(_ path: String) async throws -> (path: String, files: [RemoteFile]) {
        let clean = RemoteURL.clean(path)
        let files = try await session.run { session, library, device in
            try session.children(clean, library, device).map { name, entry in
                RemoteFile(name: name, isDirectory: entry.isDirectory, size: entry.size, modified: entry.modified)
            }
        }
        return (clean, files)
    }

    func size(_ path: String) async throws -> Int64? {
        try await session.run { session, library, device in try session.lookup(path, library, device)?.size }
    }

    func modified(_ path: String) async throws -> Date? {
        try await session.run { session, library, device in try session.lookup(path, library, device)?.modified }
    }

    func makeDirectory(_ path: String) async throws {
        let clean = RemoteURL.clean(path)
        try await session.run { session, library, device in
            if let existing = try session.lookup(clean, library, device) {
                if existing.isDirectory { return }
                throw FTPError.local(String(localized: "Bu adda bir öğe zaten var.", bundle: .live))
            }
            guard let (storage, parent) = try session.folder(RemotePath.parent(clean), library, device) else {
                throw FTPError.local(MTPText.noSuchItem)
            }
            let name = strdup(RemotePath.name(clean).precomposedStringWithCanonicalMapping)
            defer { free(name) }
            let id = library.createFolder(device, name, parent, storage)
            guard id != 0 else { throw session.failure(library, device, MTPText.createFailed) }
            session.remember(clean, MTPDevice.Entry(id: id, storage: storage, isDirectory: true, size: 0, modified: Date()))
        }
    }

    func deleteFile(_ path: String) async throws { try await delete(path, recursive: false, directory: false) }

    func removeDirectory(_ path: String, recursive: Bool) async throws { try await delete(path, recursive: recursive, directory: true) }

    private func delete(_ path: String, recursive: Bool, directory: Bool) async throws {
        let clean = RemoteURL.clean(path)
        try await session.run { session, library, device in
            guard let entry = try session.lookup(clean, library, device) else { throw FTPError.local(MTPText.noSuchItem) }
            if directory, !recursive, !(try session.children(clean, library, device)).isEmpty {
                throw FTPError.local(String(localized: "Klasör boş değil.", bundle: .live))
            }
            // Android klasörü içindekilerle birlikte siler.
            guard library.deleteObject(device, entry.id) == 0 else { throw session.failure(library, device, MTPText.deleteFailed) }
            session.forget(clean)
        }
    }

    func rename(_ from: String, to: String) async throws {
        let source = RemoteURL.clean(from), target = RemoteURL.clean(to)
        try await session.run { session, library, device in
            guard let entry = try session.lookup(source, library, device) else { throw FTPError.local(MTPText.noSuchItem) }
            if try session.lookup(target, library, device) != nil {
                throw FTPError.local(String(localized: "Bu adda bir öğe zaten var.", bundle: .live))
            }
            var storage = entry.storage
            if RemotePath.parent(source) != RemotePath.parent(target) {
                guard let (targetStorage, parent) = try session.folder(RemotePath.parent(target), library, device) else {
                    throw FTPError.local(MTPText.noSuchItem)
                }
                guard library.moveObject(device, entry.id, targetStorage, parent) == 0 else {
                    throw session.failure(library, device, MTPText.moveFailed)
                }
                storage = targetStorage
            }
            if RemotePath.name(source) != RemotePath.name(target) {
                guard let file = library.fileMetadata(device, entry.id) else { throw session.failure(library, device, MTPText.renameFailed) }
                defer { library.destroyFile(file) }
                guard library.setFileName(device, file, RemotePath.name(target).precomposedStringWithCanonicalMapping) == 0 else {
                    throw session.failure(library, device, MTPText.renameFailed)
                }
            }
            session.forget(source)
            session.forget(target)
            session.remember(target, MTPDevice.Entry(id: entry.id, storage: storage, isDirectory: entry.isDirectory, size: entry.size, modified: entry.modified))
        }
    }

    func chmod(_ path: String, mode: String) async throws {
        throw FTPError.local(String(localized: "Telefonda izinler değiştirilemez.", bundle: .live))
    }

    /// MTP'de Android tarih değiştirmeye izin vermez: telefona kopyalanan dosya kopyalandığı anın tarihini alır.
    func setModified(_ path: String, to date: Date) async throws -> Bool { false }

    func noop() async throws { _ = try await session.run { _, _, _ in true } }

    func download(_ remotePath: String, to localURL: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let box = TransferBox(progress)
        let clean = RemoteURL.clean(remotePath)
        let modified: Date? = try await withTaskCancellationHandler {
            try await session.run { session, library, device in
                guard let entry = try session.lookup(clean, library, device), !entry.isDirectory else { throw FTPError.local(MTPText.noSuchItem) }
                let context = Unmanaged.passUnretained(box).toOpaque()
                let result = library.getFileToFile(device, entry.id, localURL.path, TransferBox.callback, context)
                if box.isCancelled { throw CancellationError() }
                guard result == 0 else { throw session.failure(library, device, MTPText.downloadFailed) }
                return entry.modified
            }
        } onCancel: {
            box.cancel()
        }
        if Task.isCancelled || box.isCancelled {
            try? FileManager.default.removeItem(at: localURL)
            throw CancellationError()
        }
        // Telefondaki tarih korunur; izinler Mac'te alışılmış olanlar (libmtp dosyayı 0740 ile açar).
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: 0o644]
        if let modified, modified > Date(timeIntervalSince1970: 0) { attributes[.modificationDate] = modified }
        try? FileManager.default.setAttributes(attributes, ofItemAtPath: localURL.path)
    }

    func upload(_ localURL: URL, to remotePath: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let box = TransferBox(progress)
        let clean = RemoteURL.clean(remotePath)
        let size = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? NSNumber)?.uint64Value ?? 0
        try await withTaskCancellationHandler {
            try await session.run { session, library, device in
                guard let (storage, parent) = try session.folder(RemotePath.parent(clean), library, device) else {
                    throw FTPError.local(MTPText.noSuchItem)
                }
                // Aynı adla gönderilen dosya Android'de ikinci bir kopya olur: üzerine yazmak için önce eskisi silinir.
                if let existing = try session.lookup(clean, library, device), !existing.isDirectory {
                    guard library.deleteObject(device, existing.id) == 0 else { throw session.failure(library, device, MTPText.deleteFailed) }
                    session.forget(clean)
                }
                guard let file = library.newFile() else { throw FTPError.local(MTPText.uploadFailed) }
                defer { library.destroyFile(file) }   // dosya adını da bırakır
                file.pointee.filename = strdup(RemotePath.name(clean).precomposedStringWithCanonicalMapping)
                file.pointee.filesize = size
                file.pointee.filetype = LIBMTP_FILETYPE_UNKNOWN
                file.pointee.parent_id = parent
                file.pointee.storage_id = storage
                let context = Unmanaged.passUnretained(box).toOpaque()
                let result = library.sendFileFromFile(device, localURL.path, file, TransferBox.callback, context)
                if box.isCancelled {
                    if file.pointee.item_id != 0 { _ = library.deleteObject(device, file.pointee.item_id) }   // yarım dosya kalmasın
                    throw CancellationError()
                }
                guard result == 0 else { throw session.failure(library, device, MTPText.uploadFailed) }
                session.remember(clean, MTPDevice.Entry(id: file.pointee.item_id, storage: storage, isDirectory: false,
                                                        size: Int64(size), modified: Date()))
            }
        } onCancel: {
            box.cancel()
        }
        progress(Int64(size))
    }
}

/// Aktarımın ilerleme bildirimi ve iptali (libmtp'nin C geri çağrısı için).
private final class TransferBox: @unchecked Sendable {
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var cancelled = false
    private var last = Date.distantPast

    init(_ progress: @escaping @Sendable (Int64) -> Void) { self.progress = progress }

    var isCancelled: Bool { lock.withLock { cancelled } }
    func cancel() { lock.withLock { cancelled = true } }

    func report(_ sent: UInt64, total: UInt64) {
        // Arayüz saniyede en çok on kez güncellenir.
        let now = Date()
        guard sent == total || now.timeIntervalSince(last) > 0.1 else { return }
        last = now
        progress(Int64(clamping: sent))
    }

    /// Sıfırdan farklı dönüş aktarımı durdurur.
    static let callback: MTPLibrary.Progress = { sent, total, context in
        guard let context else { return 0 }
        let box = Unmanaged<TransferBox>.fromOpaque(context).takeUnretainedValue()
        box.report(sent, total: total)
        return box.isCancelled ? 1 : 0
    }
}

enum MTPText {
    static var libraryMissing: String { String(localized: "MTP kitaplığı yüklenemedi; uygulamayı yeniden kurun.", bundle: .live) }
    static var notConnected: String {
        String(localized: "Telefon bağlı değil. Kabloyu ve telefondaki USB tercihinde “Dosya aktarımı”nın seçili olduğunu denetleyin.", bundle: .live)
    }
    static var busy: String {
        String(localized: "Telefon başka bir uygulamada açık (Android File Transfer, OpenMTP, Görüntü Yakalama gibi). O uygulamayı kapatıp yeniden deneyin.", bundle: .live)
    }
    static var locked: String { String(localized: "Telefon dosyalarını göstermiyor. Telefonun kilidini açın ve telefondaki USB bildiriminden “Dosya aktarımı”nı seçin, sonra Yenile (F5).", bundle: .live) }
    static var allowAccess: String {
        String(localized: "Telefonda “Telefon verilerine erişime izin verilsin mi?” sorusunu onaylayın, sonra Yenile (F5).", bundle: .live)
    }
    static var chooseFileTransfer: String {
        String(localized: "Telefon yalnızca şarj oluyor. Telefondaki USB bildirimine dokunup “Dosya aktarımı”nı seçin.", bundle: .live)
    }
    static var noSuchItem: String { String(localized: "Telefonda böyle bir dosya ya da klasör yok.", bundle: .live) }
    static var listFailed: String { String(localized: "Telefondaki klasör okunamadı.", bundle: .live) }
    static var createFailed: String { String(localized: "Telefonda klasör oluşturulamadı.", bundle: .live) }
    static var deleteFailed: String { String(localized: "Telefonda silinemedi.", bundle: .live) }
    static var moveFailed: String { String(localized: "Telefonda taşınamadı.", bundle: .live) }
    static var renameFailed: String { String(localized: "Telefonda yeniden adlandırılamadı.", bundle: .live) }
    static var downloadFailed: String { String(localized: "Dosya telefondan alınamadı.", bundle: .live) }
    static var uploadFailed: String { String(localized: "Dosya telefona gönderilemedi.", bundle: .live) }
}
