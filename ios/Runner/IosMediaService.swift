import Flutter
import PhotosUI
import UIKit

/// OOM-safe native media picker using PHPickerViewController (gallery) and
/// UIImagePickerController (camera), downscaling via UIGraphicsImageRenderer
/// before writing compressed JPEG bytes to NSTemporaryDirectory().
final class IosMediaService: NSObject, PHPickerViewControllerDelegate, UIImagePickerControllerDelegate, UINavigationControllerDelegate {

    static let channelName = "com.dartnexuslab.swiftride/media"

    private weak var rootViewController: UIViewController?
    private var pendingResult: FlutterResult?
    private var maxDimension: CGFloat = 1600
    private var jpegQuality: CGFloat = 0.85

    init(rootViewController: UIViewController?) {
        self.rootViewController = rootViewController
        super.init()
    }

    func attachChannel(binaryMessenger: FlutterBinaryMessenger) {
        let channel = FlutterMethodChannel(name: IosMediaService.channelName, binaryMessenger: binaryMessenger)
        channel.setMethodCallHandler { [weak self] (call: FlutterMethodCall, result: @escaping FlutterResult) in
            guard call.method == "pickImage" else {
                result(FlutterMethodNotImplemented)
                return
            }
            self?.handlePickImage(call: call, result: result)
        }
    }

    private func handlePickImage(call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard pendingResult == nil else {
            result(FlutterError(code: "ALREADY_ACTIVE", message: "A media picker request is already active.", details: nil))
            return
        }
        guard let presenter = topViewController() else {
            result(FlutterError(code: "NO_VIEW_CONTROLLER", message: "No active view controller.", details: nil))
            return
        }

        let args = call.arguments as? [String: Any]
        let source = (args?["source"] as? String) ?? "gallery"
        let maxDimNum = (args?["maxDimension"] as? NSNumber)?.doubleValue ?? 1600.0
        let qualityNum = (args?["jpegQuality"] as? NSNumber)?.doubleValue ?? 85.0

        self.maxDimension = CGFloat(max(256.0, min(4096.0, maxDimNum)))
        self.jpegQuality = CGFloat(max(0.3, min(1.0, qualityNum / 100.0)))
        self.pendingResult = result

        DispatchQueue.main.async {
            if source == "camera" {
                guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
                    self.finish(with: nil)
                    return
                }
                let picker = UIImagePickerController()
                picker.sourceType = .camera
                picker.delegate = self
                presenter.present(picker, animated: true)
            } else {
                var config = PHPickerConfiguration(photoLibrary: .shared())
                config.selectionLimit = 1
                config.filter = .images
                let picker = PHPickerViewController(configuration: config)
                picker.delegate = self
                presenter.present(picker, animated: true)
            }
        }
    }

    // MARK: - PHPickerViewControllerDelegate

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
        picker.dismiss(animated: true)
        guard let provider = results.first?.itemProvider,
              provider.canLoadObject(ofClass: UIImage.self) else {
            finish(with: nil)
            return
        }

        provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let self = self, let image = object as? UIImage else {
                DispatchQueue.main.async { self?.finish(with: nil) }
                return
            }
            self.processAndSaveInBackground(image: image)
        }
    }

    // MARK: - UIImagePickerControllerDelegate

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
        picker.dismiss(animated: true)
        finish(with: nil)
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
        picker.dismiss(animated: true)
        guard let image = info[.originalImage] as? UIImage else {
            finish(with: nil)
            return
        }
        processAndSaveInBackground(image: image)
    }

    // MARK: - Downsampling & Storage

    private func processAndSaveInBackground(image: UIImage) {
        let maxDim = self.maxDimension
        let quality = self.jpegQuality
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let originalSize = image.size
            let longestSide = max(originalSize.width, originalSize.height)
            let scale = longestSide > maxDim ? (maxDim / longestSide) : 1.0
            let targetSize = CGSize(
                width: floor(originalSize.width * scale),
                height: floor(originalSize.height * scale)
            )

            let format = UIGraphicsImageRendererFormat()
            format.scale = 1.0
            let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
            let scaledImage = renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: targetSize))
            }

            guard let jpegData = scaledImage.jpegData(compressionQuality: quality) else {
                DispatchQueue.main.async { self?.finish(with: nil) }
                return
            }

            let fileName = "swiftride_media_\(Int(Date().timeIntervalSince1970 * 1000)).jpg"
            let fileURL = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            do {
                try jpegData.write(to: fileURL, options: .atomic)
                DispatchQueue.main.async { self?.finish(with: fileURL.path) }
            } catch {
                DispatchQueue.main.async { self?.finish(with: nil) }
            }
        }
    }

    private func finish(with path: String?) {
        let cb = pendingResult
        pendingResult = nil
        cb?(path)
    }

    private func topViewController() -> UIViewController? {
        var current = rootViewController
            ?? UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .flatMap { $0.windows }
                .first(where: { $0.isKeyWindow })?.rootViewController
        while let presented = current?.presentedViewController {
            current = presented
        }
        return current
    }
}
