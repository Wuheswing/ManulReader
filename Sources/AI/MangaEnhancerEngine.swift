import Foundation
import UIKit
import CoreImage
import CoreML
import Vision

/// On-device Metal/CoreImage manga restoration engine + optional user-imported CoreML super-resolution runner.
final class MangaEnhancerEngine: @unchecked Sendable {
    static let shared = MangaEnhancerEngine()

    private let context: CIContext
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var compiledCoreMLModel: VNCoreMLModel?
    private var loadedModelName: String?

    private static let maxOutputDimension: CGFloat = 3200
    private static let modelMetadataFileName = "active_model.txt"

    private init() {
        self.context = CIContext(options: [
            .useSoftwareRenderer: false,
            .cacheIntermediates: true
        ])
        cache.totalCostLimit = 120 * 1024 * 1024
        cache.countLimit = 24
        restorePersistedCoreMLModelIfPresent()
    }

    var importedModelDisplayName: String? {
        lock.lock()
        defer { lock.unlock() }
        return loadedModelName
    }

    func clearCache() {
        cache.removeAllObjects()
    }

    // MARK: - Public Enhance Pipeline

    func enhance(
        image: UIImage,
        preset: MangaEnhancePreset,
        cacheKeyPrefix: String
    ) async -> UIImage {
        guard preset != .off else { return image }

        let key = "\(cacheKeyPrefix)_\(preset.rawValue)" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let normalized = image.normalizedUpImage()
        let result: UIImage = await Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return normalized }
            switch preset {
            case .off:
                return normalized
            case .vintageDenoise:
                return self.applyVintageDenoise(normalized)
            case .bleachPaper:
                return self.applyBleachPaper(normalized)
            case .inkCrisp:
                return self.applyInkCrisp(normalized)
            case .customCoreML:
                if let sr = self.applyCustomCoreML(normalized) {
                    return sr
                }
                // Graceful fallback to CoreImage denoise + sharpen if no CoreML model is loaded
                return self.applyVintageDenoise(normalized)
            }
        }.value

        let cost = Int(result.size.width * result.size.height * 4)
        cache.setObject(result, forKey: key, cost: max(1, cost))
        return result
    }

    // MARK: - CoreML Model Import & Compilation (.mlmodel / .mlpackage)

    @discardableResult
    func importCoreMLModel(from sourceURL: URL) async throws -> String {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if accessed { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let ext = sourceURL.pathExtension.lowercased()
        guard ext == "mlmodel" || ext == "mlpackage" || ext == "mlmodelc" else {
            throw ProviderError.unsupportedArchive("请选择 .mlmodel、.mlpackage 或已编译的 .mlmodelc 模型文件。")
        }

        let modelsDir = LocalArchiveService.coreMLModelsDirectory
        let fm = FileManager.default
        let compiledURL: URL
        if ext == "mlmodelc" {
            compiledURL = sourceURL
        } else {
            compiledURL = try await MLModel.compileModel(at: sourceURL)
        }

        let baseName = sourceURL.deletingPathExtension().lastPathComponent
        let destURL = modelsDir.appendingPathComponent("\(baseName).mlmodelc", isDirectory: true)
        if fm.fileExists(atPath: destURL.path) {
            try fm.removeItem(at: destURL)
        }
        try fm.copyItem(at: compiledURL, to: destURL)

        let config = MLModelConfiguration()
        config.computeUnits = .all // Prefer Apple Neural Engine + GPU
        let mlModel = try MLModel(contentsOf: destURL, configuration: config)
        let visionModel = try VNCoreMLModel(for: mlModel)

        let metaURL = modelsDir.appendingPathComponent(Self.modelMetadataFileName)
        try baseName.write(to: metaURL, atomically: true, encoding: .utf8)

        lock.lock()
        self.compiledCoreMLModel = visionModel
        self.loadedModelName = baseName
        lock.unlock()
        clearCache()
        return baseName
    }

    func removeCoreMLModel() {
        let modelsDir = LocalArchiveService.coreMLModelsDirectory
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: modelsDir, includingPropertiesForKeys: nil) {
            for item in items {
                try? fm.removeItem(at: item)
            }
        }
        lock.lock()
        compiledCoreMLModel = nil
        loadedModelName = nil
        lock.unlock()
        clearCache()
    }

    private func restorePersistedCoreMLModelIfPresent() {
        let modelsDir = LocalArchiveService.coreMLModelsDirectory
        let metaURL = modelsDir.appendingPathComponent(Self.modelMetadataFileName)
        guard let name = try? String(contentsOf: metaURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              !name.isEmpty else {
            return
        }
        let modelURL = modelsDir.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
        guard FileManager.default.fileExists(atPath: modelURL.path) else { return }
        let config = MLModelConfiguration()
        config.computeUnits = .all
        if let mlModel = try? MLModel(contentsOf: modelURL, configuration: config),
           let visionModel = try? VNCoreMLModel(for: mlModel) {
            lock.lock()
            self.compiledCoreMLModel = visionModel
            self.loadedModelName = name
            lock.unlock()
        }
    }

    // MARK: - CoreImage GPU Stages

    private func applyVintageDenoise(_ image: UIImage) -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        var current = input

        if let nr = CIFilter(name: "CINoiseReduction") {
            nr.setValue(current, forKey: kCIInputImageKey)
            nr.setValue(0.025, forKey: "inputNoiseLevel")
            nr.setValue(0.55, forKey: "inputSharpness")
            current = nr.outputImage ?? current
        }

        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(current, forKey: kCIInputImageKey)
            color.setValue(1.08, forKey: kCIInputContrastKey)
            color.setValue(1.0, forKey: kCIInputSaturationKey)
            current = color.outputImage ?? current
        }

        current = safeUpscale(current, factor: 1.4)

        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(current, forKey: kCIInputImageKey)
            unsharp.setValue(1.35, forKey: kCIInputRadiusKey)
            unsharp.setValue(0.72, forKey: kCIInputIntensityKey)
            current = unsharp.outputImage ?? current
        }

        return render(current, fallback: image)
    }

    private func applyBleachPaper(_ image: UIImage) -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        var current = input

        // Gentle denoise first so foxing grain doesn't get boosted
        if let nr = CIFilter(name: "CINoiseReduction") {
            nr.setValue(current, forKey: kCIInputImageKey)
            nr.setValue(0.032, forKey: "inputNoiseLevel")
            nr.setValue(0.45, forKey: "inputSharpness")
            current = nr.outputImage ?? current
        }

        // Convert dingy aged yellow paper (#E8DFC8) to crisp clean white while protecting mid-gray screentones
        if let curve = CIFilter(name: "CIToneCurve") {
            curve.setValue(current, forKey: kCIInputImageKey)
            curve.setValue(CIVector(x: 0.0, y: 0.0), forKey: "inputPoint0")
            curve.setValue(CIVector(x: 0.18, y: 0.09), forKey: "inputPoint1")
            curve.setValue(CIVector(x: 0.50, y: 0.50), forKey: "inputPoint2")
            curve.setValue(CIVector(x: 0.82, y: 0.96), forKey: "inputPoint3")
            curve.setValue(CIVector(x: 1.0, y: 1.0), forKey: "inputPoint4")
            current = curve.outputImage ?? current
        }

        // Mild desaturation removes yellow paper cast without breaking color covers completely
        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(current, forKey: kCIInputImageKey)
            color.setValue(0.18, forKey: kCIInputSaturationKey)
            color.setValue(1.12, forKey: kCIInputContrastKey)
            color.setValue(0.02, forKey: kCIInputBrightnessKey)
            current = color.outputImage ?? current
        }

        if let sharpen = CIFilter(name: "CISharpenLuminance") {
            sharpen.setValue(current, forKey: kCIInputImageKey)
            sharpen.setValue(0.55, forKey: kCIInputSharpnessKey)
            current = sharpen.outputImage ?? current
        }

        return render(current, fallback: image)
    }

    private func applyInkCrisp(_ image: UIImage) -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        var current = input

        if let nr = CIFilter(name: "CINoiseReduction") {
            nr.setValue(current, forKey: kCIInputImageKey)
            nr.setValue(0.022, forKey: "inputNoiseLevel")
            nr.setValue(0.60, forKey: "inputSharpness")
            current = nr.outputImage ?? current
        }

        current = safeUpscale(current, factor: 1.5)

        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(current, forKey: kCIInputImageKey)
            color.setValue(1.14, forKey: kCIInputContrastKey)
            current = color.outputImage ?? current
        }

        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(current, forKey: kCIInputImageKey)
            unsharp.setValue(1.5, forKey: kCIInputRadiusKey)
            unsharp.setValue(1.05, forKey: kCIInputIntensityKey)
            current = unsharp.outputImage ?? current
        }

        return render(current, fallback: image)
    }

    private func applyCustomCoreML(_ image: UIImage) -> UIImage? {
        lock.lock()
        let model = compiledCoreMLModel
        lock.unlock()

        guard let model, let cgImage = image.cgImage else {
            return nil
        }

        let request = VNCoreMLRequest(model: model)
        request.imageCropAndScaleOption = .scaleFill

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
            if let obs = request.results?.first as? VNPixelBufferObservation {
                let ciImage = CIImage(cvPixelBuffer: obs.pixelBuffer)
                let capped = capMaxDimension(ciImage)
                return render(capped, fallback: image)
            }
            if let multi = request.results?.first as? VNCoreMLFeatureValueObservation,
               let buf = multi.featureValue.imageBufferValue {
                let ciImage = CIImage(cvPixelBuffer: buf)
                return render(capMaxDimension(ciImage), fallback: image)
            }
        } catch {
            return nil
        }
        return nil
    }

    private func safeUpscale(_ input: CIImage, factor: CGFloat) -> CIImage {
        let extent = input.extent
        let maxSide = max(extent.width, extent.height)
        guard maxSide > 0, maxSide < Self.maxOutputDimension else {
            return input
        }
        let targetScale = min(factor, Self.maxOutputDimension / maxSide)
        guard targetScale > 1.05, let lanczos = CIFilter(name: "CILanczosScaleTransform") else {
            return input
        }
        lanczos.setValue(input, forKey: kCIInputImageKey)
        lanczos.setValue(targetScale, forKey: kCIInputScaleKey)
        lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
        return lanczos.outputImage ?? input
    }

    private func capMaxDimension(_ input: CIImage) -> CIImage {
        let maxSide = max(input.extent.width, input.extent.height)
        guard maxSide > Self.maxOutputDimension, let lanczos = CIFilter(name: "CILanczosScaleTransform") else {
            return input
        }
        lanczos.setValue(input, forKey: kCIInputImageKey)
        lanczos.setValue(Self.maxOutputDimension / maxSide, forKey: kCIInputScaleKey)
        lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
        return lanczos.outputImage ?? input
    }

    private func render(_ output: CIImage, fallback: UIImage) -> UIImage {
        guard let cg = context.createCGImage(output, from: output.extent) else {
            return fallback
        }
        return UIImage(cgImage: cg, scale: 1.0, orientation: .up)
    }
}
