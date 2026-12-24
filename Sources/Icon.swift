import AppKit
// Draws the app icon. Usage: swift Icon.swift <iconset folder> <output.icns>
let dir=CommandLine.arguments[1]
for n in [16,32,128,256,512]{
for scale in 1...2{
let w=n*scale
let bmp=NSBitmapImageRep(bitmapDataPlanes:nil,pixelsWide:w,pixelsHigh:w,bitsPerSample:8,samplesPerPixel:4,hasAlpha:true,isPlanar:false,colorSpaceName:.deviceRGB,bytesPerRow:0,bitsPerPixel:0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current=NSGraphicsContext(bitmapImageRep:bmp)
let ctx=NSGraphicsContext.current!.cgContext
ctx.scaleBy(x:CGFloat(w)/512,y:CGFloat(w)/512)
func box(_ x:CGFloat,_ y:CGFloat,_ width:CGFloat,_ height:CGFloat,_ r:CGFloat,_ color:NSColor){
color.setFill();NSBezierPath(roundedRect:NSRect(x:x,y:y,width:width,height:height),xRadius:r,yRadius:r).fill()
}
let ink=NSColor(srgbRed:0.065,green:0.09,blue:0.16,alpha:1)
box(43,43,426,426,96,ink)
NSGradient(starting:.systemMint,ending:.systemCyan)!.draw(in:NSBezierPath(ovalIn:NSRect(x:94,y:94,width:324,height:324)),angle:45)
for (i,h) in [54,123,195,99,58].enumerated(){box(147+CGFloat(i)*48,256-CGFloat(h)/2,26,CGFloat(h),13,ink)}
NSGraphicsContext.restoreGraphicsState()
try bmp.representation(using:.png,properties:[:])!.write(to:URL(fileURLWithPath:dir+"/icon_\(n)x\(n)"+(scale==2 ? "@2x":"")+".png"))
}}
func chunk(_ key:String,_ payload:Data)->Data{
 var size=UInt32(payload.count+8).bigEndian
 return Data(key.utf8)+withUnsafeBytes(of:&size){Data($0)}+payload
}
var icons=Data()
for (n,key) in [(16,"icp4"),(32,"icp5"),(64,"icp6"),(128,"ic07"),(256,"ic08"),(512,"ic09"),(1024,"ic10")]{
 let p=(n==64 || n==1024) ? n/2:n
 let file=dir+"/icon_\(p)x\(p)"+(p==n ? "":"@2x")+".png"
 icons.append(chunk(key,try Data(contentsOf:URL(fileURLWithPath:file))))
}
try chunk("icns",icons).write(to:URL(fileURLWithPath:CommandLine.arguments[2]))
