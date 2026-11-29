// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import AppKit
import SwiftUI
import ServiceManagement

struct ReleaseVersion: Comparable {
    let numbers: [Int]
    let prerelease: Bool

    init?(_ tag: String) {
        let clean = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let parts = clean.split(separator: "-", maxSplits: 1)
        let components = parts.first?.split(separator: ".", omittingEmptySubsequences: false) ?? []
        guard components.count == 3 else { return nil }
        let values = components.compactMap { Int($0) }
        guard values.count == 3, values.allSatisfy({ $0 >= 0 }) else { return nil }
        numbers = values
        prerelease = parts.count > 1
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
        if lhs.numbers != rhs.numbers {
            return lhs.numbers.lexicographicallyPrecedes(rhs.numbers)
        }
        return lhs.prerelease && !rhs.prerelease
    }
}

struct GitHubRelease: Decodable {
    let tag_name: String
    let draft: Bool
    let prerelease: Bool
    let html_url: URL

    var safeURL: URL? {
        guard html_url.scheme == "https", html_url.host == "github.com",
              html_url.path.hasPrefix("/Manantra/PlaySync/releases/tag/") else { return nil }
        return html_url
    }
}

@MainActor
final class UpdateChecker: ObservableObject {
    @Published private(set) var available: GitHubRelease?
    @Published private(set) var checking = false
    @Published private(set) var message: String?

    nonisolated static func newestRelease(_ releases: [GitHubRelease], after current: ReleaseVersion, includeBeta: Bool) -> GitHubRelease? {
        releases
            .filter { !$0.draft && $0.safeURL != nil && (includeBeta || !$0.prerelease) }
            .compactMap { release -> (ReleaseVersion, GitHubRelease)? in
                guard let version = ReleaseVersion(release.tag_name), version > current else { return nil }
                return (version, release)
            }
            .max { $0.0 < $1.0 }?.1
    }

    func check() async {
        guard !checking else { return }
        checking = true
        message = nil
        available = nil
        defer { checking = false }

        do {
            let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"
            let channel = Bundle.main.object(forInfoDictionaryKey: "PlaySyncReleaseChannel") as? String ?? "beta"
            guard let current = ReleaseVersion(installed + (channel == "beta" ? "-beta" : "")) else {
                message = "Could not determine the installed version."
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
            available = Self.newestRelease(releases, after: current, includeBeta: channel == "beta")
            message = available.map { "Update available: " + $0.tag_name } ?? "PlaySync is up to date."
        } catch {
            message = "Could not check for updates. Try again later."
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
