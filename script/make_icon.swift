#!/usr/bin/env swift
import AppKit

// Draw the master and each small representation from the same vector paths.
// All coordinates below use a 1024-point canvas with origin at the top left.
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let iconset = root.appendingPathComponent(".build/PhonePilot.iconset")
try FileManager.default.createDirectory(at:iconset, withIntermediateDirectories:true)
let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

func color(_ hex: Int, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(colorSpace:rgb, components:[CGFloat(hex >> 16)/255, CGFloat((hex >> 8) & 255)/255,
                                      CGFloat(hex & 255)/255, alpha])!
}

func render(_ pixels: Int) throws -> Data {
    let ctx = CGContext(data:nil, width:pixels, height:pixels, bitsPerComponent:8, bytesPerRow:0,
                        space:rgb, bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
    let scale = CGFloat(pixels)/1024
    let small = pixels <= 32
    ctx.translateBy(x:0,y:CGFloat(pixels))
    ctx.scaleBy(x:scale,y:-scale)
    func path(_ d: CGFloat) -> CGPath {
        // Continuous-curvature corners. The margin matches macOS icon templates.
        let r = CGMutablePath()
        r.move(to:CGPoint(x:512,y:100))
        for i in 0..<4 {
            let t = CGAffineTransform(translationX:512,y:512).rotated(by:CGFloat(i) * .pi/2)
            r.addLine(to:CGPoint(x:132,y:-412),transform:t)
            r.addCurve(to:CGPoint(x:349,y:-349),control1:CGPoint(x:252,y:-412),
                       control2:CGPoint(x:307,y:-391),transform:t)
            r.addCurve(to:CGPoint(x:412,y:-132),control1:CGPoint(x:391,y:-307),
                       control2:CGPoint(x:412,y:-252),transform:t)
        }
        r.closeSubpath()
        var transform = CGAffineTransform(translationX:512,y:512)
            .scaledBy(x:1-d/412,y:1-d/412).translatedBy(x:-512,y:-512)
        return r.copy(using:&transform)!
    }
    func rect(_ x:CGFloat, _ y:CGFloat, _ w:CGFloat, _ h:CGFloat, _ radius:CGFloat) -> CGPath {
        CGPath(roundedRect:CGRect(x:x,y:y,width:w,height:h),cornerWidth:radius,cornerHeight:radius,transform:nil)
    }
    func fill(_ p:CGPath,_ c:CGColor) {
        ctx.addPath(p); ctx.setFillColor(c); ctx.fillPath()
    }
    func shade(_ p:CGPath, _ colors:[CGColor], _ start:CGPoint, _ end:CGPoint) {
        ctx.saveGState()
        ctx.addPath(p); ctx.clip()
        let g = CGGradient(colorsSpace:rgb, colors:colors as CFArray, locations:nil)!
        ctx.drawLinearGradient(g,start:start,end:end,options:[.drawsBeforeStartLocation,.drawsAfterEndLocation])
        ctx.restoreGState()
    }
    func glow(_ p:CGPath, _ c:Int, _ alpha:CGFloat, _ x:CGFloat, _ y:CGFloat, _ r:CGFloat) {
        ctx.saveGState()
        ctx.addPath(p); ctx.clip()
        let g = CGGradient(colorsSpace:rgb, colors:[color(c,alpha),color(c,0)] as CFArray,locations:nil)!
        let center = CGPoint(x:x,y:y)
        ctx.drawRadialGradient(g,startCenter:center,startRadius:0,endCenter:center,endRadius:r,options:[])
        ctx.restoreGState()
    }
    func shadow(_ p:CGPath, _ dy:CGFloat, _ blur:CGFloat,_ c:CGColor) {
        ctx.saveGState()
        ctx.setShadow(offset:CGSize(width:0,height:-dy*scale),blur:blur*scale,color:c)
        fill(p,c.copy(alpha:1)!)
        ctx.restoreGState()
    }

    // Porcelain tile and two overlapping glass panes.
    let tile = path(0)
    shadow(path(3),12,24,color(0x0B1C37,0.25))
    shade(tile,[color(0xFFFFFF),color(0xF0F4FC),color(0xA8B5CD)],
          CGPoint(x:512,y:100),CGPoint(x:512,y:924))
    let face = path(small ? 0 : 7)
    shade(face,[color(0xFFFFFF),color(0xF6F9FF),color(0xDEE5F3)],
          CGPoint(x:385,y:103),CGPoint(x:640,y:928))
    glow(face,0xFFFFFF,0.85,820,274,510)

    func pane(_ x:CGFloat,_ y:CGFloat,_ inset: CGFloat=0) -> CGPath {
        let r = rect(x+inset,y+inset,367-2*inset,482-2*inset,103-inset)
        var t = CGAffineTransform(a:1,b:0,c:-0.23,d:1,tx:0.23*512,ty:0)
        return r.copy(using:&t)!
    }
    let back = pane(255,219)
    let front = pane(402,323)
    shadow(back,17,29,color(0x163C8E,0.21))
    shade(back,[color(0x48E6FF),color(0x168BFF),color(0x3943ED),color(0x3520BB)],
          CGPoint(x:404,y:216),CGPoint(x:453,y:701))
    shade(pane(255,219,6),[color(0x33CDFF),color(0x1374FF),color(0x343CE8),color(0x532AD7)],
          CGPoint(x:404,y:216),CGPoint(x:424,y:701))
    glow(back,0x57FBFF,0.58,600,199,230)
    glow(back,0x090E6B,0.71,509,630,235)
    shadow(front,22,35,color(0x183593,0.23))
    shade(front,[color(0xE5FFFD),color(0x42EAEE),color(0x07A9DE),color(0x0160DB)],
          CGPoint(x:626,y:320),CGPoint(x:541,y:808))
    let inset = pane(402,323,6)
    shade(inset,[color(0x71FCE0),color(0x1DDFDD),color(0x07BCEA),color(0x066BEA)],
          CGPoint(x:649,y:330),CGPoint(x:562,y:803))
    glow(inset,0x9BFFDA,0.85,804,351,312)
    glow(inset,0x415AFB,0.75,401,781,230)
    ctx.saveGState()
    ctx.addPath(back); ctx.clip()
    shade(inset,[color(0x13C8FB),color(0x0863E4),color(0x182BD6),color(0x3E36F2)],
          CGPoint(x:515,y:335),CGPoint(x:462,y:700))
    glow(inset,0x63FFF7,0.67,674,313,250)
    ctx.addPath(back)
    ctx.setStrokeColor(color(0xD4F5FF,0.48))
    ctx.setLineWidth(5)
    ctx.strokePath()
    ctx.restoreGState()
    let bitmap = NSBitmapImageRep(cgImage:ctx.makeImage()!)
    return bitmap.representation(using:.png,properties:[:])!
}

for points in [16,32,128,256,512] {
    for multiplier in 1...2 {
        let suffix = multiplier == 2 ? "@2x" : ""
        let file = iconset.appendingPathComponent("icon_\(points)x\(points)\(suffix).png")
        try render(points*multiplier).write(to:file, options:.atomic)
    }
}
let pack = Process()
pack.executableURL = URL(fileURLWithPath:"/usr/bin/iconutil")
pack.arguments = ["-c","icns",iconset.path,"-o",root.appendingPathComponent("Resources/PhonePilot.icns").path]
try pack.run()
pack.waitUntilExit()
exit(pack.terminationStatus)
