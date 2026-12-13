// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GachlabCapacitorBackgroundGeolocation",
    platforms: [.iOS(.v17)],
    products: [
        .library(
            name: "GachlabCapacitorBackgroundGeolocation",
            targets: ["BackgroundGeolocationPlugin"])
    ],
    dependencies: [
        .package(url: "https://github.com/ionic-team/capacitor.git", from: "9.0.0")
    ],
    targets: [
        .target(
            name: "BackgroundGeolocationCore",
            path: "ios/Sources/BackgroundGeolocationCore",
            linkerSettings: [
                .linkedLibrary("sqlite3"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("CoreMotion"),
                .linkedFramework("UIKit"),
                .linkedFramework("Network"),
                .linkedFramework("UserNotifications")
            ]
        ),
        // ObjC only because Swift has no `+load`: runs the native start-up on
        // every launch (see BGBootstrap). Linked through the plugin target.
        .target(
            name: "BackgroundGeolocationBootstrap",
            path: "ios/Sources/BackgroundGeolocationBootstrap",
            linkerSettings: [.linkedFramework("UIKit")]
        ),
        .target(
            name: "BackgroundGeolocationPlugin",
            dependencies: [
                .product(name: "Capacitor", package: "capacitor"),
                "BackgroundGeolocationCore",
                "BackgroundGeolocationBootstrap"
            ],
            path: "ios/Sources/BackgroundGeolocationPlugin"),
        .testTarget(
            name: "BackgroundGeolocationPluginTests",
            dependencies: ["BackgroundGeolocationPlugin", "BackgroundGeolocationCore"],
            path: "ios/Tests/BackgroundGeolocationPluginTests")
    ]
)
