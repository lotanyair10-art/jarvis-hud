import Foundation
import CoreMedia
import VideoToolbox

/// Hardware H.264 encoder for the screen broadcast. Scales the screen down to at most 1600 points on its long side.
final class H264Encoder {
    /// (parameter sets, sent with every keyframe; the frame) as wire payloads
    var onOutput: ((Data?, Data) -> Void)?

    private var session: VTCompressionSession?
    private var sourceWidth = 0
    private var sourceHeight = 0
    private let lock = NSLock()
    private var forceKey = true

    func requestKeyframe() {
        lock.lock(); forceKey = true; lock.unlock()
    }

    private func takeKeyframeRequest() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let v = forceKey
        forceKey = false
        return v
    }

    func encode(_ pixels: CVPixelBuffer, pts: CMTime, orientation: UInt8) {
        let w = CVPixelBufferGetWidth(pixels), h = CVPixelBufferGetHeight(pixels)
        if session == nil || w != sourceWidth || h != sourceHeight { makeSession(width: w, height: h) }
        guard let session else { return }
        var props: CFDictionary?
        if takeKeyframeRequest() {
            props = [kVTEncodeFrameOptionKey_ForceKeyFrame as String: true] as CFDictionary
        }
        VTCompressionSessionEncodeFrame(session, imageBuffer: pixels, presentationTimeStamp: pts, duration: .invalid,
                                        frameProperties: props, infoFlagsOut: nil) { [weak self] status, _, sample in
            guard status == noErr, let sample, let self else { return }
            self.output(sample, orientation: orientation)
        }
    }

    func invalidate() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    private func makeSession(width: Int, height: Int) {
        invalidate()
        sourceWidth = width
        sourceHeight = height
        let scale = min(1.0, 1600.0 / Double(max(width, height)))
        let ew = Int(Double(width) * scale) & ~1
        let eh = Int(Double(height) * scale) & ~1
        var s: VTCompressionSession?
        let status = VTCompressionSessionCreate(allocator: nil, width: Int32(ew), height: Int32(eh), codecType: kCMVideoCodecType_H264,
                                                encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
                                                outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard status == noErr, let s else { return }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_Main_AutoLevel)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: NSNumber(value: 5_000_000))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: 30))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: 120))
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: NSNumber(value: 4))
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
        requestKeyframe()
    }

    private func output(_ sample: CMSampleBuffer, orientation: UInt8) {
        var isKey = true
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false),
           let first = (attachments as NSArray).firstObject as? NSDictionary,
           let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            isKey = !notSync
        }

        var format: Data?
        if isKey, let desc = CMSampleBufferGetFormatDescription(sample) {
            var payload = Data()
            for index in 0..<2 {
                var pointer: UnsafePointer<UInt8>?
                var size = 0
                let st = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: index, parameterSetPointerOut: &pointer,
                                                                            parameterSetSizeOut: &size, parameterSetCountOut: nil,
                                                                            nalUnitHeaderLengthOut: nil)
                guard st == noErr, let pointer else { return }
                payload.append(contentsOf: [UInt8((size >> 8) & 0xff), UInt8(size & 0xff)])
                payload.append(pointer, count: size)
            }
            format = payload
        }

        guard let block = CMSampleBufferGetDataBuffer(sample) else { return }
        let length = CMBlockBufferGetDataLength(block)
        var frame = Data(count: length + 1)
        frame[0] = orientation
        let ok = frame.withUnsafeMutableBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: length, destination: base.advanced(by: 1)) == kCMBlockBufferNoErr
        }
        if ok { onOutput?(format, frame) }
    }
}
