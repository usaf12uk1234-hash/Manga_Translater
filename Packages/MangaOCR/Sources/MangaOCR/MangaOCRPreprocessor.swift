//
//  MangaOCRPreprocessor.swift
//  MangaOCR
//
//  추가(2026-12): manga-ocr-charspot-small 의 core.py `preprocess` 를 옮긴 것(Apache-2.0).
//  모델은 이 방식으로 줄인 그림으로 학습됐으므로, Pillow 의 BICUBIC 축소를 정수 계산까지 똑같이 따른다.
//

import Foundation

/// 8비트 RGB 그림. 첫 줄이 맨 위.
public struct RGBImage: Equatable, Sendable {
    public let width: Int
    public let height: Int
    /// R, G, B 순서로 width * height * 3 개.
    public let pixels: [UInt8]

    public init(width: Int, height: Int, pixels: [UInt8]) {
        precondition(width > 0 && height > 0 && pixels.count == width * height * 3)
        self.width = width
        self.height = height
        self.pixels = pixels
    }
}

public enum MangaOCRPreprocessor {

    public struct Output: Sendable {
        public let width: Int
        public let height: Int
        /// [3, height, width], 채널별로 나눈 값.
        public let planes: [UInt8]
        /// 모델 좌표 → 원래 그림 좌표 배율.
        public let scaleX: Double
        public let scaleY: Double
    }

    private static let cell = 16
    private static let budget = 256

    public static func run(_ image: RGBImage) -> Output {
        let (scale, rows, columns) = padGrid(height: image.height, width: image.width)
        // 파이썬 round 와 같은 짝수 쪽 반올림
        let width = max(1, min(columns * cell, Int((Double(image.width) * scale).rounded(.toNearestOrEven))))
        let height = max(1, min(rows * cell, Int((Double(image.height) * scale).rounded(.toNearestOrEven))))
        let small = resizeVertically(resizeHorizontally(image, to: width), to: height)

        let outWidth = columns * cell
        let outHeight = rows * cell
        let fill = borderMedian(small)
        var planes = [UInt8](repeating: 0, count: 3 * outWidth * outHeight)
        for channel in 0..<3 {
            for y in 0..<outHeight {
                let start = (channel * outHeight + y) * outWidth
                for x in 0..<outWidth {
                    planes[start + x] = x < width && y < height
                        ? small.pixels[(y * width + x) * 3 + channel]
                        : fill[channel]
                }
            }
        }
        return Output(
            width: outWidth, height: outHeight, planes: planes,
            scaleX: Double(image.width) / Double(width),
            scaleY: Double(image.height) / Double(height)
        )
    }

    /// 14픽셀 칸이 256개를 넘지 않는 가장 큰 배율.
    private static func padGrid(height: Int, width: Int) -> (scale: Double, rows: Int, columns: Int) {
        func cells(_ length: Int, _ scale: Double) -> Int { Int((Double(length) * scale / 14).rounded(.up)) }
        var low = 1e-4
        var high = 1000.0
        for _ in 0..<60 {
            let middle = (low + high) / 2
            if cells(height, middle) * cells(width, middle) <= budget { low = middle } else { high = middle }
        }
        return (low * Double(cell) / 14, cells(height, low), cells(width, low))
    }

    // MARK: Pillow BICUBIC

    private static func cubic(_ value: Double) -> Double {
        let a = -0.5
        let x = abs(value)
        if x < 1 { return ((a + 2) * x - (a + 3)) * x * x + 1 }
        if x < 2 { return (((x - 5) * x + 8) * x - 4) * a }
        return 0
    }

    private static let precisionBits = 22

    private static func coefficients(from input: Int, to output: Int) -> [(start: Int, weights: [Int])] {
        let scale = Double(input) / Double(output)
        let filterScale = max(scale, 1)
        let support = 2 * filterScale
        let inverse = 1 / filterScale
        return (0..<output).map { index in
            let center = (Double(index) + 0.5) * scale
            let start = max(0, Int(center - support + 0.5))
            let end = min(input, Int(center + support + 0.5))
            var weights = (start..<end).map { cubic((Double($0) - center + 0.5) * inverse) }
            let total = weights.reduce(0, +)
            weights = weights.map { $0 / total }
            return (start, weights.map { Int(($0 < 0 ? -0.5 : 0.5) + $0 * Double(1 << precisionBits)) })
        }
    }

    private static func resizeHorizontally(_ image: RGBImage, to width: Int) -> RGBImage {
        guard width != image.width else { return image }
        let table = coefficients(from: image.width, to: width)
        return RGBImage(width: width, height: image.height, pixels: resample(
            image.pixels, table: table, lines: image.height,
            inputLine: image.width * 3, inputStep: 3,
            outputLine: width * 3, outputStep: 3
        ))
    }

    private static func resizeVertically(_ image: RGBImage, to height: Int) -> RGBImage {
        guard height != image.height else { return image }
        let table = coefficients(from: image.height, to: height)
        return RGBImage(width: image.width, height: height, pixels: resample(
            image.pixels, table: table, lines: image.width,
            inputLine: 3, inputStep: image.width * 3,
            outputLine: 3, outputStep: image.width * 3
        ))
    }

    /// 한 방향으로만 줄이거나 늘린다. line 은 줄 사이, step 은 줄 안에서 다음 픽셀까지의 거리.
    private static func resample(
        _ input: [UInt8], table: [(start: Int, weights: [Int])], lines: Int,
        inputLine: Int, inputStep: Int, outputLine: Int, outputStep: Int
    ) -> [UInt8] {
        var output = [UInt8](repeating: 0, count: lines * table.count * 3)
        input.withUnsafeBufferPointer { source in
            output.withUnsafeMutableBufferPointer { target in
                for (index, entry) in table.enumerated() {
                    entry.weights.withUnsafeBufferPointer { weights in
                        for line in 0..<lines {
                            for channel in 0..<3 {
                                var sum = 1 << (precisionBits - 1)
                                var position = line * inputLine + entry.start * inputStep + channel
                                for weight in weights {
                                    sum += Int(source[position]) * weight
                                    position += inputStep
                                }
                                target[line * outputLine + index * outputStep + channel] =
                                    UInt8(min(255, max(0, sum >> precisionBits)))
                            }
                        }
                    }
                }
            }
        }
        return output
    }

    /// 네 테두리 픽셀의 채널별 중앙값(짝수 개이므로 가운데 둘의 평균, 소수점 버림).
    private static func borderMedian(_ image: RGBImage) -> [UInt8] {
        (0..<3).map { channel in
            var values: [UInt8] = []
            for x in 0..<image.width {
                values.append(image.pixels[x * 3 + channel])
                values.append(image.pixels[((image.height - 1) * image.width + x) * 3 + channel])
            }
            for y in 0..<image.height {
                values.append(image.pixels[y * image.width * 3 + channel])
                values.append(image.pixels[(y * image.width + image.width - 1) * 3 + channel])
            }
            values.sort()
            let middle = values.count / 2
            return UInt8((Int(values[middle - 1]) + Int(values[middle])) / 2)
        }
    }
}
