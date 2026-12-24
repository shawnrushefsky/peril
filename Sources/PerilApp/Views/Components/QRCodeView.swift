import AppKit
import SwiftUI

public struct QRCodeView: View {
    public let urlString: String
    public var size: CGFloat = 200

    public init(urlString: String, size: CGFloat = 200) {
        self.urlString = urlString
        self.size = size
    }

    public var body: some View {
        Group {
            if let nsImage = NetworkUtils.makeQRCodeImage(from: urlString, scale: 12) {
                Image(nsImage: nsImage)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .frame(width: size, height: size)
                    .padding(14)
                    .background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 6)
            } else {
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.white.opacity(0.15))
                    .frame(width: size, height: size)
                    .overlay(Text("QR Unavailable").foregroundStyle(.secondary))
            }
        }
    }
}
