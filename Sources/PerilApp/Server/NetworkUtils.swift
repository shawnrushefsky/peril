import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation

public enum NetworkUtils {
    /// Returns the Mac's primary non-loopback LAN IPv4 address (prefers en0/en1 Wi-Fi/Ethernet).
    public static func localIPv4Address() -> String {
        var preferred: String?
        var fallback: String?

        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else {
            return "127.0.0.1"
        }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            let flags = Int32(interface.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isRunning = (flags & IFF_RUNNING) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_INET) {
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostname)
                    let name = String(cString: interface.ifa_name)
                    if !ip.hasPrefix("169.254.") {
                        if name == "en0" {
                            preferred = ip
                        } else if name == "en1", preferred == nil {
                            preferred = ip
                        } else if fallback == nil {
                            fallback = ip
                        }
                    }
                }
            }
            ptr = interface.ifa_next
        }

        return preferred ?? fallback ?? "127.0.0.1"
    }

    /// Generates a crisp black-on-white QR code PNG data for a URL string.
    public static func makeQRCodePNG(from string: String, scale: CGFloat = 10) -> Data? {
        guard let image = makeQRCodeImage(from: string, scale: scale),
              let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    public static func makeQRCodeImage(from string: String, scale: CGFloat = 10) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"

        guard let output = filter.outputImage else { return nil }
        let transformed = output.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let context = CIContext(options: [.useSoftwareRenderer: false])
        if let cgImage = context.createCGImage(transformed, from: transformed.extent) {
            return NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height))
        }
        let swContext = CIContext(options: [.useSoftwareRenderer: true])
        if let cgImage = swContext.createCGImage(transformed, from: transformed.extent) {
            return NSImage(cgImage: cgImage, size: NSSize(width: transformed.extent.width, height: transformed.extent.height))
        }
        let rep = NSCIImageRep(ciImage: transformed)
        let img = NSImage(size: rep.size)
        img.addRepresentation(rep)
        return img
    }
}
