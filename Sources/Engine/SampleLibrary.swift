import Foundation
import CoreGraphics
import ImageIO

/// The built-in sample photos and clips: exactly the ones `Sources/Resources/Samples/samples.json` lists, in that order.
/// Nothing else in the app counts as a sample. The app icons sit in the bundle too and must never be offered as photos.
/// An entry whose file is missing is left out, so the app never shows a blank tile for it.
enum SampleLibrary {
    /// The entries of one list in samples.json ("photos" or "videos"). Works whether the build keeps the `Samples`
    /// folder or flattens it into the bundle root.
    static func entries(_ key: String, bundle: Bundle = .main) -> [[String: Any]] {
        let candidates = [bundle.url(forResource: "samples", withExtension: "json", subdirectory: "Samples"),
                          bundle.url(forResource: "samples", withExtension: "json")]
        for case let url? in candidates {
            guard let data = try? Data(contentsOf: url),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let list = object[key] as? [[String: Any]] else { continue }
            return list
        }
        return []
    }

    /// The listed files of one kind that are really in the bundle.
    private static func listed(_ key: String, bundle: Bundle) -> [(name: String, url: URL)] {
        entries(key, bundle: bundle).compactMap { entry in
            guard let file = entry["file"] as? String else { return nil }
            let path = file as NSString
            let name = (path.lastPathComponent as NSString).deletingPathExtension
            let folder = path.deletingLastPathComponent
            let subdirectory = folder.isEmpty ? "Samples" : "Samples/" + folder
            guard let url = bundle.url(forResource: name, withExtension: path.pathExtension, subdirectory: subdirectory)
                    ?? bundle.url(forResource: name, withExtension: path.pathExtension) else { return nil }
            return (name, url)
        }
    }

    /// File names (without extension) of the sample photos, in the order of samples.json.
    static func availableNames(bundle: Bundle = .main) -> [String] {
        listed("photos", bundle: bundle).map { $0.name }
    }

    /// Decodes a bundled sample upright, at most `maxPixel` on the long side.
    static func image(named name: String, maxPixel: Int = 3000, bundle: Bundle = .main) -> CGImage? {
        guard let url = listed("photos", bundle: bundle).first(where: { $0.name == name })?.url,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(64, maxPixel),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// File names (without extension) of the sample clips for cinemagraphs, sorted.
    static func availableVideoNames(bundle: Bundle = .main) -> [String] {
        listed("videos", bundle: bundle).map { $0.name }.sorted()
    }

    /// The file URL of a sample clip.
    static func videoURL(named name: String, bundle: Bundle = .main) -> URL? {
        listed("videos", bundle: bundle).first { $0.name == name }?.url
    }
}
