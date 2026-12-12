// swift-tools-version: 5.9
import PackageDescription

// CheryBLEKeySDK 源自开源项目「智联车控」zhilian-car-control 的
// sdk/chery-vehicle-sdk/apple-ble（MIT 许可证，见同目录 LICENSE）。
// https://github.com/q10283245/zhilian-car-control
let package = Package(
    name: "CheryBLEKeySDK",
    platforms: [.iOS(.v15), .macOS(.v12), .watchOS(.v8)],
    products: [.library(name: "CheryBLEKeySDK", targets: ["CheryBLEKeySDK"])],
    targets: [
        .target(name: "CheryBLEKeySDK")
    ]
)
