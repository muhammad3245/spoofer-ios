import Foundation
import SpooferProCore

enum UpdateCheckResult: Equatable, Sendable {
    case updateAvailable(versionTag: String, releaseNotes: String, downloadURL: URL, releasePageURL: URL, sizeBytes: Int64)
    case upToDate(currentVersion: String)
    case failed(String)
}

enum UpdateManager {
    static let repoSlug = "muhammad3245/spoofer-ios"
    static let latestReleaseAPI = URL(string: "https://api.github.com/repos/\(repoSlug)/releases/latest")!
    static let releasesListAPI = URL(string: "https://api.github.com/repos/\(repoSlug)/releases?per_page=5")!
    static let releasesPageURL = URL(string: "https://github.com/\(repoSlug)/releases")!

    static var currentVersion: String {
        (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "1.0.0-test.1"
    }

    static func checkForUpdate() async -> UpdateCheckResult {
        let local = currentVersion
        do {
            let releaseObj: [String: Any]?
            if let latest = try await fetchReleaseJSON(latestReleaseAPI) {
                releaseObj = latest
            } else {
                releaseObj = try await fetchFirstReleaseFromList(releasesListAPI)
            }
            guard let releaseObj,
                  let tag = (releaseObj["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tag.isEmpty else {
                return .upToDate(currentVersion: local)
            }

            guard UpdateVersionComparator.isNewer(localVersion: local, remoteTag: tag) else {
                return .upToDate(currentVersion: local)
            }

            let notes = (releaseObj["body"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let htmlStr = (releaseObj["html_url"] as? String) ?? releasesPageURL.absoluteString
            let pageURL = URL(string: htmlStr) ?? releasesPageURL

            var ipaURL = pageURL
            var size: Int64 = 0
            if let assets = releaseObj["assets"] as? [[String: Any]] {
                for asset in assets {
                    if let name = asset["name"] as? String,
                       name.lowercased().hasSuffix(".ipa"),
                       let dlStr = asset["browser_download_url"] as? String,
                       let dl = URL(string: dlStr) {
                        ipaURL = dl
                        size = (asset["size"] as? NSNumber)?.int64Value ?? 0
                        break
                    }
                }
            }

            return .updateAvailable(
                versionTag: tag,
                releaseNotes: notes,
                downloadURL: ipaURL,
                releasePageURL: pageURL,
                sizeBytes: size
            )
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    private static func fetchReleaseJSON(_ url: URL) async throws -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return nil }
        return try JSONSerialization.jsonObject(with: data) as? [String: Any]
    }

    private static func fetchFirstReleaseFromList(_ url: URL) async throws -> [String: Any]? {
        var req = URLRequest(url: url, timeoutInterval: 8)
        req.setValue("SpooferProiOS/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let arr = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return nil }
        return arr.first { ($0["draft"] as? Bool) != true }
    }
}
