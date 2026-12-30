import Foundation
import AppKit
for name in ["zh-before", "zh-during","zh-after","en-before","en-during","en-after"] {
    func content(_ base:String) -> Data {
        let image=NSBitmapImageRep(data:try! Data(contentsOf:URL(fileURLWithPath:base+"/"+name+".png")))!
        let h=image.pixelsHigh
        let barStart=h*93/100
        return Data(bytes:image.bitmapData!+image.bytesPerRow*barStart,count:image.bytesPerRow*(h-barStart))
    }
    print(name, content(CommandLine.arguments[1])==content(CommandLine.arguments[2]))
}
