import AppKit
import ImageIO
import SwiftUI
import RecordiCore

/// Reusable grayscale artwork is tinted at display time, so one asset works with
/// every project color and both appearances.
enum LibraryArtwork: String, CaseIterable {
    case fold, flow, terrain, weave, facet, mist

    static func project(_ project: LibraryProject?) -> LibraryArtwork {
        guard let project else { return .mist }
        switch project.colorHex.uppercased() {
        case "#486DC4", "#B55235": return .fold
        case "#33836A", "#A73D61": return .flow
        case "#7B843B": return .terrain
        case "#277E9D": return .weave
        case "#7656B0": return .facet
        case "#A3782C": return .mist
        default:
            // Unlike Swift's randomized Hasher, this stays the same on relaunch.
            let hash = project.id.utf8.reduce(UInt64(14_695_981_039_346_656_037)) {
                ($0 ^ UInt64($1)) &* 1_099_511_628_211
            }
            return allCases[Int(hash % UInt64(allCases.count))]
        }
    }

    var image: NSImage? { Self.images[self] }

    // Create actual alpha once, rather than relying on a SwiftUI luminance
    // effect inside a mask. Core Graphics keeps this independent of GPU/shader
    // availability and makes native snapshots match the onscreen window.
    private static let images: [LibraryArtwork: NSImage] = {
        return Dictionary(uniqueKeysWithValues: allCases.compactMap { artwork in
            guard let url = Bundle.main.url(forResource: artwork.rawValue, withExtension: "png", subdirectory: "LibraryBackgrounds"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let original = CGImageSourceCreateImageAtIndex(source, 0, nil),
                  let image = alphaImage(original) else { return nil }
            return (artwork, image)
        })
    }()

    private static func alphaImage(_ original: CGImage) -> NSImage? {
        let width = original.width, height = original.height
        guard let gray = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = gray.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        gray.setFillColor(gray: 1, alpha: 1)
        gray.fill(CGRect(x: 0, y: 0, width: width, height: height))
        gray.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
        var rgba = Data(count: width * height * 4)
        rgba.withUnsafeMutableBytes { bytes in
            let output = bytes.bindMemory(to: UInt8.self)
            for y in 0..<height {
                for x in 0..<width { output[(y * width + x) * 4 + 3] = 255 - pixels[y * gray.bytesPerRow + x] }
            }
        }
        guard let provider = CGDataProvider(data: rgba as CFData),
              let mask = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { return nil }
        return NSImage(cgImage: mask, size: NSSize(width: width, height: height))
    }
}

struct LibraryArtworkBackground: View {
    let color: Color
    let artwork: LibraryArtwork
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .trailing) {
                LinearGradient(colors: [color.opacity(0.13), color.opacity(0.04)],
                    startPoint: .topLeading, endPoint: .bottomTrailing)
                if let image = artwork.image {
                    color
                        .mask {
                            Image(nsImage: image)
                                .renderingMode(.original)
                                .resizable()
                                .interpolation(.high)
                                .scaledToFill()
                                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .trailing)
                                .clipped()
                        }
                        .mask {
                            LinearGradient(stops: [
                                .init(color: .white.opacity(0.06), location: 0),
                                .init(color: .white.opacity(0.18), location: 0.38),
                                .init(color: .white.opacity(0.85), location: 0.72),
                                .init(color: .white, location: 1)
                            ], startPoint: .leading, endPoint: .trailing)
                        }
                        .opacity(colorScheme == .dark ? 0.22 : 0.30)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
