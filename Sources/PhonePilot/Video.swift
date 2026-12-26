import VideoToolbox
import Foundation
import StreamCore

let video = Encoder()

/// Keep capture independent of the optional video reader.
final class Encoder {
    private let lock = NSLock()
    private let writer = DispatchQueue(label:"PhonePilot.video-writer",qos:.userInitiated)
    private var pendingWrites = 0
    private var skipped = 0
    private var relayBusy = false
    private var relayed = 0, slowWrites = 0
    var relayStatus: [String:Int] {
        lock.withLock { ["pending":relayBusy ? 1 : 0, "delivered":relayed,"slowWrites":slowWrites] }
    }
    var skippedFrames: Int { lock.withLock { skipped } }
    private typealias Reader = (fd: Int32, grant: Int, id: UUID, fast: Bool, paced: Bool, rawPixels: Bool)
    private var client: Reader?
    private let scaler = VideoScale()
    private var activity = VideoActivity()
    var hasReader: Bool { lock.withLock { client != nil } }
    private var session: VTCompressionSession?
    private var current: UUID?
    private var activeGeneration: Int?
    private var dimensions = [Int]()

    func serve(_ fd: Int32, token: Int, fast: Bool = false, paced: Bool = false, local: Bool = false) throws {
        guard let grant = live.streamGrant(token) else { throw Failure("视频控制会话已失效") }
        let id = UUID()
        try lock.withLock {
            guard client == nil else { throw Failure("video reader busy") }
            var limit = timeval(tv_sec: 1, tv_usec: 500000)
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
            client = (fd,grant,id,fast || local,paced || local,local)
        }
        while live.keepsStream(grant) && lock.withLock({client?.id == id}) {
            var probe: UInt8 = 0
            let n = recv(fd,&probe,1,MSG_PEEK | MSG_DONTWAIT)
            if n == 0 || (n > 0 && !paced && !local) { break }
            if n < 0 && errno != EAGAIN && errno != EINTR { break }
            Thread.sleep(forTimeInterval: 0.1)
        }
        disconnect(id)
        // No in-flight write may outlive the server's ownership of fd.
        writer.sync {}
    }

    // The capture queue owns the encoder, sampling history and buffer pool.
    func resetFormat() {
        guard current != nil else { return }
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
        current = nil
        activeGeneration = nil
        scaler.clear()
        activity = VideoActivity()
    }

    // Called on the serial capture queue only.
    func feed(_ buffer: CVPixelBuffer, time: CMTime, generation: Int) {
        guard let c = lock.withLock({client}), live.streamGrant(generation) == c.grant else {
            resetFormat()
            return
        }
        // Skip BEFORE encoding. Discarding compressed delta frames corrupts the
        // H.264 reference chain. A transiently slow reader must not stall USB.
        let saturated = lock.withLock {
            guard c.paced ? relayBusy : pendingWrites >= 2 else { return false }
            skipped += 1
            return true
        }
        if saturated { return }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let scale = c.fast ? min(1,(c.rawPixels ? 640.0 : 960.0) / Double(max(width,height))) : 1
        let w = scale == 1 ? width : max(2,Int((Double(width)*scale/2).rounded())*2)
        let h = scale == 1 ? height : max(2,Int((Double(height)*scale/2).rounded())*2)
        if current != c.id || activeGeneration != generation || dimensions != [w,h] {
            resetFormat()
            activeGeneration = generation
            current = c.id
            dimensions = [w,h]
        }
        if !c.rawPixels && session == nil {
            let rc = VTCompressionSessionCreate(allocator: nil, width: Int32(w), height: Int32(h),
                codecType: kCMVideoCodecType_H264, encoderSpecification: nil, imageBufferAttributes: nil,
                compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &session)
            guard rc == noErr, let session else { disconnect(c.id); return }
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: 30 as CFNumber)
            VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AverageBitRate, value: 5000000 as CFNumber)
            if c.fast {
                VTSessionSetProperty(session, key:kVTCompressionPropertyKey_MaxFrameDelayCount, value:0 as CFNumber)
                VTSessionSetProperty(session, key:kVTCompressionPropertyKey_AverageBitRate, value:1800000 as CFNumber)
            }
        }
        if c.fast && !activity.shouldSend(buffer,at:time,interacting:live.recentInput) { return }
        let image: CVPixelBuffer
        if scale < 1 {
            guard let small = scaler.resize(buffer,width:w,height:h) else {
                lock.withLock { skipped += 1 }
                return
            }
            image = small
        } else { image = buffer }
        if c.paced {
            guard lock.withLock({ () -> Bool in
                guard client?.id == c.id && !relayBusy else { return false }
                relayBusy = true
                return true
            }) else { return }
        }
        if c.rawPixels {
            // No encoder or decoder. Copy tightly packed pixels on the writer,
            // so the capture queue never waits for a pipe or socket.
            enqueue(c,generation:generation) { Self.localFrame(image) }
            return
        }
        guard let session else { disconnect(c.id); return }
        let rc = VTCompressionSessionEncodeFrame(session, imageBuffer: image, presentationTimeStamp: time,
                duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [weak self] code, _, sample in
            guard let self else { return }
            guard code == noErr, let sample, let bytes = self.annexB(sample), live.streamGrant(generation) == c.grant
            else {
                if c.paced { self.finishRelay(c.id) }
                return
            }
            self.enqueue(c,generation:generation) { bytes }
        }
        if rc != noErr { disconnect(c.id) }
    }

    private func enqueue(_ c: Reader, generation: Int, data: @escaping () -> Data?) {
        lock.withLock {
            guard client?.id == c.id else { return }
            pendingWrites += 1
            writer.async {
                defer {
                    self.lock.withLock { self.pendingWrites -= 1 }
                    if c.paced { self.finishRelay(c.id) }
                }
                guard self.lock.withLock({ self.client?.id == c.id }),
                      live.streamGrant(generation) == c.grant else { return }
                guard let bytes = data() else { self.disconnect(c.id); return }
                guard live.streamGrant(generation) == c.grant else { return }
                do {
                    if c.paced {
                        let sent = now
                        try VideoRelay.send(bytes,fd:c.fd) {
                            self.lock.withLock { self.client?.id == c.id } && live.keepsStream(c.grant)
                        }
                        self.lock.withLock {
                            self.relayed += 1
                            if now - sent > 0.1 { self.slowWrites += 1 }
                        }
                    } else { try IPC.write(c.fd,bytes) }
                } catch { self.disconnect(c.id) }
            }
        }
    }

    private static func localFrame(_ image: CVPixelBuffer) -> Data? {
        guard CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(image,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(image,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return nil }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image)
        let stride = CVPixelBufferGetBytesPerRow(image)
        var frame = Data(capacity:8+w*h*4)
        frame.append(contentsOf:"BGRA".utf8)
        frame.append(contentsOf:[UInt8(w>>8),UInt8(w&255),UInt8(h>>8),UInt8(h&255)])
        for row in 0..<h {
            frame.append(base.advanced(by:row*stride).assumingMemoryBound(to:UInt8.self),count:w*4)
        }
        return frame
    }

    private func finishRelay(_ id: UUID) {
        lock.withLock { if client?.id == id { relayBusy = false } }
    }

    private func disconnect(_ id: UUID) {
        lock.withLock {
            if client?.id == id { client = nil; relayBusy = false }
        }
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
