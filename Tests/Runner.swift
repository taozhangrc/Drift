import Foundation

/// The test executable and its per-suite fixtures share one temporary parent.
@main
enum Runner {
    static func main() async {
        do {
            let scratch = URL(fileURLWithPath: CommandLine.arguments[0])
                .resolvingSymlinksInPath().deletingLastPathComponent()
            guard CommandLine.arguments.count == 2,
                  scratch.deletingLastPathComponent().path == URL(fileURLWithPath: "/tmp").resolvingSymlinksInPath().path,
                  scratch.lastPathComponent.hasPrefix("Drift-tests.") else {
                throw MixError("Use Tests/run.sh to generate the test fixtures.")
            }
            let suite = CommandLine.arguments[1]
            let root = scratch.appendingPathComponent(suite, isDirectory: true)
            guard root.resolvingSymlinksInPath().path == root.path else {
                throw MixError("Unexpected fixture directory.")
            }
            switch suite {
            case "localization": try LocalizationTests.run(resources: scratch)
            case "catalog":
                try LocalizationTests.forEachLanguage { language in
                    try CatalogRegression.run(in: root.appendingPathComponent(language.rawValue, isDirectory: true))
                }
            case "wallpaper": try WallpaperRegression.run(in: root)
            case "integration": try await Integration.run(in: root)
            case "audio": try await PreviewAudioTests.run(in: root)
            case "images": try await DesktopImageTests.run(in: root)
            default: throw MixError("Unknown test suite.")
            }
        } catch {
            fputs("FAIL · \(error)\n", stderr)
            exit(1)
        }
    }
}
