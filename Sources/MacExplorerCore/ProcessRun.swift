import Foundation

extension Process {
    /// Süreci başlatır, bitmesini iş parçacığı tutmadan bekler ve standart hataya yazdıklarını döndürür. Görev iptal
    /// edilirse süreç sonlandırılır. `onPoll`, süreç sürdükçe aralıklarla çağrılır (ilerleme için); dönüşten sonra çağrılmaz.
    ///
    /// Bitiş `terminationHandler` ile öğrenilir: `waitUntilExit`, `run()` çağrısından başka bir iş parçacığında
    /// beklenirse çok çabuk biten sürecin haberini kaçırıp sonsuza dek bekleyebiliyor.
    public func runToEnd(polling interval: Duration = .milliseconds(200), onPoll: (@Sendable () -> Void)? = nil) async throws -> Data {
        let errors = Pipe()
        standardError = errors
        let exited = AsyncStream<Void>.makeStream()
        terminationHandler = { _ in exited.continuation.finish() }
        do { try run() } catch {
            terminationHandler = nil
            throw error
        }
        let poll = onPoll.map { onPoll in
            Task.detached {
                while (try? await Task.sleep(for: interval)) != nil { onPoll() }   // iptal edilince uyku hata verir
            }
        }
        let message = await withTaskCancellationHandler {
            // Süreç bitmeden okunur: çok hata yazan araç dolan boruda takılmasın.
            let message = await withCheckedContinuation { (cont: CheckedContinuation<Data, Never>) in
                DispatchQueue.global().async { cont.resume(returning: errors.fileHandleForReading.readDataToEndOfFile()) }
            }
            // İptal edilmiş görevde AsyncStream hemen biter; bitiş bu yüzden ayrı bir görevde beklenir.
            await Task.detached { for await _ in exited.stream {} }.value
            return message
        } onCancel: {
            if isRunning { terminate() }
        }
        poll?.cancel()
        await poll?.value
        return message
    }
}
