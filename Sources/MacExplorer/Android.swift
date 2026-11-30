import AppKit
import FTPKit
import IOKit
import MacExplorerCore

/// USB'den bağlı Android telefonlar (ADB ile). Telefonda Geliştirici seçenekleri ▸ USB hata ayıklama açık olmalı, Mac'te
/// `adb` kurulu olmalı (Android SDK Platform-Tools; ör. `brew install android-platform-tools`). Google'ın lisansı aracı
/// uygulamayla dağıtmaya izin vermediği için uygulamaya eklenmez.
///
/// Telefon, uzak klasör altyapısına bir "sunucu" olarak bağlanır (`android://Telefon adı@kimlik/storage/emulated/0`):
/// gezinme, iki yönlü kopyalama ve taşıma, silme, yeniden adlandırma oradan gelir. Kimlik telefonun seri numarasından
/// türetilir; aynı telefon USB'den ve Wi-Fi'den görünse de tek satırdır.
@MainActor
enum AndroidDevices {
    nonisolated static let scheme = "android"
    /// Telefon takıldı, çıkarıldı ya da durumu değişti.
    static let didChange = Notification.Name("AndroidDevicesDidChange")
    /// Telefonun dahili depolaması (Windows'taki "Dahili depolama").
    nonisolated static let internalStorage = "/storage/emulated/0"

    struct Device: Equatable, Sendable {
        let id: String
        let serial: String       // adb'nin seri adı (USB'de seri numarası, Wi-Fi'de ip:port)
        let name: String
        let state: String        // device, unauthorized, offline…
        var isReady: Bool { state == "device" }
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

    // MARK: Algılama

    nonisolated(unsafe) private static var port: IONotificationPortRef?
    private static var pending: Task<Void, Never>?
    private static var polling: Task<Void, Never>?

    /// USB'ye ADB arayüzü olan bir aygıt takılınca / çıkarılınca listeyi yeniler. adb yoksa hiçbir şey yapmaz;
    /// telefon takılı değilse adb hiç çalıştırılmaz.
    static func start() {
        guard port == nil, ADB.path != nil else { return }
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        CFRunLoopAddSource(CFRunLoopGetMain(), IONotificationPortGetRunLoopSource(port).takeUnretainedValue(), .commonModes)
        var found = 0
        for type in [kIOFirstMatchNotification, kIOTerminatedNotification] {
            // ADB arayüzü: sınıf 0xFF, alt sınıf 0x42, protokol 1. Üreticiye özel sınıfta (0xFF) USB eşleştirmesi bu
            // alanları üretici kimliği olmadan dikkate almaz; IOPropertyMatch ile özellik özellik karşılaştırılır.
            let match = IOServiceMatching("IOUSBHostInterface") as NSMutableDictionary
            match[kIOPropertyMatchKey] = ["bInterfaceClass": 255, "bInterfaceSubClass": 66, "bInterfaceProtocol": 1]
            var iterator: io_iterator_t = 0
            let result = IOServiceAddMatchingNotification(port, type, match, { _, iterator in
                if AndroidDevices.drain(iterator) > 0 {
                    Task { @MainActor in AndroidDevices.scheduleRefresh() }
                }
            }, nil, &iterator)
            guard result == KERN_SUCCESS else { continue }
            let count = drain(iterator)   // var olanlar; ayrıca bildirimi kurar
            if type == kIOFirstMatchNotification { found = count }
        }
        if found > 0 { scheduleRefresh(after: 0) }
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
        let list = await Task.detached { await ADB.listDevices() }.value
        let old = registry.all
        registry.replace(list)
        if list != old {
            // Çıkarılan telefonun oturumu kapanır.
            for device in old where !list.contains(where: { $0.id == device.id && $0.isReady }) {
                if let base = base(for: device) { RemoteSessions.disconnect(base) }
            }
            NotificationCenter.default.post(name: didChange, object: nil)
        }
        // Telefonda "USB hata ayıklamaya izin ver" onayı beklenirken USB'de bir şey değişmez: onay gelene dek sorulur.
        if list.contains(where: { !$0.isReady }) {
            guard polling == nil else { return }
            polling = Task {
                for _ in 0..<90 {
                    try? await Task.sleep(for: .seconds(2))
                    if Task.isCancelled { break }
                    await refresh()
                    if !registry.all.contains(where: { !$0.isReady }) { break }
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

    /// `adb devices`: hazır telefonların seri numarası ve adı da sorulur. USB ile Wi-Fi'deki aynı telefon birleşir (USB öncelikli).
    static func listDevices() async -> [AndroidDevices.Device] {
        guard let result = try? await run(["devices"]), result.status == 0 else { return [] }
        var found: [AndroidDevices.Device] = []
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
            found.append(AndroidDevices.Device(id: identifier(id), serial: serial, name: name, state: state))
        }
        var unique: [AndroidDevices.Device] = []
        for device in found {
            if let index = unique.firstIndex(where: { $0.id == device.id }) {
                let current = unique[index]
                let better = (device.isReady && !current.isReady) || (device.isReady == current.isReady && current.serial.contains(":") && !device.serial.contains(":"))
                if better { unique[index] = device }
            } else {
                unique.append(device)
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
        guard device.isReady else {
            throw FTPError.local(device.state == "unauthorized" ? Android.unauthorized : Android.notReady)
        }
        return device.serial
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
                guard let device = AndroidDevices.registry.device(id), device.isReady else { continue }
                for chunk in stride(from: 0, to: paths.count, by: 40).map({ Array(paths[$0..<min($0 + 40, paths.count)]) }) {
                    let command = chunk.map {
                        "am broadcast -a android.intent.action.MEDIA_SCANNER_SCAN_FILE -d \(Android.quote(URL(fileURLWithPath: $0).absoluteString)) >/dev/null 2>&1"
                    }.joined(separator: "; ")
                    _ = try? await ADB.shell(device.serial, command)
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
