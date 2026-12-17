import Foundation

/// All scanners, in display order. Each scanner lives in `Sources/DecacheCore/Scanners/`.
public enum ScannerRegistry {
    public static var all: [any CleanupScanner] {
        [
            GradleIDEScanner(),
            GradleVersionScanner(),
            KotlinNativeScanner(),
            JetBrainsScanner(),
            WorktreeScanner(),
            ProjectBuildScanner(),
            PackageCacheScanner(),
            XcodeScanner(),
            AndroidSDKScanner(),
            AndroidDeviceScanner(),
            IOSSimulatorScanner(),
            DockerScanner(),
        ]
    }
}
