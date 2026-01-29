//
//  ContentView.swift
//  ImageConverter
//
//  Created by Eric Bodnick on 1/28/26.
//

import SwiftUI
import UniformTypeIdentifiers

enum ScaleMode: String, CaseIterable, Identifiable {
    case stretch = "Stretch"
    case fit = "Fit"
    case crop = "Crop"
    var id: Self { self }
}

struct ContentView: View {
    @State private var droppedImage: NSImage?
    @State private var outputWidth = "400"
    @State private var outputHeight = "400"
    @State private var maxColors = "256"
    @State private var scaleMode: ScaleMode = .stretch
    @State private var functionName = "drawImage"
    @State private var generatedCode = ""
    @State private var isTargeted = false
    @State private var isGenerating = false

    var body: some View {
        HSplitView {
            // Left: setup
            VStack(spacing: 16) {
                // Drop zone
                ZStack {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(
                            style: StrokeStyle(lineWidth: 2, dash: [8])
                        )
                        .foregroundStyle(isTargeted ? .blue : .secondary)
                        .frame(height: 140)
                        .background(
                            RoundedRectangle(cornerRadius: 12)
                                .fill(isTargeted ? Color.blue.opacity(0.1) : Color.clear)
                        )

                    if let image = droppedImage {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(maxHeight: 120)
                    } else {
                        VStack(spacing: 8) {
                            Image(systemName: "photo.on.rectangle.angled")
                                .font(.system(size: 32))
                                .foregroundStyle(.secondary)
                            Text("Drop an image here")
                                .foregroundStyle(.secondary)
                            Button("Choose File…") {
                                openFilePicker()
                            }
                        }
                    }
                }
                .onDrop(of: [.fileURL], isTargeted: $isTargeted) { providers in
                    handleDrop(providers)
                }

                Form {
                    TextField("Width:", text: $outputWidth)
                    TextField("Height:", text: $outputHeight)

                    TextField("Max colors:", text: $maxColors)

                    Picker("Scaling:", selection: $scaleMode) {
                        ForEach(ScaleMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }

                    TextField("Function name:", text: $functionName)
                }

                Button {
                    generate()
                } label: {
                    if isGenerating {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 8)
                    } else {
                        Text("Generate Code")
                    }
                }
                .disabled(droppedImage == nil || isGenerating)

                Spacer()
            }
            .padding()
            .frame(minWidth: 240, idealWidth: 280)

            // Right: output
            VStack(alignment: .leading, spacing: 8) {
                if generatedCode.isEmpty {
                    Spacer()
                    HStack {
                        Spacer()
                        Text("Generated code will appear here")
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    Spacer()
                } else {
                    HStack {
                        Text("ProcessingJS Output")
                            .font(.headline)
                        Spacer()
                        Text("\(generatedCode.count) chars")
                            .foregroundStyle(.secondary)
                            .font(.caption)
                        Button("Copy to Clipboard") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(generatedCode, forType: .string)
                        }
                    }
                    TextEditor(text: .constant(generatedCode))
                        .font(.system(.body, design: .monospaced))
                }
            }
            .padding()
            .frame(minWidth: 300)
        }
        .frame(minWidth: 600, minHeight: 400)
    }

    // MARK: - File Handling

    private func openFilePicker() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            droppedImage = NSImage(contentsOf: url)
        }
    }

    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard let provider = providers.first else { return false }

        // Load as a file URL (works for Finder drag-and-drop)
        provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url = url, let image = NSImage(contentsOf: url) else { return }
            DispatchQueue.main.async { droppedImage = image }
        }
        return true
    }

    // MARK: - Code Generation

    private func generate() {
        guard let sourceImage = droppedImage,
              let width = Int(outputWidth), width > 0,
              let height = Int(outputHeight), height > 0 else { return }

        let colorLimit = Int(maxColors) ?? 256
        let fnName = functionName.isEmpty ? "drawImage" : functionName
        let mode = scaleMode

        isGenerating = true

        DispatchQueue.global(qos: .userInitiated).async {
            let code = convertImageToProcessingJS(
                image: sourceImage, width: width, height: height,
                maxColors: max(colorLimit, 2), scaleMode: mode, functionName: fnName
            )
            DispatchQueue.main.async {
                generatedCode = code
                isGenerating = false
            }
        }
    }
}

// MARK: - Image Conversion

private struct ColorRGB: Equatable, Hashable {
    let r: UInt8, g: UInt8, b: UInt8
}

private struct RectEntry {
    let x: Int, y: Int, w: Int, h: Int
    let color: ColorRGB
}

private func convertImageToProcessingJS(image: NSImage, width: Int, height: Int, maxColors: Int, scaleMode: ScaleMode, functionName: String) -> String {
    guard var pixels = rasterize(image: image, width: width, height: height, scaleMode: scaleMode) else {
        return "// Error: could not read image pixels"
    }

    // Quantize colors if needed
    let uniqueBefore = Set(pixels.flatMap { $0 })
    if uniqueBefore.count > maxColors {
        let palette = medianCut(colors: Array(uniqueBefore), targetCount: maxColors)
        pixels = pixels.map { row in
            row.map { px in nearestColor(px, in: palette) }
        }
    }

    let rects = mergeRectangles(pixels: pixels, width: width, height: height)

    // Find the most common color (background)
    var colorArea: [ColorRGB: Int] = [:]
    for r in rects {
        colorArea[r.color, default: 0] += r.w * r.h
    }
    let bgColor = colorArea.max(by: { $0.value < $1.value })?.key ?? ColorRGB(r: 255, g: 255, b: 255)

    // Filter out background rects and sort by color to minimize fill() calls
    let filtered = rects.filter { $0.color != bgColor }
    let sorted = filtered.sorted { a, b in
        if a.color.r != b.color.r { return a.color.r < b.color.r }
        if a.color.g != b.color.g { return a.color.g < b.color.g }
        return a.color.b < b.color.b
    }

    let ind = "    "
    var lines: [String] = []
    lines.append("var \(functionName) = function(x, y, s) {")
    lines.append("\(ind)pushMatrix();")
    lines.append("\(ind)translate(x, y);")
    lines.append("\(ind)scale(s);")
    lines.append("\(ind)noStroke();")
    lines.append("\(ind)fill(\(bgColor.r), \(bgColor.g), \(bgColor.b));")
    lines.append("\(ind)rect(0, 0, \(width), \(height));")

    var lastColor: ColorRGB?
    for entry in sorted {
        if entry.color != lastColor {
            lines.append("\(ind)fill(\(entry.color.r), \(entry.color.g), \(entry.color.b));")
            lastColor = entry.color
        }
        lines.append("\(ind)rect(\(entry.x), \(entry.y), \(entry.w), \(entry.h));")
    }

    lines.append("\(ind)popMatrix();")
    lines.append("};")

    return lines.joined(separator: "\n")
}

// MARK: - Color Quantization (Median Cut)

private func medianCut(colors: [ColorRGB], targetCount: Int) -> [ColorRGB] {
    struct Bucket {
        var colors: [ColorRGB]
    }

    var buckets = [Bucket(colors: colors)]

    while buckets.count < targetCount {
        // Find the bucket with the largest range to split
        var bestIdx = 0
        var bestRange = 0
        for (i, bucket) in buckets.enumerated() {
            let rRange = Int(bucket.colors.map(\.r).max()!) - Int(bucket.colors.map(\.r).min()!)
            let gRange = Int(bucket.colors.map(\.g).max()!) - Int(bucket.colors.map(\.g).min()!)
            let bRange = Int(bucket.colors.map(\.b).max()!) - Int(bucket.colors.map(\.b).min()!)
            let range = max(rRange, gRange, bRange)
            if range > bestRange {
                bestRange = range
                bestIdx = i
            }
        }

        if bestRange == 0 { break }

        let bucket = buckets[bestIdx]
        let rRange = Int(bucket.colors.map(\.r).max()!) - Int(bucket.colors.map(\.r).min()!)
        let gRange = Int(bucket.colors.map(\.g).max()!) - Int(bucket.colors.map(\.g).min()!)
        let bRange = Int(bucket.colors.map(\.b).max()!) - Int(bucket.colors.map(\.b).min()!)

        let sorted: [ColorRGB]
        if rRange >= gRange && rRange >= bRange {
            sorted = bucket.colors.sorted { $0.r < $1.r }
        } else if gRange >= bRange {
            sorted = bucket.colors.sorted { $0.g < $1.g }
        } else {
            sorted = bucket.colors.sorted { $0.b < $1.b }
        }

        let mid = sorted.count / 2
        buckets[bestIdx] = Bucket(colors: Array(sorted[..<mid]))
        buckets.append(Bucket(colors: Array(sorted[mid...])))
    }

    // Average each bucket to get the palette color
    return buckets.map { bucket in
        let count = bucket.colors.count
        let rSum = bucket.colors.reduce(0) { $0 + Int($1.r) }
        let gSum = bucket.colors.reduce(0) { $0 + Int($1.g) }
        let bSum = bucket.colors.reduce(0) { $0 + Int($1.b) }
        return ColorRGB(r: UInt8(rSum / count), g: UInt8(gSum / count), b: UInt8(bSum / count))
    }
}

private func nearestColor(_ color: ColorRGB, in palette: [ColorRGB]) -> ColorRGB {
    var best = palette[0]
    var bestDist = Int.max
    for p in palette {
        let dr = Int(color.r) - Int(p.r)
        let dg = Int(color.g) - Int(p.g)
        let db = Int(color.b) - Int(p.b)
        let dist = dr * dr + dg * dg + db * db
        if dist < bestDist {
            bestDist = dist
            best = p
        }
    }
    return best
}

private func rasterize(image: NSImage, width: Int, height: Int, scaleMode: ScaleMode) -> [[ColorRGB]]? {
    guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

    let srcW = CGFloat(cgImage.width)
    let srcH = CGFloat(cgImage.height)
    let dstW = CGFloat(width)
    let dstH = CGFloat(height)

    let drawRect: CGRect
    switch scaleMode {
    case .stretch:
        drawRect = CGRect(x: 0, y: 0, width: dstW, height: dstH)
    case .fit:
        let scale = min(dstW / srcW, dstH / srcH)
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        drawRect = CGRect(
            x: (dstW - scaledW) / 2,
            y: (dstH - scaledH) / 2,
            width: scaledW,
            height: scaledH
        )
    case .crop:
        let scale = max(dstW / srcW, dstH / srcH)
        let scaledW = srcW * scale
        let scaledH = srcH * scale
        drawRect = CGRect(
            x: (dstW - scaledW) / 2,
            y: (dstH - scaledH) / 2,
            width: scaledW,
            height: scaledH
        )
    }

    let colorSpace = CGColorSpaceCreateDeviceRGB()
    let bytesPerPixel = 4
    let bytesPerRow = bytesPerPixel * width
    var rawData = [UInt8](repeating: 0, count: height * bytesPerRow)

    guard let context = CGContext(
        data: &rawData,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: bytesPerRow,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
    ) else { return nil }

    // Fill with white first (visible in fit mode for letterbox areas)
    context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: dstW, height: dstH))

    context.interpolationQuality = .high
    context.draw(cgImage, in: drawRect)

    var pixels: [[ColorRGB]] = []
    for y in 0..<height {
        var row: [ColorRGB] = []
        for x in 0..<width {
            let offset = (y * bytesPerRow) + (x * bytesPerPixel)
            let r = rawData[offset]
            let g = rawData[offset + 1]
            let b = rawData[offset + 2]
            row.append(ColorRGB(r: r, g: g, b: b))
        }
        pixels.append(row)
    }
    return pixels
}

private func mergeRectangles(pixels: [[ColorRGB]], width: Int, height: Int) -> [RectEntry] {
    var visited = Array(repeating: Array(repeating: false, count: width), count: height)
    var rects: [RectEntry] = []

    for y in 0..<height {
        for x in 0..<width {
            if visited[y][x] { continue }

            let color = pixels[y][x]

            // Extend right
            var maxX = x
            while maxX + 1 < width && !visited[y][maxX + 1] && pixels[y][maxX + 1] == color {
                maxX += 1
            }

            // Extend down
            var maxY = y
            extendDown: while maxY + 1 < height {
                for cx in x...maxX {
                    if visited[maxY + 1][cx] || pixels[maxY + 1][cx] != color {
                        break extendDown
                    }
                }
                maxY += 1
            }

            // Mark visited
            for vy in y...maxY {
                for vx in x...maxX {
                    visited[vy][vx] = true
                }
            }

            rects.append(RectEntry(
                x: x, y: y,
                w: maxX - x + 1, h: maxY - y + 1,
                color: color
            ))
        }
    }

    return rects
}

#Preview {
    ContentView()
}
