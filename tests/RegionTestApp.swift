import Foundation
import SwiftUI
import WebKit

struct NativeRegionResult: Codable {
    let locale: String
    let languages: [String]
    let timeZone: String
    let abbreviation: String
    let offset: Int
    let defaultsLocale: String
    let globalDefaultsLocale: String
    let globalDefaultsLanguages: [String]
    let enumeratedDefaultsLocale: String
    let cfLocale: String
    let cfTimeZone: String
    let posixOffset: Int
    let timeZoneLink: String

    static func read() -> NativeRegionResult {
        let now = Date()
        let zone = TimeZone.current
        let cfLocale = CFLocaleCopyCurrent().map { CFLocaleGetIdentifier($0)?.rawValue as String? ?? "" } ?? ""
        let cfZone = CFTimeZoneCopyDefault().map { CFTimeZoneGetName($0) as String } ?? ""
        var parts = tm()
        var seconds = time(nil)
        localtime_r(&seconds, &parts)
        return NativeRegionResult(
            locale: Locale.current.identifier,
            languages: Locale.preferredLanguages,
            timeZone: zone.identifier,
            abbreviation: zone.abbreviation(for: now) ?? "",
            offset: zone.secondsFromGMT(for: now),
            defaultsLocale: UserDefaults.standard.string(forKey: "AppleLocale") ?? "",
            globalDefaultsLocale: CFPreferencesCopyValue("AppleLocale" as CFString,
                kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? String ?? "",
            globalDefaultsLanguages: CFPreferencesCopyValue("AppleLanguages" as CFString,
                kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? [String] ?? [],
            enumeratedDefaultsLocale: UserDefaults.standard.dictionaryRepresentation()["AppleLocale"] as? String ?? "",
            cfLocale: cfLocale,
            cfTimeZone: cfZone,
            posixOffset: Int(parts.tm_gmtoff),
            timeZoneLink: (try? FileManager.default.destinationOfSymbolicLink(atPath: "/etc/localtime")) ?? ""
        )
    }
}

struct BrowserRegionResult: Codable {
    let locale: String
    let languages: [String]
    let timeZone: String
    let offset: Int
    let dateString: String
    let userAgent: String
}

@MainActor
final class RegionTestController: NSObject, ObservableObject, WKNavigationDelegate, WKScriptMessageHandler {
    @Published var native = NativeRegionResult.read()
    @Published var browser: BrowserRegionResult?
    @Published var status = "正在读取网页值…"
    @Published var resultURL: URL?
    let webView = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())

    override init() {
        super.init()
        webView.navigationDelegate = self
        webView.configuration.userContentController.add(self, name: "regionResult")
        webView.setValue(false, forKey: "drawsBackground")
        if CommandLine.arguments.contains("--web-hook") {
            installWebRegionHook()
        }
    }

    private func installWebRegionHook() {
        let environment = ProcessInfo.processInfo.environment
        let locale = environment["SPOOF_LOCALE"] ?? "en_US"
        let languages = (environment["SPOOF_LANGUAGES"] ?? "en-US").components(separatedBy: ",")
        let timeZone = environment["SPOOF_TIMEZONE"] ?? "America/New_York"
        let script = """
        (() => {
            const locale = \(json(locale));
            const languages = \(json(languages));
            const timeZone = \(json(timeZone));
            const resolved = Intl.DateTimeFormat.prototype.resolvedOptions;
            Intl.DateTimeFormat.prototype.resolvedOptions = function (...args) {
                return Object.assign(resolved.apply(this, args), {locale: languages[0], timeZone});
            };
            Object.defineProperty(Navigator.prototype, 'language', {get: () => languages[0], configurable: true});
            Object.defineProperty(Navigator.prototype, 'languages', {get: () => languages.slice(), configurable: true});
            const NativeDate = Date;
            const formatter = new Intl.DateTimeFormat('en-US', {
                timeZone, year: 'numeric', month: '2-digit', day: '2-digit',
                hour: '2-digit', minute: '2-digit', second: '2-digit', hourCycle: 'h23'
            });
            function shifted(value) {
                const fields = Object.fromEntries(formatter.formatToParts(new NativeDate(value))
                    .filter(part => part.type !== 'literal').map(part => [part.type, part.value]));
                return new NativeDate(Date.UTC(+fields.year, +fields.month - 1, +fields.day,
                    +fields.hour, +fields.minute, +fields.second));
            }
            class RegionDate extends NativeDate {
                constructor(...args) {
                    if (args.length === 0) super();
                    else if (args.length === 1) super(args[0]);
                    else super(...args);
                }
                getTimezoneOffset() {
                    const actual = new NativeDate(this.valueOf());
                    return Math.round((actual.valueOf() - shifted(actual).valueOf()) / 60000);
                }
                toString() {
                    const date = shifted(this.valueOf());
                    const suffix = this.getTimezoneOffset() === 300 ? 'GMT-0500 (Eastern Standard Time)' : 'GMT-0400 (Eastern Daylight Time)';
                return date.toUTCString().replace('GMT', suffix).replace(/, /, ' ');
                }
                static now() { return NativeDate.now(); }
                static UTC(...args) { return NativeDate.UTC(...args); }
                static parse(...args) { return NativeDate.parse(...args); }
            }
            Object.setPrototypeOf(RegionDate, NativeDate);
            Date = RegionDate;
        })();
        """
        webView.configuration.userContentController.addUserScript(
            WKUserScript(source: script, injectionTime: .atDocumentStart, forMainFrameOnly: false)
        )
    }

    private func json(_ value: Any) -> String {
        if let value = value as? String {
            return "\"" + value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let strings = (value as? [String]) ?? []
        return "[" + strings.map { json($0) }.joined(separator: ",") + "]"
    }

    func load() {
        guard let page = Bundle.main.url(forResource: "index", withExtension: "html") else {
            status = "缺少测试页面"
            return
        }
        webView.loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        status = "网页已加载，正在读取 JavaScript 结果…"
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        status = "网页加载失败：\(error.localizedDescription)"
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "regionResult", let body = message.body as? [String: Any] else { return }
        let result = BrowserRegionResult(
            locale: body["locale"] as? String ?? "",
            languages: body["languages"] as? [String] ?? [],
            timeZone: body["timeZone"] as? String ?? "",
            offset: body["offset"] as? Int ?? 0,
            dateString: body["dateString"] as? String ?? "",
            userAgent: body["userAgent"] as? String ?? ""
        )
        browser = result
        status = "已收到原生与网页结果"
        save()
    }

    private func save() {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--result"), arguments.indices.contains(index + 1) else { return }
        let url = URL(fileURLWithPath: arguments[index + 1])
        let native = NativeRegionResult.read()
        let payload: [String: Any] = [
            "native": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(native)),
            "browser": try! JSONSerialization.jsonObject(with: JSONEncoder().encode(browser!))
        ]
        do {
            let data = try JSONSerialization.data(withJSONObject: payload, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: url)
            resultURL = url
            status = "结果已保存：\(url.lastPathComponent)"
        } catch { status = "结果保存失败：\(error.localizedDescription)" }
    }
}

struct RegionTestView: View {
    @ObservedObject var controller: RegionTestController
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Dolos 地区覆盖验证").font(.title2).bold()
            Text(controller.status).font(.caption).foregroundStyle(.secondary)
            if let browser = controller.browser {
                Text("原生：\(controller.native.locale) · \(controller.native.timeZone)")
                Text("网页：\(browser.locale) · \(browser.timeZone)")
                Text("网页语言：\(browser.languages.joined(separator: ", "))")
                Text("网页 UTC 偏移：\(browser.offset) 分钟")
            } else {
                Text("原生语言：\(controller.native.languages.joined(separator: ", "))")
                Text("原生 Locale：\(controller.native.locale)")
                Text("原生时区：\(controller.native.timeZone)")
                ProgressView().controlSize(.small)
            }
            if let url = controller.resultURL {
                Text(url.path).font(.caption).textSelection(.enabled)
            }
        }
        .padding()
        .frame(minWidth: 580, minHeight: 200)
    }
}

@main
struct RegionTestApp: App {
    var body: some Scene {
        WindowGroup("Dolos 地区覆盖验证") {
            RegionTestRootView()
        }
        .defaultSize(width: 620, height: 260)
    }
}

struct RegionTestRootView: View {
    @StateObject private var controller: RegionTestController
    init() {
        _controller = StateObject(wrappedValue: RegionTestController())
    }
    var body: some View {
        RegionTestView(controller: controller).onAppear { controller.load() }
    }
}
