import Foundation
import ImageIO
import Vision

enum ReferenceMatcher {
    static func rank(_ assets: [MediaAsset], against imageData: Data) async -> [MediaAsset] {
        guard let reference = featurePrint(data: imageData) else { return assets }
        return await withTaskGroup(of: (Int, Float?).self) { group in
            for (index, asset) in assets.enumerated() where asset.kind != .video {
                guard let url = asset.thumbnailURL else { continue }
                group.addTask {
                    do {
                        var request = URLRequest(url: url); request.timeoutInterval = 8
                        let (data, _) = try await URLSession.shared.data(for: request)
                        guard let other = featurePrint(data: data) else { return (index, nil) }
                        var distance: Float = 0
                        try reference.computeDistance(&distance, to: other)
                        return (index, distance)
                    } catch { return (index, nil) }
                }
            }
            var scores: [Int: Float] = [:]
            for await (index, distance) in group { if let distance { scores[index] = distance } }
            return assets.enumerated().sorted { left, right in
                let a = scores[left.offset] ?? Float.greatestFiniteMagnitude
                let b = scores[right.offset] ?? Float.greatestFiniteMagnitude
                return a == b ? left.offset < right.offset : a < b
            }.map(\.element)
        }
    }

    private static func featurePrint(data: Data) -> VNFeaturePrintObservation? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let request = VNGenerateImageFeaturePrintRequest()
        request.imageCropAndScaleOption = .centerCrop
        do {
            try VNImageRequestHandler(cgImage: image).perform([request])
            return request.results?.first as? VNFeaturePrintObservation
        } catch { return nil }
    }
}
