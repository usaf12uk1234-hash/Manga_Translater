// swift-tools-version: 5.9
// MangaOCR: 만화 말풍선 글자 인식(manga-ocr-charspot-small + ONNX Runtime).
//
// 추가(2026-12, 원본 aca5576 이후).
// `Frameworks/onnxruntime.xcframework` 는 저장소에 넣지 않는다.
// 빌드 전에 `.github/scripts/fetch_onnxruntime.sh` 가 공식 NuGet 패키지에서 꺼내 만든다.

import PackageDescription

let package = Package(
    name: "MangaOCR",
    platforms: [
        .iOS("18.0")
    ],
    products: [
        .library(name: "MangaOCR", targets: ["MangaOCR"])
    ],
    targets: [
        .binaryTarget(name: "onnxruntime", path: "Frameworks/onnxruntime.xcframework"),
        .target(
            name: "COnnxBridge",
            dependencies: ["onnxruntime"],
            linkerSettings: [
                .linkedLibrary("c++"),
                .linkedFramework("Foundation"),
                .linkedFramework("CoreML")
            ]
        ),
        .target(
            name: "MangaOCR",
            dependencies: ["COnnxBridge"],
            resources: [.copy("Model")]
        )
    ]
)
