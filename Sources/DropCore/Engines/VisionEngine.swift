// Two things from Apple's Vision framework, both on-device: pulling text out of
// an image, and cutting the subject out from its background.

import CoreGraphics
import CoreImage
import Foundation
import Vision

/// On-device machine learning from Apple's Vision framework, run on the Neural Engine.
enum VisionEngine {
    static func removeBackground(_ image: CGImage) throws -> CGImage {
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        let request = VNGenerateForegroundInstanceMaskRequest()
        try handler.perform([request])
        guard let observation = request.results?.first, !observation.allInstances.isEmpty else {
            throw ConversionError.noSubject
        }
        let buffer = try observation.generateMaskedImage(
            ofInstances: observation.allInstances, from: handler, croppedToInstancesExtent: false
        )
        let ciImage = CIImage(cvPixelBuffer: buffer)
        guard let result = CIContext().createCGImage(ciImage, from: ciImage.extent) else {
            throw ConversionError.failed("Could not build the cut-out image")
        }
        return result
    }

    /// Returns recognized text in reading order, one line per text line.
    static func recognizeText(_ image: CGImage) throws -> String {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
        let observations = (request.results ?? []).sorted { a, b in
            // Vision's origin is bottom-left: higher midY comes first.
            if abs(a.boundingBox.midY - b.boundingBox.midY) > 0.01 { return a.boundingBox.midY > b.boundingBox.midY }
            return a.boundingBox.minX < b.boundingBox.minX
        }
        return observations
            .compactMap { $0.topCandidates(1).first?.string }
            .joined(separator: "\n")
    }
}
