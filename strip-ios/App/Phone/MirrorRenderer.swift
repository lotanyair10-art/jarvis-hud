import AVFoundation
import CoreMedia
import UIKit

/// Shows the iPad's screen: takes the H.264 frames the broadcast sends and hands them to a display layer,
/// which decodes them in hardware. All calls except the layer work come in on the hub's network queue.
final class MirrorRenderer {
    let layer = AVSampleBufferDisplayLayer()
    var onFormat: ((CGSize) -> Void)?
    var onOrientation: ((UInt8) -> Void)?
    var onNeedKeyframe: (() -> Void)?

    private var format: CMVideoFormatDescription?
    private var lastOrientation: UInt8 = 0

    init() {
        layer.videoGravity = .resizeAspect
        layer.backgroundColor = UIColor.black.cgColor
    }

    func reset() {
        format = nil
        lastOrientation = 0
        DispatchQueue.main.async { self.layer.flushAndRemoveImage() }
    }

    /// The decoder broke: drop frames until the next keyframe (which always comes with its format).
    func dropUntilKeyframe() {
        format = nil
    }

    func setFormat(_ data: Data) {
        let bytes = [UInt8](data)
        var sets: [[UInt8]] = []
        var i = 0
        while i + 2 <= bytes.count {
            let n = Int(bytes[i]) << 8 | Int(bytes[i + 1])
            i += 2
            guard i + n <= bytes.count else { break }
            sets.append(Array(bytes[i..<(i + n)]))
            i += n
        }
        guard sets.count >= 2, !sets[0].isEmpty, !sets[1].isEmpty else { return }
        var description: CMFormatDescription?
        let status: OSStatus = sets[0].withUnsafeBufferPointer { sps in
            sets[1].withUnsafeBufferPointer { pps in
                let pointers = [sps.baseAddress!, pps.baseAddress!]
                let sizes = [sps.count, pps.count]
                return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: kCFAllocatorDefault, parameterSetCount: 2,
                                                                           parameterSetPointers: pointers, parameterSetSizes: sizes,
                                                                           nalUnitHeaderLength: 4, formatDescriptionOut: &description)
            }
        }
        guard status == noErr, let description else { return }
        format = description
        let dims = CMVideoFormatDescriptionGetDimensions(description)
        onFormat?(CGSize(width: Int(dims.width), height: Int(dims.height)))
    }

    func enqueue(_ data: Data) {
        guard let format, data.count > 1 else { return }
        let orientation = data[data.startIndex]
        let count = data.count - 1

        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: count,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: count, flags: 0, blockBufferOut: &block) == kCMBlockBufferNoErr,
              let block else { return }
        let copied = data.withUnsafeBytes { raw -> Bool in
            guard let base = raw.baseAddress else { return false }
            return CMBlockBufferReplaceDataBytes(with: base.advanced(by: 1), blockBuffer: block, offsetIntoDestination: 0,
                                                 dataLength: count) == kCMBlockBufferNoErr
        }
        guard copied else { return }

        var sample: CMSampleBuffer?
        var size = count
        guard CMSampleBufferCreateReady(allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: 1,
                                        sampleTimingEntryCount: 0, sampleTimingArray: nil, sampleSizeEntryCount: 1,
                                        sampleSizeArray: &size, sampleBufferOut: &sample) == noErr,
              let sample else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true), CFArrayGetCount(attachments) > 0 {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(dict, Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                                 Unmanaged.passUnretained(kCFBooleanTrue!).toOpaque())
        }

        if orientation != lastOrientation {
            lastOrientation = orientation
            onOrientation?(orientation)
        }
        DispatchQueue.main.async {
            if self.layer.status == .failed {
                self.layer.flush()
                self.onNeedKeyframe?()
                return
            }
            self.layer.enqueue(sample)
        }
    }
}
