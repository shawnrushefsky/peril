import Foundation

enum PerilResources {
    private final class BundleMarker {}

    static func url(forResource name: String, withExtension ext: String) -> URL? {
        url(forResource: name, withExtension: ext, in: .main)
            ?? url(forResource: name, withExtension: ext, in: Bundle(for: BundleMarker.self))
    }

    static func url(forResource name: String, withExtension ext: String, in bundle: Bundle) -> URL? {
        if let direct = bundle.url(forResource: name, withExtension: ext) { return direct }

        // Packaged apps put the SwiftPM bundle in Contents/Resources. SwiftPM
        // command-line builds can put it beside the executable instead.
        for directory in [bundle.resourceURL, bundle.bundleURL].compactMap({ $0 }) {
            let resources = directory.appendingPathComponent("Peril_PerilApp.bundle", isDirectory: true)
            if let url = Bundle(url: resources)?.url(forResource: name, withExtension: ext) {
                return url
            }
        }
        return nil
    }
}
