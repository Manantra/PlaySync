// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import ServiceManagement
import CryptoKit

struct ReleaseVersion: Comparable {
    let numbers: [Int]
    let prerelease: Bool

    init?(_ tag: String) {
        let clean = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let beta = clean.hasSuffix("-beta")
        let version = beta ? String(clean.dropLast(5)) : clean
        let components = version.split(separator: ".", omittingEmptySubsequences: false)
        guard components.count == 3, components.allSatisfy({
            !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber }
            && ($0.count == 1 || $0.first != "0")
        }) else { return nil }
        let values = components.compactMap { Int($0) }
        guard values.count == 3 else { return nil }
        numbers = values
        prerelease = beta
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers {
            return lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
        }
        return lhs.prerelease && !rhs.prerelease
    }
}

struct ReleaseAsset: Decodable {
    let name: String
    let browser_download_url: URL
    let size: Int
}

struct GitHubRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let html_url: URL
    let assets: [ReleaseAsset]

    init(tag_name: String, draft: Bool, prerelease: Bool, html_url: URL, assets: [ReleaseAsset] = []) {
        self.tag_name = tag_name
        self.draft = draft
        self.prerelease = prerelease
        self.html_url = html_url
        self.assets = assets
    }

    func installer(arch: String) -> (image: ReleaseAsset, checksum: ReleaseAsset)? {
        guard ["arm64", "x86_64"].contains(arch),
              let version = ReleaseVersion(tag_name), version.prerelease == prerelease, !draft, safeURL != nil else { return nil }
        let name = "PlaySync-" + version.numbers.map(String.init).joined(separator: ".") + "-" + arch + ".dmg"
        func valid(_ asset: ReleaseAsset, name: String, maxSize: Int) -> Bool {
            let url = asset.browser_download_url
            return asset.name == name && asset.size > 0 && asset.size <= maxSize &&
                url.scheme == "https" && url.host == "github.com" && url.user == nil &&
                url.password == nil && url.port == nil && url.query == nil && url.fragment == nil &&
                url.path == "/Manantra/PlaySync/releases/download/" + tag_name + "/" + name
        }
        let images = assets.filter { $0.name == name }
        let checksums = assets.filter { $0.name == name + ".sha256" }
        guard images.count == 1, checksums.count == 1,
              let image = images.first, let checksum = checksums.first,
              valid(image, name: name, maxSize: 200 * 1024 * 1024),
              valid(checksum, name: name + ".sha256", maxSize: 4096) else { return nil }
        return (image, checksum)
    }

    var safeURL: URL? {
        guard html_url.scheme == "https", html_url.host == "github.com",
              html_url.user == nil, html_url.password == nil, html_url.port == nil,
              html_url.query == nil, html_url.fragment == nil, html_url.path == "/Manantra/PlaySync/releases/tag/" + tag_name else { return nil }
        return html_url
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var available: GitHubRelease?
    @Published private(set) var checking = false
    @Published private(set) var downloading = false
    @Published private(set) var downloaded: URL?
    private var downloadedDigest: String?
    @Published private(set) var message: String?

    nonisolated static func newestRelease(_ releases: [GitHubRelease], after current: ReleaseVersion, includeBeta: Bool, arch: String) -> GitHubRelease? {
        releases
            .filter { (includeBeta || !$0.prerelease) && $0.installer(arch: arch) != nil }
            .compactMap { release -> (ReleaseVersion, GitHubRelease)? in
                guard let version = ReleaseVersion(release.tag_name), version > current else { return nil }
                return (version, release)
            }
            .max { $0.0 < $1.0 }?.1
    }

    func check() async {
        guard !checking, !downloading else { return }
        checking = true
        message = nil
        available = nil
        defer { checking = false }

        do {
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
            let channel = Bundle.main.object(forInfoDictionaryKey: "PlaySyncReleaseChannel") as? String ?? "beta"
            guard let current = ReleaseVersion(installed + (channel == "beta" ? "-beta" : "")) else {
                message = L10n.text("Could not determine the installed version.")
                return
            }
            let endpoint = URL(string: "https://api.github.com/repos/Manantra/PlaySync/releases?per_page=30")!
            var request = URLRequest(url: endpoint, timeoutInterval: 15)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.setValue("PlaySync", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw URLError(.badServerResponse)
            }
            let releases = try JSONDecoder().decode([GitHubRelease].self, from: data)
            available = Self.newestRelease(releases, after: current, includeBeta: channel == "beta", arch: Self.architecture)
            message = available.map { L10n.format("Update available: %@", $0.tag_name) } ?? L10n.text("PlaySync is up to date.")
        } catch {
            message = L10n.text("Could not check for updates. Try again later.")
        }
    }

    static var architecture: String {
        #if arch(arm64)
        return "arm64"
        #elseif arch(x86_64)
        return "x86_64"
        #else
        return "unsupported"
        #endif
    }

    nonisolated static func expectedDigest(_ data: Data, filename: String) -> String? {
        guard data.count <= 4096, let text = String(data: data, encoding: .utf8) else { return nil }
        let fields = text.split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 2, fields[1] == filename, fields[0].count == 64,
              fields[0].allSatisfy({ "0123456789abcdefABCDEF".contains($0) }) else { return nil }
        return fields[0].lowercased()
    }

    nonisolated static func verifiedInstaller(_ url: URL, digest: String) -> Bool {
        guard url.isFileURL, url.pathExtension.lowercased() == "dmg",
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink == false else { return false }
        return (try? sha256(url)) == digest
    }

    nonisolated static func sha256(_ url: URL) throws -> String {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var hash = SHA256()
        while let data = try file.read(upToCount: 256 * 1024), !data.isEmpty { hash.update(data: data) }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    func download() async {
        guard !downloading, !checking, let release = available else { return }
        guard let assets = release.installer(arch: Self.architecture) else {
            openRelease()
            return
        }
        downloading = true
        downloaded = nil
        downloadedDigest = nil
        message = L10n.text("Downloading and checking the installer…")
        defer { downloading = false }

        do {
            let (checksumBytes, checksumResponse) = try await URLSession.shared.bytes(from: assets.checksum.browser_download_url)
            guard (checksumResponse as? HTTPURLResponse)?.statusCode == 200,
                  checksumResponse.url?.scheme == "https" else {
                throw URLError(.badServerResponse)
            }
            var checksum = Data()
            for try await byte in checksumBytes {
                guard checksum.count < assets.checksum.size else { throw URLError(.dataLengthExceedsMaximum) }
                checksum.append(byte)
            }
            guard checksum.count == assets.checksum.size,
                  let expected = Self.expectedDigest(checksum, filename: assets.image.name) else {
                throw URLError(.cannotDecodeContentData)
            }
            let (temp, imageResponse) = try await URLSession.shared.download(from: assets.image.browser_download_url)
            defer { try? FileManager.default.removeItem(at: temp) }
            guard (imageResponse as? HTTPURLResponse)?.statusCode == 200,
                  imageResponse.url?.scheme == "https",
                  let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size == assets.image.size,
                  try Self.sha256(temp) == expected else {
                throw URLError(.cannotDecodeContentData)
            }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = assets.image.name
            panel.title = L10n.text("Save verified PlaySync installer")
            guard panel.runModal() == .OK, let destination = panel.url else {
                message = L10n.text("Download cancelled.")
                return
            }
            // A user-selected destination is used only after integrity verification.
            try Data(contentsOf: temp, options: .mappedIfSafe).write(to: destination, options: .atomic)
            var quarantined = destination
            var values = URLResourceValues()
            values.quarantineProperties = ["LSQuarantineType": "LSQuarantineTypeWebDownload", "LSQuarantineAgentName": "PlaySync", "LSQuarantineDataURL": assets.image.browser_download_url.absoluteString]
            try quarantined.setResourceValues(values)
            downloaded = destination
            downloadedDigest = expected
            message = L10n.text("Installer verified. Open it to install the update.")
        } catch {
            message = L10n.text("Download or integrity check failed. No update was installed.")
        }
    }

    private func checkedDownloaded() -> URL? {
        guard let downloaded, let downloadedDigest,
              Self.verifiedInstaller(downloaded, digest: downloadedDigest) else {
            downloaded = nil
            downloadedDigest = nil
            message = L10n.text("Installer changed or is missing. Download it again.")
            return nil
        }
        return downloaded
    }

    func openDownloaded() {
        guard let url = checkedDownloaded() else { return }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func openInstaller() {
        guard let url = checkedDownloaded() else { return }
        if NSWorkspace.shared.open(url) {
            message = L10n.text("Installer opened. Quit PlaySync before replacing the app in Applications.")
        } else {
            message = L10n.text("Could not open the installer. Show it in Finder instead.")
        }
    }

    func openRelease() {
        if let url = available?.safeURL {
            NSWorkspace.shared.open(url)
        }
    }
}

@MainActor
final class LoginItem: ObservableObject {
    @Published private(set) var status = SMAppService.mainApp.status
    @Published private(set) var message: String?

    func refresh() {
        status = SMAppService.mainApp.status
    }

    func setEnabled(_ enabled: Bool) {
        message = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            message = error.localizedDescription
        }
        refresh()
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
