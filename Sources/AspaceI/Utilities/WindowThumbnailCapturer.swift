import CoreImage
import CoreMedia
import os
import ScreenCaptureKit

/// 任務管理側欄的即時縮圖：每個視窗一條 ScreenCaptureKit 串流，小尺寸、每秒幾格，被別的視窗蓋住也照樣拿得到畫面。
/// 需要「螢幕錄製」權限；沒有權限時不開串流，側欄只顯示平台圖示。
@MainActor
final class WindowThumbnailCapturer {
    /// 每秒幾格。縮圖只是讓人認得出是哪個視窗、看得到在跑，太高只是白耗電。
    private static let framesPerSecond: Int32 = 3
    private static let logger = Logger(subsystem: "com.huangyouci.AspaceI", category: "TaskMode")

    private var streams: [CGWindowID: (stream: SCStream, output: ThumbnailOutput, size: PixelSize)] = [:]
    private var pending: Set<CGWindowID> = []
    private let onFrame: (CGWindowID, CGImage) -> Void

    init(onFrame: @escaping (CGWindowID, CGImage) -> Void) {
        self.onFrame = onFrame
    }

    /// 開好還沒有串流的視窗，關掉已經不在清單裡的。`windows` 是各視窗現在的大小；
    /// 縮圖要的寬度或視窗的比例變了就改串流的設定，不改的話畫面會糊，或上下左右多出黑邊。
    func update(windows: [CGWindowID: CGSize], pixelWidth: Int) async {
        for id in streams.keys where windows[id] == nil {
            await stop(id)
        }
        for (id, entry) in streams {
            guard let window = windows[id] else { continue }
            let size = PixelSize(width: pixelWidth, window: window)
            guard size != entry.size else { continue }
            do {
                try await entry.stream.updateConfiguration(Self.configuration(size))
                streams[id]?.size = size
            } catch {
                Self.logger.notice("縮圖串流改不了大小，重開：\(error.localizedDescription, privacy: .public)")
                await stop(id)
            }
        }
        let missing = Set(windows.keys).subtracting(streams.keys).subtracting(pending)
        guard !missing.isEmpty else { return }
        pending.formUnion(missing)
        defer { pending.subtract(missing) }

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        } catch {
            Self.logger.error("取得視窗清單失敗：\(error.localizedDescription, privacy: .public)")
            return
        }
        for window in content.windows where missing.contains(window.windowID) {
            await start(window, pixelWidth: pixelWidth)
        }
    }

    func stopAll() async {
        for id in Array(streams.keys) {
            await stop(id)
        }
    }

    private struct PixelSize: Equatable {
        let width: Int
        let height: Int

        init(width: Int, window: CGSize) {
            self.width = width
            height = max(Int((CGFloat(width) * window.height / max(window.width, 1)).rounded()), 1)
        }
    }

    private static func configuration(_ size: PixelSize) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        configuration.width = size.width
        configuration.height = size.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: framesPerSecond)
        configuration.queueDepth = 3
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.scalesToFit = true
        configuration.preservesAspectRatio = true
        // 預設會連附屬的小視窗（提示、彈出選單）一起截，畫面要塞下兩個，主視窗就縮成一半（2026-12-28 五個視窗中四個這樣）。
        configuration.includeChildWindows = false
        return configuration
    }

    private func start(_ window: SCWindow, pixelWidth: Int) async {
        let id = window.windowID
        let size = PixelSize(width: pixelWidth, window: window.frame.size)
        let output = ThumbnailOutput(id: id) { [weak self] id, image in
            Task { @MainActor in self?.onFrame(id, image.value) }
        }
        // 螢幕睡眠等情況串流會自己停掉，不拿掉的話那格縮圖會永遠停在最後一張；拿掉後下一輪會重開。
        output.onStop = { [weak self] id in
            Task { @MainActor in self?.streamStopped(id) }
        }
        let stream = SCStream(filter: SCContentFilter(desktopIndependentWindow: window), configuration: Self.configuration(size), delegate: output)
        do {
            try stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: ThumbnailOutput.queue)
            try await stream.startCapture()
            streams[id] = (stream, output, size)
        } catch {
            Self.logger.error("縮圖串流開不起來：\(error.localizedDescription, privacy: .public)")
        }
    }

    private func streamStopped(_ id: CGWindowID) {
        guard streams.removeValue(forKey: id) != nil else { return }
        Self.logger.notice("縮圖串流被系統停掉，下一輪重開")
    }

    private func stop(_ id: CGWindowID) async {
        guard let entry = streams.removeValue(forKey: id) else { return }
        do {
            try await entry.stream.stopCapture()
        } catch {
            // 視窗關掉時串流常已自己停了，這裡失敗不影響其他縮圖。
            Self.logger.notice("縮圖串流停止失敗：\(error.localizedDescription, privacy: .public)")
        }
    }
}

/// CGImage 不可變，跨執行緒傳遞是安全的。
struct SendableImage: @unchecked Sendable {
    let value: CGImage
}

/// 收串流畫面並轉成 CGImage。在串流自己的佇列上執行。
private final class ThumbnailOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let queue = DispatchQueue(label: "com.huangyouci.AspaceI.thumbnails", qos: .utility)
    private static let context = CIContext()

    private let id: CGWindowID
    private let handler: @Sendable (CGWindowID, SendableImage) -> Void
    /// 只在串流開始前設一次。
    var onStop: (@Sendable (CGWindowID) -> Void)?

    init(id: CGWindowID, handler: @escaping @Sendable (CGWindowID, SendableImage) -> Void) {
        self.id = id
        self.handler = handler
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, Self.isCompleteFrame(sampleBuffer),
              let pixelBuffer = sampleBuffer.imageBuffer else { return }
        let image = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = Self.context.createCGImage(image, from: image.extent) else { return }
        handler(id, SendableImage(value: cgImage))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        onStop?(id)
    }

    /// 畫面沒變時串流也會送「閒置」格，裡面沒有影像。
    private static func isCompleteFrame(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let rawStatus = attachments.first?[.status] as? Int,
              let status = SCFrameStatus(rawValue: rawStatus) else { return false }
        return status == .complete
    }
}
