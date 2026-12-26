import VideoToolbox
import Foundation
import StreamCore

let video = Encoder()

/// Keep capture independent of the optional Annex B reader.
final class Encoder {
    private let lock = NSLock()
    private let writer = DispatchQueue(label:"PhonePilot.video-writer",qos:.userInitiated)
    private var pendingWrites = 0
    private var skipped = 0
    var skippedFrames: Int { lock.withLock { skipped } }
    private var client: (fd: Int32, grant: Int, id: UUID)?
    var hasReader: Bool { lock.withLock { client != nil } }
    private var session: VTCompressionSession?
    private var current: UUID?
    private var activeGeneration: Int?
    private var dimensions = [Int]()

    func serve(_ fd: Int32, token: Int) throws {
        guard let grant = live.streamGrant(token) else { throw Failure("视频控制会话已失效") }
        let id = UUID()
        try lock.withLock {
            guard client == nil else { throw Failure("video reader busy") }
            var limit = timeval(tv_sec: 1, tv_usec: 500000)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            client = (fd,grant,id)
        }
        while live.keepsStream(grant) && lock.withLock({client?.id == id}) {
            var probe: UInt8 = 0
            if recv(fd,&probe,1,MSG_PEEK | MSG_DONTWAIT) >= 0 { break }
            if errno != EAGAIN && errno != EINTR { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        disconnect(id)
        // No in-flight write may outlive the server's ownership of fd.
        writer.sync {}
    }

    // Called on the serial capture queue only.
    func feed(_ buffer: CVPixelBuffer, time: CMTime, generation: Int) {
        guard let c = lock.withLock({client}), live.streamGrant(generation) == c.grant else {
            if let session { VTCompressionSessionInvalidate(session); self.session = nil }
            return
        }
        // Skip BEFORE encoding. Discarding compressed delta frames corrupts the
        // H.264 reference chain. A transiently slow reader must not stall USB.
        let saturated = lock.withLock {
            guard pendingWrites >= 2 else { return false }
            skipped += 1
            return true
        }
        if saturated { return }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        if current != c.id || activeGeneration != generation || dimensions != [w,h] || session == nil {
            if let session { VTCompressionSessionInvalidate(session); self.session = nil }
            let rc = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h),
                codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            guard rc == noErr, let session else { disconnect(c.id); return }
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 30 as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: 5000000 as CFNumber)
            activeGeneration = generation
            current = c.id
            dimensions = [w,h]
        }
        guard let session else { return }
        let rc = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time,
                duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [weak self] code, _, sample in
            guard let self, code == noErr, let sample, let bytes = self.annexB(sample), live.streamGrant(generation) == c.grant
            else { return }
            self.lock.withLock {
                guard self.client?.id == c.id else { return }
                self.pendingWrites += 1
                self.writer.async {
                    defer { self.lock.withLock { self.pendingWrites -= 1 } }
                    guard self.lock.withLock({ self.client?.id == c.id }),
                          live.streamGrant(generation) == c.grant else { return }
                    do { try IPC.write(c.fd, bytes) } catch { self.disconnect(c.id) }
                }
            }
        }
        if rc != noErr { disconnect(c.id) }
    }

    private func disconnect(_ id: UUID) {
        lock.withLock { if client?.id == id { client = nil } }
    }

    private func annexB(_ sample: CMSampleBuffer) -> Data? {
        guard let block = sample.dataBuffer, let desc = sample.formatDescription else { return nil }
        var stream = Data()
        let start: [UInt8] = [0,0,0,1]
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[String:Any]]
        if attachments?.first?[kCMSampleAttachmentKey_NotSync as String] as? Bool != true {
            for i in 0...1 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(desc, parameterSetIndex: i,
                      parameterSetPointerOut: &ptr, parameterSetSizeOut: &size,
                      parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let ptr else { return nil }
                stream.append(contentsOf: start)
                stream.append(ptr, count: size)
            }
        }
        let size = CMBlockBufferGetDataLength(block)
        var bytes = Data(count: size)
        guard size > 0, bytes.withUnsafeMutableBytes({ CMBlockBufferCopyDataBytes(block, atOffset: 0,
                    dataLength: size, destination: $0.baseAddress!) }) == noErr else { return nil }
        var index = 0
        while index + 4 <= size {
            let n = bytes[index..<(index+4)].reduce(0) { ($0 << 8) | Int($1) }
            index += 4
            guard n > 0, index + n <= size else { return nil }
            stream.append(contentsOf: start)
            stream.append(bytes[index..<(index+n)])
            index += n
        }
        return stream
    }
}
