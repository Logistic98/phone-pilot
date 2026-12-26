import Accelerate
import VideoToolbox
import Foundation

/// Only accessed by the serial capture queue. The pool owns IOSurfaces until
/// their last consumer, including the asynchronous encoder, releases them.
final class VideoScale {
    private var pool: CVPixelBufferPool?
    private var transfer: VTPixelTransferSession?
    private var width = 0, height = 0
    private let limit = [kCVPixelBufferPoolAllocationThresholdKey:4] as CFDictionary
    private(set) var rebuilds = 0

    func clear() {
        if let transfer { VTPixelTransferSessionInvalidate(transfer) }
        transfer = nil
        pool = nil
    }

    func resize(_ input: CVPixelBuffer, width w: Int, height h: Int) -> CVPixelBuffer? {
        if pool == nil || w != width || h != height {
            clear()
            let attributes: [CFString:Any] = [
                kCVPixelBufferWidthKey:w, kCVPixelBufferHeightKey:h,
                kCVPixelBufferPixelFormatTypeKey:kCVPixelFormatType_32BGRA,
                kCVPixelBufferIOSurfacePropertiesKey:[:] as [String:Any]
            ]
            guard CVPixelBufferPoolCreate(nil,nil,attributes as CFDictionary,&pool) == kCVReturnSuccess else { return nil }
            width = w
            height = h
            rebuilds += 1
            if VTPixelTransferSessionCreate(allocator:nil,pixelTransferSessionOut:&transfer) == noErr, let transfer {
                VTSessionSetProperty(transfer,key:kVTPixelTransferPropertyKey_RealTime,value:kCFBooleanTrue)
            }
        }
        var dest: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBufferWithAuxAttributes(nil,pool,limit,&dest) == kCVReturnSuccess,
              let dest else { return nil }
        if let transfer, VTPixelTransferSessionTransferImage(transfer,from:input,to:dest) == noErr { return dest }

        // Fall back to Accelerate when VideoToolbox cannot transfer this format.
        guard CVPixelBufferGetPixelFormatType(input) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(input,.readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(input,.readOnly) }
        guard CVPixelBufferLockBaseAddress(dest,[]) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(dest,[]) }
        func plane(_ pixel: CVPixelBuffer) -> vImage_Buffer {
            vImage_Buffer(data:CVPixelBufferGetBaseAddress(pixel),
                          height:vImagePixelCount(CVPixelBufferGetHeight(pixel)),
                          width:vImagePixelCount(CVPixelBufferGetWidth(pixel)),
                          rowBytes:CVPixelBufferGetBytesPerRow(pixel))
        }
        var src = plane(input), dst = plane(dest)
        guard vImageScale_ARGB8888(&src,&dst,nil,vImage_Flags(kvImageDoNotTile)) == kvImageNoError else { return nil }
        return dest
    }
}

/// Sample the original image before scaling. Compare against the last sent
/// frame so slow changes accumulate. Always refresh after 200 ms.
struct VideoActivity {
    private var reference = [UInt32]()
    private var probe = [UInt32](repeating:0,count:48*32)
    private var last: CMTime = .invalid

    mutating func shouldSend(_ buffer: CVPixelBuffer, at time: CMTime, interacting: Bool) -> Bool {
        let delta = last.isNumeric ? CMTimeSubtract(time,last).seconds : -1
        if delta >= 0 && delta < 0.030 { return false }
        if interacting {
            last = time
            reference.removeAll(keepingCapacity:true)
            return true
        }
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferLockBaseAddress(buffer,.readOnly) == kCVReturnSuccess else { return true }
        defer { CVPixelBufferUnlockBaseAddress(buffer,.readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return true }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        var changes = 0
        for y in 0..<32 {
            let row = base.advanced(by:((2*y+1)*h/64)*rowBytes).assumingMemoryBound(to:UInt32.self)
            for x in 0..<48 {
                let i = y*48+x
                let color = row[(2*x+1)*w/96]
                probe[i] = color
                if changes < 4 && !reference.isEmpty {
                    let other = reference[i]
                    if abs(Int(color & 255)-Int(other & 255)) >= 10 ||
                       abs(Int((color>>8) & 255)-Int((other>>8) & 255)) >= 10 ||
                       abs(Int((color>>16) & 255)-Int((other>>16) & 255)) >= 10 { changes += 1 }
                }
            }
        }
        guard delta < 0 || delta >= 0.2 || reference.isEmpty || changes >= 4 else { return false }
        if reference.isEmpty { reference = probe }
        else { swap(&reference,&probe) }
        last = time
        return true
    }
}
