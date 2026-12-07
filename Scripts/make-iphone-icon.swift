import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

// Run from the repository root. The approved master has a white matte outside its green rounded tile.
let master = URL(fileURLWithPath: "App/Artwork/Logo.png")
let output = URL(fileURLWithPath: "App/Assets.xcassets/AppIcon.appiconset/Icon.png")
guard let source = CGImageSourceCreateWithURL(master as CFURL, nil),
    let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == image.height
else { fatalError("Expected a square logo master") }
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
func canvas(_ side: Int) -> CGContext {
    CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)!
}

let inset = image.width / 50
let side = image.width - 2 * inset
let tile = canvas(side)
tile.draw(image, in: CGRect(x: -inset, y: -inset, width: image.width, height: image.height))
let pixels = tile.data!.assumingMemoryBound(to: UInt8.self)
// Average adjacent green samples to avoid magnifying a single anti-aliased edge pixel across a corner.
func edgeColor(_ row: UnsafeMutablePointer<UInt8>, from start: Int, to end: Int) -> [UInt8] {
    (0..<3).map { channel in
        UInt8((start...end).reduce(0) { $0 + Int(row[$1 * 4 + channel]) } / (end - start + 1))
    }
}
for y in 0..<side {
    let row = pixels.advanced(by: y * side * 4)
    func isGreen(_ x: Int) -> Bool {
        let i = x * 4
        return row[i] < 18 && (35...115).contains(row[i + 1]) && (30...110).contains(row[i + 2])
    }
    guard let left = (0..<side).first(where: isGreen), let right = (0..<side).last(where: isGreen) else {
        fatalError("The master has no green background on row \(y)")
    }
    // Extend only the outside matte. iOS applies its own mask to this opaque square.
    let leading = edgeColor(row, from: min(left + 4, right), to: min(left + 20, right))
    let trailing = edgeColor(row, from: max(right - 20, left), to: max(right - 4, left))
    for x in 0..<left { for c in 0..<3 { row[x * 4 + c] = leading[c] } }
    for x in (right + 1)..<side { for c in 0..<3 { row[x * 4 + c] = trailing[c] } }
}
let icon = canvas(1024)
icon.interpolationQuality = .high
icon.draw(tile.makeImage()!, in: CGRect(x: 0, y: 0, width: 1024, height: 1024))
let png = CGImageDestinationCreateWithURL(output as CFURL, UTType.png.identifier as CFString, 1, nil)!
CGImageDestinationAddImage(png, icon.makeImage()!, nil)
precondition(CGImageDestinationFinalize(png))
