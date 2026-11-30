import CMTP
import Foundation

/// libmtp (Android telefonlara MTP ile erişim), uygulamanın içindeki Contents/Frameworks/libmtp.9.dylib'den çalışırken
/// yüklenir. Derlemeye bağlanmaz: `swift build`, testler ve dizgi denetimi kitaplık olmadan da çalışır; kitaplık yoksa
/// (geliştirme kopyası, bozuk paket) yalnızca MTP kullanılamaz. Kitaplıklar scripts/build_libmtp.sh ile derlenir.
///
/// libmtp iş parçacığı güvenli değildir ve bir telefona aynı anda tek oturum açılabilir: çağrılar tek bir sırada yapılmalı
/// (bkz. MTPDevice).
final class MTPLibrary: @unchecked Sendable {
    typealias Device = UnsafeMutablePointer<LIBMTP_mtpdevice_t>
    typealias File = UnsafeMutablePointer<LIBMTP_file_t>
    typealias Progress = @convention(c) (UInt64, UInt64, UnsafeRawPointer?) -> Int32

    let initialize: @convention(c) () -> Void
    let setDebug: @convention(c) (Int32) -> Void
    let detectRawDevices: @convention(c) (UnsafeMutablePointer<UnsafeMutablePointer<LIBMTP_raw_device_t>?>?, UnsafeMutablePointer<Int32>?) -> LIBMTP_error_number_t
    let openRawDevice: @convention(c) (UnsafeMutablePointer<LIBMTP_raw_device_t>?) -> Device?
    let releaseDevice: @convention(c) (Device?) -> Void
    let friendlyName: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>?
    let modelName: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>?
    let serialNumber: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>?
    let getStorage: @convention(c) (Device?, Int32) -> Int32
    let filesAndFolders: @convention(c) (Device?, UInt32, UInt32) -> File?
    let fileMetadata: @convention(c) (Device?, UInt32) -> File?
    let getFileToFile: @convention(c) (Device?, UInt32, UnsafePointer<CChar>?, Progress?, UnsafeRawPointer?) -> Int32
    let sendFileFromFile: @convention(c) (Device?, UnsafePointer<CChar>?, File?, Progress?, UnsafeRawPointer?) -> Int32
    let setFileName: @convention(c) (Device?, File?, UnsafePointer<CChar>?) -> Int32
    let createFolder: @convention(c) (Device?, UnsafeMutablePointer<CChar>?, UInt32, UInt32) -> UInt32
    let deleteObject: @convention(c) (Device?, UInt32) -> Int32
    let moveObject: @convention(c) (Device?, UInt32, UInt32, UInt32) -> Int32
    let newFile: @convention(c) () -> File?
    let destroyFile: @convention(c) (File?) -> Void
    let errorStack: @convention(c) (Device?) -> UnsafeMutablePointer<LIBMTP_error_t>?
    let clearErrorStack: @convention(c) (Device?) -> Void
    let thumbnail: @convention(c) (Device?, UInt32, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<UInt32>?) -> Int32

    /// Yüklenen kitaplık; yoksa nil (MTP kullanılamaz).
    static let shared: MTPLibrary? = {
        guard let handle = candidates.lazy.compactMap({ dlopen($0, RTLD_NOW | RTLD_LOCAL) }).first else { return nil }
        let library = MTPLibrary(handle)
        library?.initialize()
        return library
    }()

    /// Paketteki kitaplık; geliştirme denemelerinde (MACEXPLORER_SNAPSHOT) MACEXPLORER_LIBMTP ile başka bir yol da verilebilir.
    private static var candidates: [String] {
        var paths: [String] = []
        if RemoteSessions.isDebugRun, let path = ProcessInfo.processInfo.environment["MACEXPLORER_LIBMTP"] { paths.append(path) }
        if let frameworks = Bundle.main.privateFrameworksURL { paths.append(frameworks.appendingPathComponent("libmtp.9.dylib").path) }
        return paths
    }

    private init?(_ handle: UnsafeMutableRawPointer) {
        func symbol<T>(_ name: String) -> T? {
            guard let pointer = dlsym(handle, name) else { return nil }
            return unsafeBitCast(pointer, to: T.self)
        }
        guard let initialize: @convention(c) () -> Void = symbol("LIBMTP_Init"),
              let setDebug: @convention(c) (Int32) -> Void = symbol("LIBMTP_Set_Debug"),
              let detectRawDevices: @convention(c) (UnsafeMutablePointer<UnsafeMutablePointer<LIBMTP_raw_device_t>?>?, UnsafeMutablePointer<Int32>?) -> LIBMTP_error_number_t = symbol("LIBMTP_Detect_Raw_Devices"),
              let openRawDevice: @convention(c) (UnsafeMutablePointer<LIBMTP_raw_device_t>?) -> Device? = symbol("LIBMTP_Open_Raw_Device_Uncached"),
              let releaseDevice: @convention(c) (Device?) -> Void = symbol("LIBMTP_Release_Device"),
              let friendlyName: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>? = symbol("LIBMTP_Get_Friendlyname"),
              let modelName: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>? = symbol("LIBMTP_Get_Modelname"),
              let serialNumber: @convention(c) (Device?) -> UnsafeMutablePointer<CChar>? = symbol("LIBMTP_Get_Serialnumber"),
              let getStorage: @convention(c) (Device?, Int32) -> Int32 = symbol("LIBMTP_Get_Storage"),
              let filesAndFolders: @convention(c) (Device?, UInt32, UInt32) -> File? = symbol("LIBMTP_Get_Files_And_Folders"),
              let fileMetadata: @convention(c) (Device?, UInt32) -> File? = symbol("LIBMTP_Get_Filemetadata"),
              let getFileToFile: @convention(c) (Device?, UInt32, UnsafePointer<CChar>?, Progress?, UnsafeRawPointer?) -> Int32 = symbol("LIBMTP_Get_File_To_File"),
              let sendFileFromFile: @convention(c) (Device?, UnsafePointer<CChar>?, File?, Progress?, UnsafeRawPointer?) -> Int32 = symbol("LIBMTP_Send_File_From_File"),
              let setFileName: @convention(c) (Device?, File?, UnsafePointer<CChar>?) -> Int32 = symbol("LIBMTP_Set_File_Name"),
              let createFolder: @convention(c) (Device?, UnsafeMutablePointer<CChar>?, UInt32, UInt32) -> UInt32 = symbol("LIBMTP_Create_Folder"),
              let deleteObject: @convention(c) (Device?, UInt32) -> Int32 = symbol("LIBMTP_Delete_Object"),
              let moveObject: @convention(c) (Device?, UInt32, UInt32, UInt32) -> Int32 = symbol("LIBMTP_Move_Object"),
              let newFile: @convention(c) () -> File? = symbol("LIBMTP_new_file_t"),
              let destroyFile: @convention(c) (File?) -> Void = symbol("LIBMTP_destroy_file_t"),
              let errorStack: @convention(c) (Device?) -> UnsafeMutablePointer<LIBMTP_error_t>? = symbol("LIBMTP_Get_Errorstack"),
              let clearErrorStack: @convention(c) (Device?) -> Void = symbol("LIBMTP_Clear_Errorstack"),
              let thumbnail: @convention(c) (Device?, UInt32, UnsafeMutablePointer<UnsafeMutablePointer<UInt8>?>?, UnsafeMutablePointer<UInt32>?) -> Int32 = symbol("LIBMTP_Get_Thumbnail")
        else { return nil }
        self.initialize = initialize
        self.setDebug = setDebug
        self.detectRawDevices = detectRawDevices
        self.openRawDevice = openRawDevice
        self.releaseDevice = releaseDevice
        self.friendlyName = friendlyName
        self.modelName = modelName
        self.serialNumber = serialNumber
        self.getStorage = getStorage
        self.filesAndFolders = filesAndFolders
        self.fileMetadata = fileMetadata
        self.getFileToFile = getFileToFile
        self.sendFileFromFile = sendFileFromFile
        self.setFileName = setFileName
        self.createFolder = createFolder
        self.deleteObject = deleteObject
        self.moveObject = moveObject
        self.newFile = newFile
        self.destroyFile = destroyFile
        self.errorStack = errorStack
        self.clearErrorStack = clearErrorStack
        self.thumbnail = thumbnail
    }

    /// Bağlı MTP aygıtlarının seri numarası ve adı (aygıtı kısa süre açar; oturumu açık olan aygıt "meşgul" görünür).
    func discover() -> [(serial: String, name: String)] {
        var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
        var count: Int32 = 0
        guard detectRawDevices(&raw, &count) == LIBMTP_ERROR_NONE, let raw else { return [] }
        defer { free(raw) }
        var found: [(String, String)] = []
        for index in 0..<Int(count) {
            guard let device = openRawDevice(raw + index) else { continue }
            defer { releaseDevice(device) }
            func text(_ value: UnsafeMutablePointer<CChar>?) -> String {
                guard let value else { return "" }
                defer { free(value) }
                return String(cString: value)
            }
            let serial = text(serialNumber(device))
            let name = [text(friendlyName(device)), text(modelName(device))].first { !$0.isEmpty } ?? "Android"
            found.append((serial, name))
        }
        return found
    }

    /// Geliştirme denemesi: bağlı MTP aygıtları, adları ve depolama alanları.
    func debugSummary() -> [String] {
        var raw: UnsafeMutablePointer<LIBMTP_raw_device_t>?
        var count: Int32 = 0
        guard detectRawDevices(&raw, &count) == LIBMTP_ERROR_NONE, let raw else { return ["MTP aygıtı yok"] }
        defer { free(raw) }
        var lines: [String] = []
        for index in 0..<Int(count) {
            let entry = raw[index]
            let vendor = entry.device_entry.vendor.map { String(cString: $0) } ?? "?"
            guard let device = openRawDevice(raw + index) else {
                lines.append("\(vendor): açılamadı (başka uygulama tutuyor olabilir)")
                continue
            }
            defer { releaseDevice(device) }
            func text(_ value: UnsafeMutablePointer<CChar>?) -> String {
                guard let value else { return "-" }
                defer { free(value) }
                return String(cString: value)
            }
            let name = text(friendlyName(device)), model = text(modelName(device))
            _ = getStorage(device, 0)
            var storages: [String] = []
            var storage = device.pointee.storage
            while let s = storage {
                let title = s.pointee.StorageDescription.map { String(cString: $0) } ?? "?"
                storages.append("\(title) \(s.pointee.FreeSpaceInBytes >> 30)/\(s.pointee.MaxCapacity >> 30) GB")
                storage = s.pointee.next
            }
            lines.append("\(vendor) \(model) “\(name)” depolama: \(storages.isEmpty ? "yok (kilitli?)" : storages.joined(separator: ", "))")
        }
        return lines
    }
}
