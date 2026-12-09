import Foundation
import UIKit
import Photos

/// 화면 캡처 저장 — 안드로이드 갤러리 「스크린샷」 자리.
/// iosctl shot 원본(JPEG, 픽셀) → (부분이면 자르기) → 사진 앱에 추가(사진 추가 권한만) + 앱 안 사본 Paths.files/captures/ (공유·첨부용).
/// 이름은 FoldAgent_yyyyMMdd_HHmmss[_말].jpg — 안드로이드와 같다.
enum Capture {
    static var dir: URL { Paths.dir("captures") }

    static func fileName(_ tag: String) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd_HHmmss"
        let clean = tag.replacingOccurrences(of: "[/\\\\:*?\"<>|\\s]+", with: "_", options: .regularExpression).take(30)
        return "FoldAgent_\(f.string(from: Date()))" + (clean.isEmpty ? "" : "_\(clean)") + ".jpg"
    }

    /// 자르기 — crop 은 화면 포인트, screen 은 화면 크기(포인트). 사진은 픽셀이라 배율을 곱한다
    static func crop(_ jpeg: Data, _ crop: CGRect?, screen: CGSize) -> Data? {
        guard let img = UIImage(data: jpeg), let cg = img.cgImage else { return nil }
        guard let crop, screen.width > 0 else { return jpeg }
        let k = CGFloat(cg.width) / screen.width
        let r = CGRect(x: crop.minX * k, y: crop.minY * k, width: crop.width * k, height: crop.height * k).integral
            .intersection(CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        guard !r.isEmpty, let c = cg.cropping(to: r) else { return nil }
        return UIImage(cgImage: c).jpegData(compressionQuality: 0.9)
    }

    /// 사진 앱에 추가. 권한이 없으면 묻는다(추가 전용). 실패 이유를 글로 돌려준다(nil = 성공)
    static func saveToPhotos(_ jpeg: Data) async -> String? {
        var st = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if st == .notDetermined { st = await PHPhotoLibrary.requestAuthorization(for: .addOnly) }
        guard st == .authorized || st == .limited else { return "사진 앱 저장 권한 없음(설정 › 폴드 에이전트 › 사진 › 사진 추가만)" }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                PHAssetCreationRequest.forAsset().addResource(with: .photo, data: jpeg, options: nil)
            }
            return nil
        } catch {
            return "사진 앱 저장 실패: \(error.localizedDescription.take(80))"
        }
    }

    /// 앱 안 사본 — 이름 순(최신 먼저)
    static func ownCaptures() -> [URL] {
        let fm = FileManager.default
        let list = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return list.filter { $0.lastPathComponent.hasPrefix("FoldAgent_") }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }
}
