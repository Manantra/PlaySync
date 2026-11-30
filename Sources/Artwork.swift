// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import Foundation
import ImageIO
import SwiftUI

enum ArtworkLoader {
    static func request(for url: URL) -> URLRequest? {
        guard url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 10)
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.7"
        request.setValue("PlaySync/" + version, forHTTPHeaderField: "User-Agent")
        request.setValue("image/*", forHTTPHeaderField: "Accept")
        return request
    }

    static func decode(_ data: Data) -> NSImage? {
        guard !data.isEmpty, data.count <= 8 * 1024 * 1024,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 512,
                  kCGImageSourceCreateThumbnailWithTransform: true
              ] as CFDictionary) else { return nil }
        return NSImage(cgImage: thumbnail, size: .zero)
    }

    static func load(_ url: URL, session: URLSession = .shared) async throws -> NSImage {
        guard let request = request(for: url) else { throw URLError(.badURL) }
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.scheme == "https", response.expectedContentLength <= 8 * 1024 * 1024 else {
            throw URLError(.badServerResponse)
        }
        var data = Data()
        for try await byte in bytes {
            guard data.count < 8 * 1024 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            data.append(byte)
        }
        guard let image = decode(data) else { throw URLError(.cannotDecodeContentData) }
        return image
    }
}

struct GameArtwork: View {
    let url: URL?
    var size: CGFloat = 96
    @State private var image: NSImage?
    @State private var loadedURL: URL?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 12).fill(.quaternary)
            if let image, loadedURL == url {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Image(nsImage: NSApp.applicationIconImage).resizable().scaledToFit().padding(4)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: url) {
            image = nil
            loadedURL = nil
            guard let url else { return }
            for delay in [0, 10, 30] {
                do {
                    if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000) }
                    let result = try await ArtworkLoader.load(url)
                    try Task.checkCancellation()
                    image = result
                    loadedURL = url
                    return
                } catch {
                    if Task.isCancelled { return }
                }
            }
        }
    }
}
