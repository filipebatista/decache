import Foundation

/// Android SDK parts (platforms, build-tools, NDK) that none of your projects names.
///
/// Projects say what they need in their Gradle files: `compileSdk`, `ndkVersion`, `buildToolsVersion`
/// (also through `libs.versions.toml` and `gradle.properties`). What a project names is kept; the rest is
/// offered for removal. The Android Gradle Plugin picks default build-tools and NDK versions when a project
/// names none, so the newest of each (two build-tools) is kept too. Everything removed here is downloaded
/// again by Android Studio or Gradle the first time a project needs it.
public struct AndroidSDKScanner: CleanupScanner {
    public let section: SectionID = .androidSDK

    public init() {}

    /// Folders not descended into while looking for Gradle files.
    static let prunedDirectories: Set<String> = ["node_modules", "build", ".git", ".gradle", ".idea", "Pods"]
    static let maxDepth = 6
    static let gradleFileNames: Set<String> = [
        "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts",
        "libs.versions.toml", "gradle.properties",
    ]

    /// Kept even when no project names them (the plugin's defaults).
    static let keepNewestBuildTools = 2
    static let keepNewestNDK = 1
    static let keepNewestPlatforms = 1

    // MARK: Reading project files

    struct References: Equatable {
        var compileSDKs: Set<Int> = []
        var ndkVersions: Set<String> = []
        var buildTools: Set<String> = []
        /// True when the file looks Android-related at all.
        var isAndroid = false

        mutating func merge(_ other: References) {
            compileSDKs.formUnion(other.compileSDKs)
            ndkVersions.formUnion(other.ndkVersions)
            buildTools.formUnion(other.buildTools)
            isAndroid = isAndroid || other.isAndroid
        }
    }

    private static func regex(_ pattern: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .anchorsMatchLines])
    }

    // compileSdk = 35 · compileSdk 34 · compileSdkVersion 33 · compileSdkVersion("android-34")
    // android-compileSdk = "35" (version catalog)
    private static let compileSdk = regex(#"compile[-_]?sdk(?:[-_]?version)?\s*(?:[=:(]\s*|\s+)["']?(?:android-)?(\d{2,3})\b"#)
    // compileSdk { version = release(36) }
    private static let compileSdkRelease = regex(#"compileSdk\s*\{[^}]*?release\(\s*(\d{2,3})"#)
    // ndkVersion = "27.0.12077973" · ndkVersion "25.1.8937393" · ndk-version = "26.1.10909125"
    private static let ndkQuoted = regex(#"ndk[-_]?version\s*(?:[=:(]\s*|\s+)["']([0-9][0-9A-Za-z.\-]*)["']"#)
    // android.ndkVersion=27.0.12077973 (gradle.properties)
    private static let ndkProperty = regex(#"^\s*(?:android\.)?ndk[-_.]?version\s*=\s*([0-9][0-9.]*)\s*$"#)
    // ndk = "27.0.12077973" (version catalog)
    private static let ndkCatalog = regex(#"^\s*ndk\s*=\s*["']([0-9][0-9.]*)["']"#)
    // buildToolsVersion "34.0.0" · buildToolsVersion = "34.0.0"
    private static let buildTools = regex(#"build[-_]?tools[-_]?version\s*(?:[=:(]\s*|\s+)["']([0-9][0-9A-Za-z.\-]*)["']"#)

    static func references(inGradleFile text: String) -> References {
        var result = References()
        let range = NSRange(location: 0, length: (text as NSString).length)
        func captures(_ re: NSRegularExpression) -> [String] {
            re.matches(in: text, range: range).map { (text as NSString).substring(with: $0.range(at: 1)) }
        }
        for s in captures(compileSdk) + captures(compileSdkRelease) { if let n = Int(s) { result.compileSDKs.insert(n) } }
        for s in captures(ndkQuoted) + captures(ndkProperty) + captures(ndkCatalog) { result.ndkVersions.insert(s) }
        for s in captures(buildTools) { result.buildTools.insert(s) }
        let lower = text.lowercased()
        result.isAndroid = lower.contains("com.android") || lower.contains("compilesdk")
        return result
    }

    /// Gradle files at most `maxDepth` levels below `root`, skipping build output and tooling folders.
    /// Symlinked folders are not followed.
    static func gradleFiles(under root: URL, _ fs: FileSystem) -> [URL] {
        var result: [URL] = []
        func walk(_ dir: URL, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return }
            for name in names.sorted() {
                let url = dir.appendingPathComponent(name)
                if fs.isDirectory(url) {
                    if depth < maxDepth, !prunedDirectories.contains(name) { walk(url, depth: depth + 1) }
                } else if gradleFileNames.contains(name) {
                    result.append(url)
                }
            }
        }
        walk(root, depth: 1)
        return result
    }

    // MARK: Scan

    public func scan(_ context: ScanContext) async -> ScanOutput {
        let fs = context.fileSystem
        let sdk = context.paths.androidSDK
        guard fs.isDirectory(sdk) else { return ScanOutput(notes: ["No Android SDK found"], unavailable: "No Android SDK found") }

        var refs = References()
        for root in context.projectRoots {
            for file in Self.gradleFiles(under: root, fs) {
                refs.merge(Self.references(inGradleFile: fs.readText(file) ?? ""))
            }
        }
        // Without any Android project we can't tell what is in use: removing everything would be wrong.
        guard refs.isAndroid else {
            return ScanOutput(notes: ["No Android projects found in your project folders — skipped for safety"])
        }

        var items: [CleanupItem] = []
        items += platformItems(sdk, refs, fs)
        items += buildToolsItems(sdk, refs, fs)
        items += ndkItems(sdk, refs, fs)

        var used: [String] = []
        if !refs.compileSDKs.isEmpty { used.append("API " + refs.compileSDKs.sorted().map(String.init).joined(separator: ", ")) }
        if !refs.ndkVersions.isEmpty { used.append("NDK " + refs.ndkVersions.sorted(by: Self.numericLess).joined(separator: ", ")) }
        if !refs.buildTools.isEmpty { used.append("build-tools " + refs.buildTools.sorted(by: Self.numericLess).joined(separator: ", ")) }
        var notes: [String] = []
        if !used.isEmpty { notes.append("Your projects name: " + used.joined(separator: " · ")) }
        notes.append("Also kept: the newest platform and NDK and the 2 newest build-tools, so a new project or a Gradle sync doesn't have to download them first.")
        return ScanOutput(items: items, notes: notes)
    }

    // MARK: Parts

    private func platformItems(_ sdk: URL, _ refs: References, _ fs: FileSystem) -> [CleanupItem] {
        let dirs = fs.childDirectories(sdk.appendingPathComponent("platforms"))
        func api(_ dir: URL) -> Int? { Self.platformAPI(dir.lastPathComponent) }
        let newest = dirs.compactMap(api).sorted(by: >).prefix(Self.keepNewestPlatforms)
        return dirs.map { dir -> CleanupItem in
            let name = dir.lastPathComponent
            let title = "Platform \(name)"
            guard let level = api(dir) else {
                return .kept(section, path: dir, title: title, detail: "kept · preview platform")
            }
            if refs.compileSDKs.contains(level) {
                return .kept(section, path: dir, title: title, detail: "kept · a project builds against it")
            }
            if newest.contains(level) {
                return .kept(section, path: dir, title: title, detail: "kept · newest installed")
            }
            return .removal(section, path: dir, title: title,
                            detail: "No project builds against API \(level) · downloads again if needed",
                            risk: .rebuildCost,
                            consequence: "Removes the Android \(level) platform files. Android Studio or Gradle downloads them again the first time a project needs them.",
                            rebuildCommand: "sdkmanager \"platforms;\(name)\"")
        }
    }

    private func buildToolsItems(_ sdk: URL, _ refs: References, _ fs: FileSystem) -> [CleanupItem] {
        let dirs = fs.childDirectories(sdk.appendingPathComponent("build-tools"))
            .sorted { Self.numericLess($0.lastPathComponent, $1.lastPathComponent) }
        let newest = Set(dirs.suffix(Self.keepNewestBuildTools).map(\.lastPathComponent))
        return dirs.map { dir -> CleanupItem in
            let v = dir.lastPathComponent
            let title = "Build-tools \(v)"
            if refs.buildTools.contains(v) { return .kept(section, path: dir, title: title, detail: "kept · a project names it") }
            if newest.contains(v) { return .kept(section, path: dir, title: title, detail: "kept · one of the 2 newest") }
            return .removal(section, path: dir, title: title,
                            detail: "No project names it · downloads again if needed",
                            risk: .rebuildCost,
                            consequence: "Removes this version of the Android build tools. The Android Gradle Plugin downloads it again if a project needs it.",
                            rebuildCommand: "sdkmanager \"build-tools;\(v)\"")
        }
    }

    private func ndkItems(_ sdk: URL, _ refs: References, _ fs: FileSystem) -> [CleanupItem] {
        let dirs = fs.childDirectories(sdk.appendingPathComponent("ndk"))
            .sorted { Self.numericLess($0.lastPathComponent, $1.lastPathComponent) }
        let newest = Set(dirs.suffix(Self.keepNewestNDK).map(\.lastPathComponent))
        return dirs.map { dir -> CleanupItem in
            let v = dir.lastPathComponent
            let title = "NDK \(v)"
            if refs.ndkVersions.contains(v) { return .kept(section, path: dir, title: title, detail: "kept · a project names it") }
            if newest.contains(v) { return .kept(section, path: dir, title: title, detail: "kept · newest installed") }
            return .removal(section, path: dir, title: title,
                            detail: "No project names it · downloads again if needed",
                            risk: .rebuildCost,
                            consequence: "Removes this NDK version. Android Studio or Gradle downloads it again if a project that builds native code needs it.",
                            rebuildCommand: "sdkmanager \"ndk;\(v)\"")
        }
    }

    // MARK: Helpers

    /// `android-34` → 34; `android-34-ext10` → 34; `android-VanillaIceCream` → nil.
    static func platformAPI(_ name: String) -> Int? {
        guard name.hasPrefix("android-") else { return nil }
        let rest = name.dropFirst("android-".count)
        return Int(rest.prefix { $0.isNumber })
    }

    static func numericLess(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: .numeric) == .orderedAscending
    }
}
