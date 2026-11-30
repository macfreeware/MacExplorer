import AppKit
import FTPKit
import IOKit
import MacExplorerCore

/// USB'den bağlı Android telefonlar. İki yolla erişilir:
/// - **MTP** (telefonda USB tercihi "Dosya aktarımı"): herkes için; uygulamanın içindeki libmtp ile (bkz. MTPClient).
/// - **ADB** (Geliştirici seçenekleri ▸ USB hata ayıklama açık, Mac'te `adb` kurulu): daha hızlı, tarihler korunur
///   (bkz. AndroidClient). `adb` Google'ın lisansı dağıtıma izin vermediği için uygulamaya eklenmez
///   (`brew install android-platform-tools`).
///
/// Telefon kenar çubuğunda tek satırdır (kimlik USB seri numarasından). Hangi yolun kullanılacağı telefon açılırken
/// seçilir (Ayarlar ▸ Genel ▸ Android telefon bağlantısı; varsayılan Otomatik: ADB hazırsa ADB, değilse MTP) ve telefon
/// çıkarılana dek değişmez. Telefon uzak klasör altyapısına bir "sunucu" olarak bağlanır
/// (`android://Telefon adı@kimlik/storage/emulated/0`); adresler iki yolda da aynıdır.
@MainActor
enum AndroidDevices {
    nonisolated static let scheme = "android"
    /// Telefon takıldı, çıkarıldı ya da durumu değişti.
    static let didChange = Notification.Name("AndroidDevicesDidChange")
    /// Telefonun dahili depolaması (Windows'taki "Dahili depolama").
    nonisolated static let internalStorage = "/storage/emulated/0"

    enum Transport: String, Sendable { case adb = "ADB", mtp = "MTP" }

    struct Device: Equatable, Sendable {
        let id: String
        let name: String
        /// adb'nin seri adı (USB'de seri numarası, Wi-Fi'de ip:port) ve durumu (device, unauthorized, offline…); adb'de yoksa nil.
        var adbSerial: String?
        var adbState: String?
        /// MTP arayüzünün USB konumu (libusb'nin veri yolu ve adresi); "Dosya aktarımı" seçili değilse nil.
        var mtp: MTPLocation?
        /// Android telefon ama ne MTP ne ADB açık ("Yalnızca şarj").
        var chargingOnly = false

        var adbReady: Bool { adbState == "device" && adbSerial != nil }
        /// Şu anki ayarla kullanılabilecek yol; nil ise telefon açılamaz (bkz. `problem`).
        var transport: Transport? {
            switch Preferences.androidConnection {
            case .adb: return adbReady ? .adb : nil
            case .mtp: return mtp != nil && MTPLibrary.shared != nil ? .mtp : nil
            case .automatic: return adbReady ? .adb : (mtp != nil && MTPLibrary.shared != nil ? .mtp : nil)
            }
        }
        var isReady: Bool { transport != nil }
        var state: String { transport?.rawValue ?? (adbState ?? (chargingOnly ? "charging" : "-")) }
    }

    struct MTPLocation: Equatable, Sendable {
        let bus: UInt32
        let address: UInt8
    }

    static var devices: [Device] { registry.all }

    nonisolated static func isAndroid(_ url: URL) -> Bool { url.scheme == scheme }

    static func base(for device: Device) -> URL? {
        RemoteURL.make(scheme: scheme, user: device.name, host: device.id, port: nil, path: "/")
    }

    /// Kenar çubuğundan açılan yer: dahili depolama.
    static func home(for device: Device) -> URL? {
        base(for: device).map { RemoteURL.replacingPath($0, with: internalStorage) }
    }

    nonisolated static func device(for url: URL) -> Device? {
        guard isAndroid(url), let host = url.host?.lowercased() else { return nil }
        return registry.device(host)
    }

    /// Açık oturumun yolu (durum çubuğu); oturum yoksa nil.
    static func activeTransport(for url: URL) -> Transport? {
        guard isAndroid(url), let host = url.host?.lowercased() else { return nil }
        return opened[host]
    }

    /// Telefon açılırken seçilen yol; telefon çıkarılınca ya da ayar değişince unutulur.
    private static var opened: [String: Transport] = [:]

    /// Oturumun istemcisi: telefon açılırken seçilen yolla. Telefon kullanılamıyorsa nil (neden: `problem`).
    static func factory(for device: Device) -> (() -> any RemoteClient)? {
        guard let transport = device.transport else { return nil }
        opened[device.id] = transport
        let id = device.id
        switch transport {
        case .adb: return { AndroidClient(id: id) }
        case .mtp: return { MTPClient(id: id) }
        }
    }

    /// Telefon neden açılamıyor: kullanıcıya ne yapacağı söylenir.
    static func problem(for url: URL) -> String {
        guard let device = device(for: url) else { return MTPText.notConnected }
        let wantsADB = Preferences.androidConnection == .adb
        if wantsADB || (Preferences.androidConnection == .automatic && device.mtp == nil && device.adbSerial != nil) {
            if ADB.path == nil { return Android.adbMissing }
            switch device.adbState {
            case "unauthorized": return Android.unauthorized
            case nil: return wantsADB ? Android.debuggingOff : MTPText.chooseFileTransfer
            default: return Android.notReady
            }
        }
        if device.mtp != nil, MTPLibrary.shared == nil { return MTPText.libraryMissing }
        return MTPText.chooseFileTransfer
    }

    /// Kenar çubuğunda adın yanında: telefon neden açılamıyor (kısa).
    static func hint(for device: Device) -> String? {
        guard !device.isReady else { return nil }
        if device.adbState == "unauthorized", Preferences.androidConnection != .mtp {
            return String(localized: "telefonda izin bekleniyor", bundle: .live)
        }
        if Preferences.androidConnection == .adb {
            return device.adbSerial == nil ? String(localized: "USB hata ayıklama kapalı", bundle: .live)
                                           : String(localized: "hazır değil", bundle: .live)
        }
        return String(localized: "“Dosya aktarımı”nı seçin", bundle: .live)
    }

    /// Ayarlar ▸ Android telefon bağlantısı değişti: açık telefon oturumları kapanır, bir sonraki açılış yeni yolla olur.
    static func connectionPreferenceChanged() {
        for device in devices {
            if let base = base(for: device) { RemoteSessions.disconnect(base) }
            MTPDevice.close(device.id)
        }
        opened = [:]
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    // MARK: Algılama

    nonisolated(unsafe) private static var port: IONotificationPortRef?
    private static var pending: Task<Void, Never>?
    private static var polling: Task<Void, Never>?
    /// Telefon adları (MTP'den adı okumak telefonu kısa süre açar; bir kez yeter).
    private static var names: [String: String] = [:]

    /// USB'ye bir aygıt takılınca / çıkarılınca telefon listesi yenilenir. Telefon takılı değilse adb hiç çalıştırılmaz.
    static func start() {
        guard port == nil, let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, type, IOServiceMatching("IOUSBHostDevice"), { _, iterator in
                if AndroidDevices.drain(iterator) > 0 {
                    Task { @MainActor in AndroidDevices.scheduleRefresh() }
                }
            }, nil, &iterator)
            if result == KERN_SUCCESS { _ = drain(iterator) }   // var olanlar; ayrıca bildirimi kurar
        }
        scheduleRefresh(after: 0)
    }

    nonisolated private static func drain(_ iterator: io_iterator_t) -> Int {
        var count = 0
        while case let service = IOIteratorNext(iterator), service != 0 {
            IOObjectRelease(service)
            count += 1
        }
        return count
    }

    /// Takılınca telefon birkaç saniye "offline" görünebilir; arka arkaya gelen bildirimler tek yenilemede birleşir.
    static func scheduleRefresh(after delay: Double = 0.8) {
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            await refresh()
        }
    }

    static func refresh() async {
        let usb = await Task.detached { USBPhones.scan() }.value
        // adb yalnızca ADB arayüzlü bir telefon takılıysa ya da adb'de daha önce telefon görüldüyse (Wi-Fi) sorulur.
        let askADB = ADB.path != nil && (usb.contains { $0.hasADB } || registry.all.contains { $0.adbSerial != nil })
        let adb = askADB ? await Task.detached { await ADB.listDevices() }.value : []

        var list: [Device] = []
        for phone in usb where phone.hasADB || phone.hasMTP || phone.isAndroid {
            let id = ADB.identifier(phone.serial)
            let entry = adb.first { $0.serial == phone.serial || $0.id == id }
            var device = Device(id: id, name: entry?.name ?? names[id] ?? phone.name, adbSerial: entry?.serial, adbState: entry?.state,
                                mtp: phone.hasMTP ? MTPLocation(bus: phone.bus, address: phone.address) : nil)
            device.chargingOnly = !phone.hasADB && !phone.hasMTP
            list.append(device)
        }
        // Yalnızca Wi-Fi'den bağlı telefonlar (adb connect).
        for entry in adb where !list.contains(where: { $0.id == entry.id || $0.adbSerial == entry.serial }) {
            list.append(Device(id: entry.id, name: entry.name, adbSerial: entry.serial, adbState: entry.state))
        }
        for device in list where device.adbReady { names[device.id] = device.name }

        // MTP'de adı bilinmeyen telefon: kısa süre açılıp adı okunur ("SAMSUNG_Android" yerine "Galaxy S9+").
        for (index, device) in list.enumerated() where names[device.id] == nil && device.mtp != nil && device.adbSerial == nil {
            if let name = await MTPDevice.session(for: device.id).friendlyName(at: device.mtp!) {
                names[device.id] = name
                list[index] = Device(id: device.id, name: name, adbSerial: device.adbSerial, adbState: device.adbState,
                                     mtp: device.mtp, chargingOnly: device.chargingOnly)
            }
        }

        let old = registry.all
        registry.replace(list)
        if list != old {
            for device in old {
                let now = list.first { $0.id == device.id }
                // Çıkarılan telefonun oturumu kapanır; açıkken kullandığı yol kalktıysa da (ör. USB tercihi değişti).
                let used = opened[device.id]
                let gone = now == nil || (used == .mtp && now?.mtp == nil) || (used == .adb && now?.adbReady != true)
                guard gone else { continue }
                if let base = base(for: device) { RemoteSessions.disconnect(base) }
                MTPDevice.close(device.id)
                opened[device.id] = nil
            }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
        // Telefonda "USB hata ayıklamaya izin ver" onayı beklenirken USB'de bir şey değişmez: onay gelene dek sorulur.
        if list.contains(where: { $0.adbSerial != nil && !$0.adbReady }) {
            guard polling == nil else { return }
            polling = Task {
                for _ in 0..<90 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { break }
                    await refresh()
                    if !registry.all.contains(where: { $0.adbSerial != nil && !$0.adbReady }) { break }
                }
                polling = nil
            }
        }
    }

    nonisolated static let registry = Registry()

    /// Telefon listesi; aktarımlar arka planda okuduğu için kilitli.
    final class Registry: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [Device] = []
        var all: [Device] { lock.withLock { list } }
        func replace(_ devices: [Device]) { lock.withLock { list = devices } }
        func device(_ id: String) -> Device? { lock.withLock { list.first { $0.id == id } } }
    }
}

/// USB'deki telefonlar (IOKit): seri numarası, adı, konumu ve hangi arayüzleri açık.
enum USBPhones {
    struct Phone: Sendable {
        let serial: String
        let name: String
        let bus: UInt32
        let address: UInt8
        let hasADB: Bool
        let hasMTP: Bool
        /// Arayüzü olmasa da Android telefon (yalnızca şarj kipi): bilinen üretici ve "Android" adı.
        let isAndroid: Bool
    }

    /// Android telefon üreten firmaların USB üretici kimlikleri (Google, Samsung, Xiaomi, Huawei, Motorola, OnePlus,
    /// OPPO/realme, vivo, LG, Sony, HTC, Lenovo, ZTE, Nokia/HMD, ASUS, Nothing).
    static let androidVendors: Set<Int> = [0x18D1, 0x04E8, 0x2717, 0x12D1, 0x22B8, 0x2A70, 0x22D9, 0x2D95, 0x1004, 0x0FCE,
                                           0x0BB4, 0x17EF, 0x19D2, 0x2E04, 0x0B05, 0x2970]

    static func scan() -> [Phone] {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var phones: [Phone] = []
        while case let device = IOIteratorNext(iterator), device != 0 {
            defer { IOObjectRelease(device) }
            func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
            }
            guard let serial = property(device, "USB Serial Number") as? String, !serial.isEmpty,
                  let location = property(device, "locationID") as? Int else { continue }
            let vendor = property(device, "idVendor") as? Int ?? 0
            let name = property(device, "USB Product Name") as? String ?? ""
            let address = property(device, "USB Address") as? Int ?? 0
            var hasADB = false, hasMTP = false
            var children: io_iterator_t = 0
            if IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &children) == KERN_SUCCESS {
                while case let child = IOIteratorNext(children), child != 0 {
                    defer { IOObjectRelease(child) }
                    guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0 else { continue }
                    let cls = property(child, "bInterfaceClass") as? Int ?? -1
                    let sub = property(child, "bInterfaceSubClass") as? Int ?? -1
                    let proto = property(child, "bInterfaceProtocol") as? Int ?? -1
                    let title = (property(child, "kUSBString") as? String ?? "").lowercased()
                    if cls == 0xFF && sub == 0x42 && proto == 1 { hasADB = true }
                    // Android'in MTP arayüzü üreticiye özel sınıfta ve adı "MTP" (PTP / "Görüntü aktarımı" sınıf 6'dır, dosyaları göstermez).
                    if title.contains("mtp") { hasMTP = true }
                }
                IOObjectRelease(children)
            }
            let isAndroid = hasADB || hasMTP || (androidVendors.contains(vendor) && name.lowercased().contains("android"))
            guard isAndroid else { continue }
            let pretty = name.replacingOccurrences(of: "_", with: " ")
            phones.append(Phone(serial: serial, name: pretty.isEmpty ? String(localized: "Android telefon", bundle: .live) : pretty,
                                bus: UInt32(location >> 24), address: UInt8(clamping: address), hasADB: hasADB, hasMTP: hasMTP,
                                isAndroid: isAndroid))
        }
        return phones
    }
}

/// `adb` aracını çalıştırır.
enum ADB {
    /// Kurulu adb: Homebrew, Android Studio'nun SDK'sı, ANDROID_HOME ya da PATH.
    static let path: String? = {
        let env = ProcessInfo.processInfo.environment
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = ["/opt/homebrew/bin/adb", "/usr/local/bin/adb", "\(home)/Library/Android/sdk/platform-tools/adb"]
        for key in ["ANDROID_HOME", "ANDROID_SDK_ROOT"] { if let sdk = env[key] { candidates.append("\(sdk)/platform-tools/adb") } }
        candidates += (env["PATH"] ?? "").split(separator: ":").map { "\($0)/adb" }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }()

    struct Result: Sendable {
        let status: Int32
        let output: Data
        let error: String
        var text: String { String(decoding: output, as: UTF8.self) }
    }

    /// adb'yi çalıştırır; görev iptal edilirse süreç sonlandırılır.
    ///
    /// Process (NSTask) kullanılmaz: argümanları dosya sistemi biçimine çevirip Türkçe harfleri ayrıştırır (ğ → g + ̆).
    /// Mac'in diski iki biçimi aynı sayar, Android saymaz: "EmekliSandığı.jpg" telefonda bulunamaz, telefona da farklı
    /// baytlarla yazılırdı. posix_spawn argümanları olduğu gibi (UTF-8, birleşik biçim) geçirir.
    static func run(_ arguments: [String]) async throws -> Result {
        guard let path else { throw FTPError.local(Android.adbMissing) }
        let log = RemoteSessions.isDebugRun && ProcessInfo.processInfo.environment["MACEXPLORER_ADB_LOG"] != nil
        let started = Date()

        var outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
        guard pipe(&outPipe) == 0 else { throw FTPError.local(String(cString: strerror(errno))) }
        guard pipe(&errPipe) == 0 else {
            close(outPipe[0]); close(outPipe[1])
            throw FTPError.local(String(cString: strerror(errno)))
        }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
        posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Yalnızca 0, 1, 2 geçer; uygulamanın diğer açık dosyaları adb'ye (ve başlatabileceği sunucuya) sızmaz.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        let argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0.precomposedStringWithCanonicalMapping) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, path, &actions, &attributes, argv, environ)
        close(outPipe[1])
        close(errPipe[1])
        guard spawned == 0 else {
            close(outPipe[0]); close(errPipe[0])
            throw FTPError.local(String(cString: strerror(spawned)))
        }
        let child = pid
        if log { print("adb ▸", child, arguments.joined(separator: " ")) }

        // Çıktı, her boru için ayrı bir okuyucuyla geldikçe toplanır (boru dolup adb beklemesin, sıra bozulmasın).
        // adb arka plan sunucusunu kendisi başlatırsa boruları o da tutar ve dosya sonu gelmez; okuyucular bu yüzden
        // süreç bittikten sonra en çok iki saniye beklenir.
        let collected = Collected()
        let readers = DispatchGroup()
        for (fd, isError) in [(outPipe[0], false), (errPipe[0], true)] {
            readers.enter()
            Thread.detachNewThread {
                var buffer = [UInt8](repeating: 0, count: 65536)
                while true {
                    let count = read(fd, &buffer, buffer.count)
                    if count > 0 { collected.append(Data(buffer[0..<count]), error: isError) } else if count == 0 || errno != EINTR { break }
                }
                close(fd)
                readers.leave()
            }
        }
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
                Thread.detachNewThread {
                    var status: Int32 = 0
                    while waitpid(child, &status, 0) == -1 && errno == EINTR {}
                    _ = readers.wait(timeout: .now() + 2)
                    let (output, error) = collected.value
                    // Çıkış kodu: normal bitişte WEXITSTATUS, sinyalle sonlandıysa -1.
                    let code: Int32 = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
                    cont.resume(returning: Result(status: code, output: output, error: String(decoding: error, as: UTF8.self)))
                }
            }
        } onCancel: {
            kill(child, SIGTERM)
        }
        if log { print("adb ◂", child, result.status, String(format: "%.2fs", Date().timeIntervalSince(started)),
                       result.status == 0 ? "" : result.error + result.text) }
        return result
    }

    private final class Collected: @unchecked Sendable {
        private let lock = NSLock()
        private var output = Data(), error = Data()
        func append(_ data: Data, error isError: Bool) {
            guard !data.isEmpty else { return }
            lock.withLock { if isError { error.append(data) } else { output.append(data) } }
        }
        var value: (Data, Data) { lock.withLock { (output, error) } }
    }

    /// Telefonda kabuk komutu (Android 7 ve sonrası çıkış kodunu da döndürür).
    static func shell(_ serial: String, _ command: String) async throws -> Result {
        try await run(["-s", serial, "shell", command])
    }

    struct Entry: Sendable {
        let id: String
        let serial: String
        let name: String
        let state: String
        var isReady: Bool { state == "device" }
    }

    /// `adb devices`: hazır telefonların seri numarası ve adı da sorulur. USB ile Wi-Fi'deki aynı telefon birleşir (USB öncelikli).
    static func listDevices() async -> [Entry] {
        guard let result = try? await run(["devices"]), result.status == 0 else { return [] }
        var found: [Entry] = []
        for line in result.text.split(whereSeparator: \.isNewline).dropFirst() {
            let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
            guard parts.count >= 2 else { continue }
            let serial = parts[0], state = parts[1]
            var id = serial, name = String(localized: "Android telefon", bundle: .live)
            if state == "device", let info = try? await shell(serial, "getprop ro.serialno; settings get global device_name; getprop ro.product.model") {
                let lines = info.text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
                if let s = lines.first, !s.isEmpty { id = s }
                let device = lines.count > 1 && lines[1] != "null" ? lines[1] : ""
                let model = lines.count > 2 ? lines[2].replacingOccurrences(of: "_", with: " ") : ""
                name = [device, model, name].first { !$0.isEmpty } ?? name
            }
            found.append(Entry(id: identifier(id), serial: serial, name: name, state: state))
        }
        var unique: [Entry] = []
        for entry in found {
            if let index = unique.firstIndex(where: { $0.id == entry.id }) {
                let current = unique[index]
                let better = (entry.isReady && !current.isReady) || (entry.isReady == current.isReady && current.serial.contains(":") && !entry.serial.contains(":"))
                if better { unique[index] = entry }
            } else {
                unique.append(entry)
            }
        }
        return unique
    }

    /// Adresin sunucu kısmına uygun kimlik: küçük harf, harf ve rakam.
    static func identifier(_ serial: String) -> String {
        "d" + String(serial.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
    }
}

/// Telefonla konuşan "istemci": listeleme `stat`, aktarım `adb pull` / `adb push` ile.
final class AndroidClient: RemoteClient, @unchecked Sendable {
    let id: String
    let config: FTPConfig
    private let lock = NSLock()
    private var connected = false

    init(id: String) {
        self.id = id
        config = FTPConfig(host: id, serverProtocol: .ftp)
    }

    var isConnected: Bool { lock.withLock { connected } }
    var homeDirectory: String { AndroidDevices.internalStorage }

    /// Telefonun şu anki adb seri adı (USB ile Wi-Fi arasında değişebilir).
    private func serial() throws -> String {
        guard let device = AndroidDevices.registry.device(id) else { throw FTPError.connectionFailed(Android.notConnected) }
        guard device.adbReady, let serial = device.adbSerial else {
            throw FTPError.local(device.adbState == "unauthorized" ? Android.unauthorized : Android.notReady)
        }
        return serial
    }

    func connect() async throws {
        let serial = try serial()
        let state = try await ADB.run(["-s", serial, "get-state"])
        guard state.status == 0 else { throw Android.error(state.error) }
        lock.withLock { connected = true }
    }

    func disconnect() async { lock.withLock { connected = false } }

    private func shell(_ command: String) async throws -> ADB.Result {
        let result = try await ADB.shell(try serial(), command)
        if Android.isDeviceGone(result.error) { lock.withLock { connected = false } }
        return result
    }

    /// Hata verirse çıktısıyla birlikte fırlatır.
    @discardableResult
    private func check(_ command: String) async throws -> ADB.Result {
        let result = try await shell(command)
        guard result.status == 0 else { throw Android.error(result.error.isEmpty ? result.text : result.error) }
        return result
    }

    func list(_ path: String) async throws -> (path: String, files: [RemoteFile]) {
        let clean = RemoteURL.clean(path)
        // Kök klasörler telefonda okunamaz (izin yok); depolama yerlerine giden yol gösterilir.
        if clean == "/" { return (clean, [RemoteFile(name: "storage", isDirectory: true)]) }
        if clean == "/storage/emulated" { return (clean, [RemoteFile(name: "0", isDirectory: true)]) }
        if clean == "/storage" {
            let result = try await shell("ls /storage")
            // Dahili depolama ve SD kartlar ("1234-ABCD"); "self", "enc_emulated" gibi erişilemeyenler atlanır.
            let cards = result.text.split(whereSeparator: \.isNewline).map(String.init)
                .filter { $0.range(of: "^[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}$", options: .regularExpression) != nil }
            return (clean, (["emulated"] + cards).map { RemoteFile(name: $0, isDirectory: true) })
        }
        let q = Android.quote(clean)
        // Tek stat çağrısı (dosya başına süreç açmak binlerce fotoğrafta çok yavaş). Eşleşmeyen kalıplar sessizce atlanır.
        let command = "cd \(q) || exit 3; stat -L -c '%F/%s/%Y/%n' -- * .[!.]* ..?* 2>/dev/null; echo '::links::'; find . -mindepth 1 -maxdepth 1 -type l 2>/dev/null"
        let result = try await shell(command)
        if result.status == 3 { throw Android.error(result.error) }
        let text = result.text
        let sections = text.components(separatedBy: "::links::")
        let links = Set((sections.count > 1 ? sections[1] : "").split(whereSeparator: \.isNewline).map { line -> String in
            let name = String(line)
            return name.hasPrefix("./") ? String(name.dropFirst(2)) : name
        })
        var files: [RemoteFile] = []
        for line in sections[0].split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "/", maxSplits: 3, omittingEmptySubsequences: false)
            guard parts.count == 4, !parts[3].isEmpty else { continue }
            let name = String(parts[3]).precomposedStringWithCanonicalMapping
            files.append(RemoteFile(name: name, isDirectory: parts[0] == "directory", isLink: links.contains(String(parts[3])),
                                    size: parts[0] == "directory" ? 0 : Int64(parts[1]) ?? 0,
                                    modified: Date(timeIntervalSince1970: TimeInterval(parts[2]) ?? 0), preciseTime: true))
        }
        return (clean, files)
    }

    private func stat(_ path: String) async throws -> (size: Int64, modified: Date)? {
        let result = try await shell("stat -L -c '%s/%Y' -- \(Android.quote(path))")
        if Android.isDeviceGone(result.error) { throw Android.error(result.error) }
        let parts = result.text.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "/")
        guard result.status == 0, parts.count == 2, let size = Int64(parts[0]), let time = TimeInterval(parts[1]) else { return nil }
        return (size, Date(timeIntervalSince1970: time))
    }

    func size(_ path: String) async throws -> Int64? { try await stat(path)?.size }
    func modified(_ path: String) async throws -> Date? { try await stat(path)?.modified }

    func makeDirectory(_ path: String) async throws { try await check("mkdir -p -- \(Android.quote(path))") }

    func deleteFile(_ path: String) async throws {
        try await check("rm -f -- \(Android.quote(path))")
        AndroidMedia.scan(id: id, path: path)
    }

    func removeDirectory(_ path: String, recursive: Bool) async throws {
        try await check(recursive ? "rm -rf -- \(Android.quote(path))" : "rmdir -- \(Android.quote(path))")
        AndroidMedia.scan(id: id, path: path)
    }

    func rename(_ from: String, to: String) async throws {
        let target = Android.quote(to)
        // mv var olanın üstüne yazar; Windows gibi reddedilir.
        let result = try await shell("[ -e \(target) ] && exit 17; mv -- \(Android.quote(from)) \(target)")
        if result.status == 17 { throw FTPError.local(String(localized: "Bu adda bir öğe zaten var.", bundle: .live)) }
        guard result.status == 0 else { throw Android.error(result.error) }
        AndroidMedia.scan(id: id, path: from)
        AndroidMedia.scan(id: id, path: to)
    }

    func chmod(_ path: String, mode: String) async throws {
        throw FTPError.local(String(localized: "Telefonda izinler değiştirilemez.", bundle: .live))
    }

    func setModified(_ path: String, to date: Date) async throws -> Bool {
        let q = Android.quote(path)
        let seconds = Int(date.timeIntervalSince1970)
        let iso = ISO8601DateFormatter().string(from: date)
        return (try? await shell("touch -m -d @\(seconds) -- \(q) 2>/dev/null || touch -m -d \(iso) -- \(q)"))?.status == 0
    }

    func noop() async throws {
        let result = try await ADB.run(["-s", try serial(), "get-state"])
        guard result.status == 0 else { throw Android.error(result.error) }
    }

    /// adb pull; ilerleme, inen dosyanın boyutundan okunur.
    func download(_ remotePath: String, to localURL: URL, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let serial = try serial()
        let watcher = Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if let size = try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64 { progress(size) }
            }
        }
        defer { watcher.cancel() }
        let result = try await ADB.run(["-s", serial, "pull", "-a", remotePath, localURL.path])
        if Task.isCancelled { try? FileManager.default.removeItem(at: localURL) }
        try Task.checkCancellation()
        guard result.status == 0 else {
            try? FileManager.default.removeItem(at: localURL)   // yarım dosya kalmasın
            throw Android.error(result.error.isEmpty ? result.text : result.error)
        }
        // -a tarihi korur ama telefonun izinlerini de getirir (rw-rw----); Mac'te alışılmış izinler verilir.
        try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: localURL.path)
        if let size = try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64 { progress(size) }
    }

    /// adb push (değiştirilme tarihi korunur); ilerleme, telefondaki dosyanın boyutundan okunur.
    func upload(_ localURL: URL, to remotePath: String, progress: @escaping @Sendable (Int64) -> Void) async throws {
        let serial = try serial()
        let total = (try? FileManager.default.attributesOfItem(atPath: localURL.path)[.size] as? Int64) ?? 0
        let quoted = Android.quote(remotePath)
        // Küçük dosyalarda boyut sorulmaz: sormak dosyanın kendisinden uzun sürer.
        let watcher = total < 8_000_000 ? nil : Task.detached {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(700))
                if let r = try? await ADB.shell(serial, "stat -c %s -- \(quoted) 2>/dev/null"),
                   let size = Int64(r.text.trimmingCharacters(in: .whitespacesAndNewlines)) { progress(min(size, total)) }
            }
        }
        defer { watcher?.cancel() }
        let result = try await ADB.run(["-s", serial, "push", localURL.path, remotePath])
        if Task.isCancelled { _ = try? await ADB.shell(serial, "rm -f -- \(quoted)") }
        try Task.checkCancellation()
        guard result.status == 0 else { throw Android.error(result.error.isEmpty ? result.text : result.error) }
        progress(total)
        AndroidMedia.scan(id: id, path: remotePath)
    }
}

/// Telefona eklenen ya da telefondan silinen fotoğraf ve videolar Galeri'de hemen görünsün diye medya taraması.
/// Çok dosyalık aktarımlarda istekler birikir, tek komutta gönderilir.
enum AndroidMedia {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var queued: [String: [String]] = [:]
    nonisolated(unsafe) private static var scheduled = false

    static func scan(id: String, path: String) {
        guard path.hasPrefix("/storage/") else { return }
        let start = lock.withLock { () -> Bool in
            queued[id, default: []].append(path)
            defer { scheduled = true }
            return !scheduled
        }
        guard start else { return }
        Task.detached {
            try? await Task.sleep(for: .seconds(1.5))
            let batch = lock.withLock { () -> [String: [String]] in
                defer { queued = [:]; scheduled = false }
                return queued
            }
            for (id, paths) in batch {
                guard let device = AndroidDevices.registry.device(id), device.adbReady, let serial = device.adbSerial else { continue }
                for chunk in stride(from: 0, to: paths.count, by: 40).map({ Array(paths[$0..<min($0 + 40, paths.count)]) }) {
                    let command = chunk.map {
                        "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(Android.quote(URL(fileURLWithPath: $0).absoluteString)) >/dev/null 2>&1"
                    }.joined(separator: "; ")
                    _ = try? await ADB.shell(serial, command)
                }
            }
        }
    }
}

/// Metinler ve hata çevirisi.
enum Android {
    static var adbMissing: String {
        String(localized: "Android telefona erişmek için adb gerekli. Terminalde: brew install android-platform-tools", bundle: .live)
    }
    static var notConnected: String {
        String(localized: "Telefon bağlı değil. USB kablosunu ve telefondaki USB hata ayıklama ayarını denetleyin.", bundle: .live)
    }
    static var unauthorized: String {
        String(localized: "Telefonda “USB hata ayıklamaya izin verilsin mi?” sorusunu onaylayın, sonra yeniden deneyin.", bundle: .live)
    }
    static var notReady: String { String(localized: "Telefon henüz hazır değil; birkaç saniye sonra yeniden deneyin.", bundle: .live) }
    static var debuggingOff: String {
        String(localized: "Ayarlar'da bağlantı yöntemi “Yalnızca ADB”: telefonda Geliştirici seçenekleri ▸ USB hata ayıklama açık olmalı. Açmak istemiyorsanız Ayarlar ▸ Genel ▸ Android telefon bağlantısı'nı Otomatik yapın.", bundle: .live)
    }

    /// Windows'taki gibi dahili depolamanın adı (sekme başlığı, kenar çubuğu).
    static var internalStorageName: String { String(localized: "Dahili depolama", bundle: .live) }

    static func quote(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'" }

    static func isDeviceGone(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("not found") && lower.contains("device") || lower.contains("no devices") || lower.contains("device offline")
    }

    static func error(_ message: String) -> FTPError {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if isDeviceGone(text) { return .connectionFailed(notConnected) }
        if text.contains("unauthorized") { return .local(unauthorized) }
        if text.contains("Permission denied") || text.contains("Operation not permitted") {
            return .local(String(localized: "Telefon bu konuma erişim izni vermiyor.", bundle: .live))
        }
        if text.contains("No such file") { return .local(String(localized: "Telefonda böyle bir dosya ya da klasör yok.", bundle: .live)) }
        if text.contains("No space left") { return .local(String(localized: "Telefonda yer kalmadı.", bundle: .live)) }
        if text.contains("Directory not empty") { return .local(String(localized: "Klasör boş değil.", bundle: .live)) }
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return .local(first.isEmpty ? String(localized: "Telefonla iletişim kurulamadı.", bundle: .live)
                                   : first.replacingOccurrences(of: "adb: error: ", with: ""))
    }
}
