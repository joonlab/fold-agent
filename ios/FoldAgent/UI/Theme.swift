import SwiftUI
import UIKit

// 디자인 토큰 — 안드로이드 ui/Tokens.kt 값 그대로(시안 1 「숨결(Ember)」 다크 + 라이트 짝).
// 새 색을 화면 파일에서 만들지 않는다(두 판이 어긋난다). accentText 만 파생값.

extension Color {
    /// 0xAARRGGBB
    init(argb: UInt32) {
        let a = Double((argb >> 24) & 0xFF) / 255, r = Double((argb >> 16) & 0xFF) / 255
        let g = Double((argb >> 8) & 0xFF) / 255, b = Double(argb & 0xFF) / 255
        self.init(.sRGB, red: r, green: g, blue: b, opacity: a)
    }
}

struct FaPal {
    let bg, panel, panel2, raised, border, text, dim, accent, accentTint, onAccent: UInt32
    let glow, glowWait, ok, warn, stop, overlayBg, overlayLine, overlayText: UInt32

    // 따뜻한 먹색 바탕 + 잉걸불 붉은색 하나. 실패는 붉은색이 아니라 호박색(붉은색 = 오류로 읽히는 것을 피한다)
    static let dark = FaPal(
        bg: 0xFF15120F, panel: 0xFF1C1814, panel2: 0xFF262019, raised: 0xFF221D19, border: 0xFF3A322B,
        text: 0xFFEDE6DF, dim: 0xFFA89C91, accent: 0xFFE5484D, accentTint: 0x21E5484D, onAccent: 0xFFFFFFFF,
        glow: 0xFFE5484D, glowWait: 0xFFE0A23A, ok: 0xFF8FC98A, warn: 0xFFE0A23A, stop: 0xFF8A8078,
        overlayBg: 0xFC181411, overlayLine: 0x59E5484D, overlayText: 0xFFF2EBE4)

    // 라이트 짝: 종이빛 바탕. 강조색은 흰 바탕 대비를 위해 한 단계 진하게, 빛(glow)은 다크와 같은 색
    static let light = FaPal(
        bg: 0xFFFAF7F4, panel: 0xFFF3EEE9, panel2: 0xFFEBE4DD, raised: 0xFFFFFFFF, border: 0xFFDDD3CA,
        text: 0xFF221C18, dim: 0xFF6E625A, accent: 0xFFD93A40, accentTint: 0x1AD93A40, onAccent: 0xFFFFFFFF,
        glow: 0xFFE5484D, glowWait: 0xFFE0A23A, ok: 0xFF3A8A45, warn: 0xFFB7791F, stop: 0xFF8A8078,
        overlayBg: 0xF5FFFCF9, overlayLine: 0x40D93A40, overlayText: 0xFF221C18)
}

/// 반경(pt): 태그 · 작은 면 · 카드·말풍선·입력 · 패널 · 카드 위
enum FaR { static let tag: CGFloat = 5, small: CGFloat = 10, card: CGFloat = 14, panel: CGFloat = 20, sheet: CGFloat = 24 }

/// 테두리 빛·숨쉬는 점이 공유하는 숨쉬기 주기(반주기 1.8초)
let GLOW_PERIOD: Double = 3.6

struct FaColors {
    let bg, panel, panel2, raised, border, text, dim, accent, accentTint, onAccent: Color
    let ok, warn, stop, glow, glowWait, accentText, waitTint, warnTint: Color
    /// 진행 줄·확인/선택 카드(안드로이드 오버레이 패널) 색
    let ovBg, ovLine, ovText, ovDim, ovBtn, ovAccent: Color
    let dark: Bool

    init(_ p: FaPal, dark: Bool) {
        bg = Color(argb: p.bg); panel = Color(argb: p.panel); panel2 = Color(argb: p.panel2); raised = Color(argb: p.raised)
        border = Color(argb: p.border); text = Color(argb: p.text); dim = Color(argb: p.dim)
        accent = Color(argb: p.accent); accentTint = Color(argb: p.accentTint); onAccent = Color(argb: p.onAccent)
        ok = Color(argb: p.ok); warn = Color(argb: p.warn); stop = Color(argb: p.stop)
        glow = Color(argb: p.glow); glowWait = Color(argb: p.glowWait)
        // 다크에선 먹색 위 붉은 글자가 어두워 읽히지 않아 시안(.d-ember --accentText #FF8A8D)처럼 한 단계 밝힌다
        accentText = dark ? Color(argb: 0xFFFF8A8D) : Color(argb: p.accent)
        waitTint = Color(argb: p.glowWait).opacity(0.16)
        warnTint = Color(argb: p.warn).opacity(0.15)
        ovBg = Color(argb: p.overlayBg); ovLine = Color(argb: p.overlayLine); ovText = Color(argb: p.overlayText)
        ovDim = Color(argb: p.overlayText).opacity(0.68)
        ovBtn = dark ? Color.white.opacity(0.10) : Color.black.opacity(0.06)     // 중립 면(시안 --ovBtn)
        ovAccent = dark ? Color(argb: 0xFFFF7A7E) : Color(argb: p.accent)          // 먹색 위 강조 글자·테두리(시안 --accentOnOv)
        self.dark = dark
    }
    static let darkSet = FaColors(.dark, dark: true)
    static let lightSet = FaColors(.light, dark: false)
}

private struct FaKey: EnvironmentKey { static let defaultValue = FaColors.darkSet }
extension EnvironmentValues { var fa: FaColors { get { self[FaKey.self] } set { self[FaKey.self] = newValue } } }

/// Pretendard 2굵기. Bold 요청은 SemiBold 로 가깝게 그린다(안드로이드와 같은 이유 — 굵기를 더 넣지 않는다)
extension Font {
    static func fa(_ size: CGFloat, _ semi: Bool = false) -> Font {
        .custom(semi ? "Pretendard-SemiBold" : "Pretendard-Regular", fixedSize: size)
    }
}
func uiFa(_ size: CGFloat, _ semi: Bool = false) -> UIFont {
    UIFont(name: semi ? "Pretendard-SemiBold" : "Pretendard-Regular", size: size) ?? .systemFont(ofSize: size, weight: semi ? .semibold : .regular)
}

/// 테마 3상태(system·light·dark) — Prefs.theme 가 정본, 바꾸면 곧바로 다시 그린다
final class ThemeState: ObservableObject {
    static let shared = ThemeState()
    @Published var mode: String = Prefs.theme
    func set(_ m: String) { mode = m; Prefs.set("theme", m) }
}

/// 아이콘 — 안드로이드는 lucide 선 아이콘(stroke 2)을 path 로 들고 있었다. iOS 판은 같은 뜻의 SF Symbols 로 바꿨다(굵기 regular).
enum Ic {
    static func sf(_ name: String) -> String {
        switch name {
        case "search": return "magnifyingglass"
        case "new": return "square.and.pencil"
        case "settings": return "gearshape"
        case "mic": return "mic"
        case "send": return "arrow.up"
        case "share": return "square.and.arrow.up"
        case "back": return "arrow.left"
        case "more": return "ellipsis"
        case "trash": return "trash"
        case "archive": return "archivebox"
        case "restore": return "arrow.counterclockwise"
        case "pin": return "pin"
        case "pencil": return "pencil"
        case "chat": return "bubble.left"
        case "keyboard": return "keyboard"
        case "app": return "macwindow"
        case "note": return "doc.text"
        case "map": return "mappin.and.ellipse"
        case "tap": return "cursorarrow.click"
        case "type": return "character.cursor.ibeam"
        case "camera": return "camera"
        case "eye": return "eye"
        case "wrench": return "wrench.adjustable"
        case "clock": return "clock"
        case "terminal": return "terminal"
        case "zap": return "bolt"
        case "alert": return "exclamationmark.triangle"
        case "clip": return "paperclip"
        case "x": return "xmark"
        case "menu": return "line.3.horizontal"
        case "down": return "chevron.down"
        case "right": return "chevron.right"
        case "shield": return "shield"
        case "link": return "link"
        case "photo": return "photo"
        case "sun": return "sun.max"
        case "moon": return "moon"
        case "circle.half": return "circle.lefthalf.filled"
        default: return "circle"
        }
    }
}

struct IcView: View {
    let name: String
    var color: Color? = nil
    var size: CGFloat = 18
    @Environment(\.fa) private var C
    var body: some View {
        Image(systemName: Ic.sf(name))
            .font(.system(size: size * 0.86, weight: .regular))
            .foregroundStyle(color ?? C.dim)
            .frame(width: size, height: size)
    }
}
