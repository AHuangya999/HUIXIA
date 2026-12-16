// swift-tools-version: 5.9
// 绘匣核心库 EkiCore 的包清单：书架、导入、引擎识别、VNDB 封面搜索都编进这一个 library。
// 平台是 iOS 17 和 macOS 14。CInflate 与 EkiCore 都链接系统 libz、libbz2，给 zip 和 xp3 解压。
// 测试目标 EkiCoreTests 依赖 EkiCore，不单独成为产品。第一行必须保持 swift-tools-version，否则 SwiftPM 不认这个包。
import PackageDescription

let package = Package( // 包名 EkiCore；App 只链接下面这一个产品
    name: "EkiCore",
    platforms: [
        .iOS(.v17), // 绘匣跑在 iPadOS 17
        .macOS(.v14) // 同一套核心也能在 Mac 上跑测试
    ],
    products: [
        .library(name: "EkiCore", targets: ["EkiCore"]) // 对外只导出 EkiCore，CInflate 不单独给 App
    ],
    targets: [
        .target(
            name: "CInflate", // C 解压封装，公开头在 include/
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedLibrary("z"), // zlib：zip 的 deflate
                .linkedLibrary("bz2") // bzip2：部分封包用
            ]
        ),
        .target(
            name: "EkiCore", // Swift 核心：Models、LibraryStore、PackageImporter、PackageInspector、VNDBClient
            dependencies: ["CInflate"],
            linkerSettings: [
                .linkedLibrary("z"),
                .linkedLibrary("bz2")
            ]
        ),
        .testTarget(
            name: "EkiCoreTests", // 用手工 zip / sar / xp3 当实例，不联网
            dependencies: ["EkiCore"]
        )
    ]
)
