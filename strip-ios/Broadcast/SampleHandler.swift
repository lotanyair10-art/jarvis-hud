import ReplayKit
import CoreMedia
import UIKit

/// The iPad's screen broadcast: iPadOS hands every frame of the whole screen to this extension,
/// which compresses it and sends it to the iPhone.
final class SampleHandler: RPBroadcastSampleHandler {
    private let queue = DispatchQueue(label: "strip.broadcast")
    private lazy var dialer = PhoneDialer(role: "video", deviceName: UIDevice.current.name, queue: queue)
    private let encoder = H264Encoder()
    private var lastSent = CMTime.invalid
    private var giveUp: DispatchWorkItem?

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let dialer = self.dialer
        encoder.onOutput = { format, frame in
            if let format { dialer.send(.videoFormat, format) }
            dialer.send(.videoFrame, frame)
        }
        dialer.onReady = { [weak self] _ in
            self?.giveUp?.cancel()
            self?.encoder.requestKeyframe()
        }
        dialer.onMessage = { [weak self] m in
            if m.t == "keyframe" { self?.encoder.requestKeyframe() }
        }
        dialer.start()

        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.dialer.isReady else { return }
            self.finishBroadcastWithError(NSError(domain: "Strip", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "לא נמצא אייפון. פתח את Strip באייפון, ודא ששני המכשירים באותה רשת Wi-Fi, ונסה שוב.",
            ]))
        }
        giveUp = work
        queue.asyncAfter(deadline: .now() + 20, execute: work)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard sampleBufferType == .video, dialer.isReady, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        // at most 30 frames a second, and none while the network is behind (skipped before encoding, so the stream stays valid)
        if lastSent.isValid, CMTimeGetSeconds(CMTimeSubtract(pts, lastSent)) < 1.0 / 31 { return }
        if dialer.pendingSends > 6 { return }
        lastSent = pts
        var orientation: UInt8 = 1
        if let n = CMGetAttachment(sampleBuffer, key: RPVideoSampleOrientationKey as CFString, attachmentModeOut: nil) as? NSNumber {
            orientation = n.uint8Value
        }
        encoder.encode(pixels, pts: pts, orientation: orientation)
    }

    override func broadcastFinished() {
        giveUp?.cancel()
        dialer.stop()
        encoder.invalidate()
    }
}
