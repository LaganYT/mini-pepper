import CoreGraphics
import Foundation

final class FrontmostWindowOCRService {
    typealias PermissionProvider = @Sendable () -> Bool
    typealias TextRecognizer = @Sendable (CGImage, [String]) async throws -> String?

    private let permissionProvider: PermissionProvider
    private let windowCaptureService: WindowCaptureServing
    private let recognizeText: TextRecognizer


    init(
        permissionProvider: @escaping PermissionProvider = PermissionChecker.hasScreenRecordingPermission,
        windowCaptureService: WindowCaptureServing = WindowCaptureService(),
        requestFactory: OCRRequestFactory = OCRRequestFactory()
    ) {
        self.permissionProvider = permissionProvider
        self.windowCaptureService = windowCaptureService
        self.recognizeText = { image, customWords in
            try requestFactory.recognizeText(in: image, customWords: customWords)
        }
    }

    init(
        permissionProvider: @escaping PermissionProvider,
        windowCaptureService: WindowCaptureServing,
        recognizeText: @escaping TextRecognizer
    ) {
        self.permissionProvider = permissionProvider
        self.windowCaptureService = windowCaptureService
        self.recognizeText = recognizeText
    }

    func captureContext(customWords: [String]) async -> OCRContext? {
        do {
            guard let image = try await windowCaptureService.captureFrontmostWindowImage(),
                  let text = try await recognizeText(image, customWords) else {
                return nil
            }

            return OCRContext(windowContents: text)
        } catch {
            if !permissionProvider() {
            } else {
            }
            return nil
        }
    }
}
