import AdSupport
import AppTrackingTransparency
import Foundation
import UniformTypeIdentifiers
#if canImport(MobileCoreServices)
import MobileCoreServices
#endif

extension URL {
    func mimeType() -> String {
        let pathExtension = self.pathExtension
        guard !pathExtension.isEmpty else {
            return "application/octet-stream"
        }

        if #available(iOS 14.0, *) {
            if let mimeType = UTType(filenameExtension: pathExtension)?.preferredMIMEType {
                return mimeType
            }
        } else if let uti = UTTypeCreatePreferredIdentifierForTag(
            kUTTagClassFilenameExtension,
            pathExtension as NSString,
            nil
        )?.takeRetainedValue(),
            let mimeType = UTTypeCopyPreferredTagWithClass(uti, kUTTagClassMIMEType)?.takeRetainedValue()
        {
            return mimeType as String
        }
        return "application/octet-stream"
    }
}

extension Data {
    var string: String {
        return map { String(format: "%02.2hhx", $0) }.joined()
    }
}

let swizzler: (AnyClass, AnyClass, Selector, Selector) -> Void = { mainClass, swizzledClass, originalSelector, swizzledSelector in
    guard let swizzledMethod = class_getInstanceMethod(swizzledClass, swizzledSelector) else {
        return
    }

    if let originalMethod = class_getInstanceMethod(mainClass, originalSelector) {
        method_exchangeImplementations(originalMethod, swizzledMethod)
    } else {
        class_addMethod(mainClass, swizzledSelector, method_getImplementation(swizzledMethod), method_getTypeEncoding(swizzledMethod))
    }
}

func generateMuxVideoUrl(playbackId: String) -> String {
    return "https://stream.mux.com/\(playbackId).m3u8"
}
