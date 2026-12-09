import Foundation

/// 앱 이름 → 번들. iPad 에는 「설치된 앱 목록」 API 가 없다 →
///   ① 맥이 넣어 준 Paths.files/apps.json(`iosctl ipad apps --all --json` 결과: [{name, bundle, …}] 또는 {이름: 번들}) 이 있으면 그것을 먼저
///   ② 없으면 아래 내장 표. 번들은 2026-11-08 시험 iPad 의 devicectl 앱 목록에서 확인한 것만 넣었다.
enum AppCatalog {
    struct App { let name: String; let bundle: String }

    /// 한국어 표기 · 영어 표기 · 자주 부르는 이름 → 번들
    static let builtinNames: [(String, String)] = [
        ("설정", "com.apple.Preferences"), ("Settings", "com.apple.Preferences"), ("환경설정", "com.apple.Preferences"),
        ("Safari", "com.apple.mobilesafari"), ("사파리", "com.apple.mobilesafari"),
        ("메모", "com.apple.mobilenotes"), ("Notes", "com.apple.mobilenotes"),
        ("사진", "com.apple.mobileslideshow"), ("Photos", "com.apple.mobileslideshow"), ("갤러리", "com.apple.mobileslideshow"),
        ("파일", "com.apple.DocumentsApp"), ("Files", "com.apple.DocumentsApp"),
        ("캘린더", "com.apple.mobilecal"), ("Calendar", "com.apple.mobilecal"), ("달력", "com.apple.mobilecal"),
        ("미리 알림", "com.apple.reminders"), ("Reminders", "com.apple.reminders"), ("미리알림", "com.apple.reminders"),
        ("지도", "com.apple.Maps"), ("Maps", "com.apple.Maps"), ("애플 지도", "com.apple.Maps"),
        ("시계", "com.apple.mobiletimer"), ("Clock", "com.apple.mobiletimer"), ("알람", "com.apple.mobiletimer"), ("타이머", "com.apple.mobiletimer"),
        ("App Store", "com.apple.AppStore"), ("앱스토어", "com.apple.AppStore"), ("앱 스토어", "com.apple.AppStore"),
        ("카메라", "com.apple.camera"), ("Camera", "com.apple.camera"),
        ("FaceTime", "com.apple.facetime"), ("페이스타임", "com.apple.facetime"),
        ("메시지", "com.apple.MobileSMS"), ("Messages", "com.apple.MobileSMS"), ("문자", "com.apple.MobileSMS"),
        ("메일", "com.apple.mobilemail"), ("Mail", "com.apple.mobilemail"),
        ("연락처", "com.apple.MobileAddressBook"), ("Contacts", "com.apple.MobileAddressBook"),
        ("음악", "com.apple.Music"), ("Music", "com.apple.Music"), ("애플 뮤직", "com.apple.Music"),
        ("날씨", "com.apple.weather"), ("Weather", "com.apple.weather"),
        ("계산기", "com.apple.calculator"), ("Calculator", "com.apple.calculator"),
        ("단축어", "com.apple.shortcuts"), ("Shortcuts", "com.apple.shortcuts"),
        ("도서", "com.apple.iBooks"), ("Books", "com.apple.iBooks"),
        ("팟캐스트", "com.apple.podcasts"), ("Podcasts", "com.apple.podcasts"),
        ("TV", "com.apple.tv"), ("애플 TV", "com.apple.tv"),
        ("홈", "com.apple.Home"), ("Home", "com.apple.Home"),
        ("나의 찾기", "com.apple.findmy"), ("Find My", "com.apple.findmy"),
        ("번역", "com.apple.Translate"), ("Translate", "com.apple.Translate"),
        ("음성 메모", "com.apple.VoiceMemos"), ("Voice Memos", "com.apple.VoiceMemos"),
        ("팁", "com.apple.tips"), ("Tips", "com.apple.tips"),
        ("저널", "com.apple.journal"), ("Journal", "com.apple.journal"),
        ("건강", "com.apple.Health"), ("Health", "com.apple.Health"),
        ("주식", "com.apple.stocks"), ("Stocks", "com.apple.stocks"),
        ("뉴스", "com.apple.news"), ("News", "com.apple.news"),
        ("암호", "com.apple.Passwords"), ("Passwords", "com.apple.Passwords"),
        ("Photo Booth", "com.apple.Photo-Booth"), ("포토 부스", "com.apple.Photo-Booth"),
        ("돋보기", "com.apple.Magnifier"), ("Magnifier", "com.apple.Magnifier"),
        ("미리보기", "com.apple.Preview"), ("Preview", "com.apple.Preview"),
        ("Pages", "com.apple.Pages"), ("페이지스", "com.apple.Pages"),
        ("Numbers", "com.apple.Numbers"), ("넘버스", "com.apple.Numbers"),
        ("Keynote", "com.apple.Keynote"), ("키노트", "com.apple.Keynote"),
        ("GarageBand", "com.apple.mobilegarageband"), ("개러지밴드", "com.apple.mobilegarageband"),
        ("iMovie", "com.apple.iMovie"), ("아이무비", "com.apple.iMovie"),
        ("Games", "com.apple.games"), ("게임", "com.apple.games"),
        ("홈 화면", SPRINGBOARD),
        // 시험·실사용 앱(iosctl README 시험 앱 포함)
        ("카카오톡", "com.iwilab.KakaoTalk"), ("카톡", "com.iwilab.KakaoTalk"), ("KakaoTalk", "com.iwilab.KakaoTalk"),
        ("YouTube", "com.google.ios.youtube"), ("유튜브", "com.google.ios.youtube"), ("유툽", "com.google.ios.youtube"),
        ("ChatGPT", "com.openai.chat"), ("챗지피티", "com.openai.chat"),
        ("Discord", "com.hammerandchisel.discord"), ("디스코드", "com.hammerandchisel.discord"),
        ("Netflix", "com.netflix.Netflix"), ("넷플릭스", "com.netflix.Netflix"), ("넷플", "com.netflix.Netflix"),
        ("Goodnotes", "com.goodnotesapp.x"), ("굿노트", "com.goodnotesapp.x"),
        ("Notability", "com.gingerlabs.Notability"), ("노타빌리티", "com.gingerlabs.Notability"),
        ("TimeTree", "works.jubilee.timetree"), ("타임트리", "works.jubilee.timetree"),
        ("Termius", "com.crystalnix.ServerAuditor"), ("터미우스", "com.crystalnix.ServerAuditor"),
        ("Obsidian", "md.obsidian"), ("옵시디언", "md.obsidian"),
        ("네이버 지도", "com.nhncorp.NaverMap"), ("네이버지도", "com.nhncorp.NaverMap"), ("NAVER Maps", "com.nhncorp.NaverMap"),
        ("Gmail", "com.google.Gmail"), ("지메일", "com.google.Gmail"),
        ("Meet", "com.google.Tachyon"), ("구글 미트", "com.google.Tachyon"),
        ("LINE", "jp.naver.line"), ("라인", "jp.naver.line"),
        ("Zoom", "us.zoom.videomeetings"), ("줌", "us.zoom.videomeetings"),
        ("DeepL", "com.linguee.DeepLMobileTranslator"), ("딥엘", "com.linguee.DeepLMobileTranslator"),
        ("Arc", "company.thebrowser.ArcMobile"), ("아크", "company.thebrowser.ArcMobile"),
        ("Documents", "com.readdle.ReaddleDocsIPad"),
        ("Anki", "net.ichi2.anki"), ("안키", "net.ichi2.anki"),
        ("Tailscale", "io.tailscale.ipn.ios"), ("테일스케일", "io.tailscale.ipn.ios"),
        ("Raycast", "com.raycast.ios.release"), ("레이캐스트", "com.raycast.ios.release"),
        ("교보eBook", "kr.co.kyobobook.iPadB2C"), ("교보 이북", "kr.co.kyobobook.iPadB2C"),
        ("Claude 기록", "kr.joonlab.cchistory"), ("클로드 기록", "kr.joonlab.cchistory"),
        ("cmux 관제실", "kr.joonlab.cmuxremote"), ("관제실", "kr.joonlab.cmuxremote"),
        ("Gapfill", "kr.joonlab.gapfill"), ("TOPIK 데일리", "kr.joonlab.topikdaily"),
        ("앉을까", "kr.joonlab.anjeulkka"), ("녹음 아카이브", "kr.joonlab.airsrec"), ("맥 녹음", "kr.joonlab.homerec"),
        ("사이버덱", "kr.joonlab.foldlab"),
    ]

    /// 앱 목록 — apps.json 이 있으면 그것(실제 설치 앱), 없으면 내장 표의 첫 이름들
    static func apps() -> [App] {
        let f = Paths.files.appendingPathComponent("apps.json")
        if let t = try? String(contentsOf: f, encoding: .utf8), let any = jsonParse(t) {
            var out: [App] = []
            if let rows = any as? [JSON] {
                for r in rows {
                    let b = r.s("bundle").ifBlank(r.s("bundleIdentifier")); let n = r.s("name").ifBlank(b)
                    if !b.isEmpty && !r.b("hidden") { out.append(App(name: n, bundle: b)) }
                }
            } else if let m = any as? JSON {
                for (n, b) in m { if let b = b as? String { out.append(App(name: n, bundle: b)) } }
            }
            if !out.isEmpty {
                // 내장 표의 한국어 이름도 함께 — apps.json 은 영어 표기라 「설정」으로 부르면 못 찾는다
                let have = Set(out.map(\.bundle))
                for (n, b) in builtinNames where have.contains(b) { out.append(App(name: n, bundle: b)) }
                return out
            }
        }
        return builtinNames.map { App(name: $0.0, bundle: $0.1) }
    }

    /// 사람이 보는 이름(번들 → 첫 한국어 이름)
    static func label(_ bundle: String) -> String {
        if bundle == OWN_BUNDLE { return "폴드 에이전트" }
        if bundle == SPRINGBOARD { return "홈 화면" }
        if let n = builtinNames.first(where: { $0.1 == bundle })?.0 { return n }
        if let n = apps().first(where: { $0.bundle == bundle })?.name { return n }
        return bundle.split(separator: ".").last.map(String.init) ?? bundle
    }

    /// open_app 이름 해석: 배운 별칭 → 번들 그대로 → 이름 정확히 → 이름 포함(가장 짧은 것) → 번들 일부
    static func resolve(_ name: String, kb: Knowledge) -> App? {
        let q = Knowledge.norm(name)
        if q.isEmpty { return nil }
        let list = apps()
        if let a = kb.aliasBundle(name) { return App(name: label(a), bundle: a) }
        let raw = name.trimmed
        if raw.contains("."), let hit = list.first(where: { $0.bundle == raw }) { return hit }
        if raw.contains("."), raw.split(separator: ".").count >= 3, !raw.contains(" ") { return App(name: label(raw), bundle: raw) }
        if let hit = list.first(where: { Knowledge.norm($0.name) == q }) { return hit }
        if let hit = list.filter({ Knowledge.norm($0.name).contains(q) }).min(by: { $0.name.count < $1.name.count }) { return hit }
        if let hit = list.first(where: { $0.bundle.lowercased().contains(q) }) { return hit }
        return nil
    }

    /// 시스템 프롬프트 「설치된 앱」 줄 — 번들마다 한 이름(한국어 우선)
    static func installedLine() -> String {
        var seen = Set<String>(); var names: [String] = []
        for a in apps() where !seen.contains(a.bundle) && a.bundle != SPRINGBOARD {
            seen.insert(a.bundle); names.append(label(a.bundle))
        }
        return names.sorted().joined(separator: ", ")
    }
}
