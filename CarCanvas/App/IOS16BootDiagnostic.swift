#if CARCANVAS_IOS16_TROLLSTORE
import UIKit
import SwiftUI

/// Only fixed stage identifiers go to the independent C trace, never errors,
/// cache paths, filenames or file contents. This helper has no stored state.
private enum IOS16BootTrace {
    static func mark(_ stage: String) {
        stage.withCString { CCBootTraceMark($0) }
    }

    static func snapshot() -> String {
        CCBootTraceSnapshot() as String? ?? ""
    }

    static func path() -> String {
        CCBootTracePath() as String? ?? ""
    }
}

/// Deliberately no SwiftUI App/Scene, singleton properties or startup scan.
@main
@MainActor
final class IOS16BootDiagnosticAppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    override init() {
        IOS16BootTrace.mark("delegate_init_before")
        super.init()
        IOS16BootTrace.mark("delegate_init_after")
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        IOS16BootTrace.mark("did_finish_launching_before")
        IOS16BootTrace.mark("boot_trace_prepare_before")
        CCBootTracePrepare()
        IOS16BootTrace.mark("boot_trace_prepare_after")
        IOS16BootTrace.mark("uikit_root_construct_before")
        let root = IOS16BootDiagnosticViewController()
        let bootstrapWindow = UIWindow(frame: UIScreen.main.bounds)
        bootstrapWindow.rootViewController = root
        window = bootstrapWindow
        IOS16BootTrace.mark("uikit_root_construct_after")
        IOS16BootTrace.mark("window_visible_before")
        bootstrapWindow.makeKeyAndVisible()
        IOS16BootTrace.mark("window_visible_after")
        IOS16BootTrace.mark("did_finish_launching_after")
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        IOS16BootTrace.mark("application_did_become_active")
        (window?.rootViewController as? IOS16BootDiagnosticViewController)?.refreshTrace()
    }

    func applicationWillResignActive(_ application: UIApplication) {
        IOS16BootTrace.mark("application_will_resign_active")
    }

    func applicationDidEnterBackground(_ application: UIApplication) {
        // Never clear the persistent boot trace on a lifecycle transition.
        IOS16BootTrace.mark("application_did_enter_background")
    }
}

@MainActor
private final class IOS16BootDiagnosticViewController: UIViewController {
    private let buildLabel = UILabel()
    private let readinessLabel = UILabel()
    private let statusLabel = UILabel()
    private let traceLabel = UILabel()
    private let minimalButton = UIButton(type: .system)
    private let originalButton = UIButton(type: .system)
    private let scanButton = UIButton(type: .system)
    private let shareButton = UIButton(type: .system)
    private var scanInProgress = false
    private var hostedKind: HostedKind?

    private enum HostedKind { case minimal, original }

    override func viewDidLoad() {
        IOS16BootTrace.mark("uikit_root_view_did_load_before")
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        let scroll = UIScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(stack)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor, constant: 20),
            stack.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor, constant: -20),
            stack.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor, constant: 20),
            stack.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor, constant: -20),
            stack.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor, constant: -40)
        ])

        let heading = label("CarCanvas 16 启动诊断", style: .title1)
        stack.addArrangedSubview(heading)
        configureLabel(buildLabel, style: .footnote)
        stack.addArrangedSubview(buildLabel)
        stack.addArrangedSubview(label("只读实验包。此页不自动扫描，也不初始化原应用单例。阶段记录仅帮助定位停止位置，不代表故障根因。", style: .body))
        configureLabel(readinessLabel, style: .footnote)
        readinessLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(readinessLabel)
        configureLabel(statusLabel, style: .body)
        statusLabel.text = "UIKit 启动页已构建，等待显示。请按需逐项测试。"
        stack.addArrangedSubview(statusLabel)

        configureButton(minimalButton, title: "1 · 测试最小 SwiftUI Text", action: #selector(openMinimalSwiftUI))
        configureButton(originalButton, title: "2 · 打开原应用界面", action: #selector(openOriginalUI))
        configureButton(scanButton, title: "3 · 手动扫描容器", action: #selector(scanContainer))
        configureButton(shareButton, title: "4 · 分享启动阶段日志", action: #selector(shareTrace))
        [minimalButton, originalButton, scanButton, shareButton].forEach { stack.addArrangedSubview($0) }
        stack.addArrangedSubview(label("完整界面可能触发现有任务并读取缓存；目标缓存写入仍由全局只读策略拒绝。应用自身设置、历史记录及诊断日志不属于目标缓存写入。手动扫描会复用解析器的会话结果，且不与另一轮扫描并发。", style: .footnote))
        stack.addArrangedSubview(label("启动阶段（可上下滚动）", style: .headline))
        configureLabel(traceLabel, style: .caption1)
        traceLabel.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        traceLabel.textColor = .secondaryLabel
        stack.addArrangedSubview(traceLabel)
        IOS16BootTrace.mark("uikit_root_view_did_load_after")
        refreshTrace()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        IOS16BootTrace.mark("uikit_root_view_did_appear")
        if statusLabel.text == "UIKit 启动页已构建，等待显示。请按需逐项测试。" {
            statusLabel.text = "UIKit 启动页已显示。请按需逐项测试。"
        }
        refreshTrace()
    }

    func refreshTrace() {
        guard isViewLoaded else { return }
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        let commit = bundle.object(forInfoDictionaryKey: "CarCanvasBuildCommit") as? String ?? "未写入"
        buildLabel.text = "版本 \(version) · 构建 \(build)\ncommit \(commit.prefix(12))"
        let ready = CCBootTraceIsReady() != 0
        let path = IOS16BootTrace.path()
        readinessLabel.text = "持久日志：\(ready ? "已就绪" : "未就绪（不等于已定位原因）")\n路径：\(path.isEmpty ? "不可用" : path)"
        let snapshot = IOS16BootTrace.snapshot()
        // Display a bounded tail; sharing below uses the whole C-bounded snapshot.
        traceLabel.text = snapshot.isEmpty ? "暂无可读取的阶段记录。" : String(snapshot.suffix(12_000))
        updateButtons()
    }

    private func label(_ text: String, style: UIFont.TextStyle) -> UILabel {
        let result = UILabel()
        configureLabel(result, style: style)
        result.text = text
        return result
    }

    private func configureLabel(_ label: UILabel, style: UIFont.TextStyle) {
        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: style)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .label
    }

    private func configureButton(_ button: UIButton, title: String, action: Selector) {
        var configuration = UIButton.Configuration.tinted()
        configuration.title = title
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 12, bottom: 12, trailing: 12)
        button.configuration = configuration
        button.titleLabel?.numberOfLines = 0
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func updateButtons() {
        // A share sheet can be dismissed without another root viewDidAppear.
        // Keep underlying controls usable afterward; action guards also reject
        // a still-presented controller or an in-flight presentation.
        let canTest = !scanInProgress && hostedKind == nil
        minimalButton.isEnabled = canTest
        originalButton.isEnabled = canTest
        scanButton.isEnabled = canTest
        shareButton.isEnabled = true
    }

    private var canStartTest: Bool {
        !scanInProgress && hostedKind == nil && presentedViewController == nil
    }

    @objc private func openMinimalSwiftUI() {
        guard canStartTest else { return }
        IOS16BootTrace.mark("minimal_swiftui_text_construct_before")
        let content = Text("最小 SwiftUI Text 已显示")
        IOS16BootTrace.mark("minimal_swiftui_text_construct_after")
        IOS16BootTrace.mark("minimal_host_construct_before")
        let host = IOS16DiagnosticHostingController(rootView: content)
        IOS16BootTrace.mark("minimal_host_construct_after")
        presentHost(host, kind: .minimal, title: "最小 SwiftUI")
    }

    @objc private func openOriginalUI() {
        guard canStartTest else { return }
        // This is the only diagnostic entry that starts the old memory logger.
        // Its lifecycle observers may clear CCLog, never the independent C trace.
        IOS16BootTrace.mark("original_cclog_start_before")
        CCLog.startSession()
        IOS16BootTrace.mark("original_cclog_start_after")
        IOS16BootTrace.mark("settings_singleton_before")
        let settings = SettingsStore.shared
        IOS16BootTrace.mark("settings_singleton_after")
        IOS16BootTrace.mark("history_singleton_before")
        let history = HistoryStore.shared
        IOS16BootTrace.mark("history_singleton_after")
        IOS16BootTrace.mark("original_root_construct_before")
        let content = RootView()
            .environmentObject(settings)
            .environmentObject(history)
        IOS16BootTrace.mark("original_root_construct_after")
        IOS16BootTrace.mark("original_host_construct_before")
        let host = IOS16DiagnosticHostingController(rootView: content)
        IOS16BootTrace.mark("original_host_construct_after")
        presentHost(host, kind: .original, title: "原应用 · 只读实验")
    }

    private func presentHost(_ host: UIViewController, kind: HostedKind, title: String) {
        hostedKind = kind
        host.title = title
        host.navigationItem.leftBarButtonItem = UIBarButtonItem(
            barButtonSystemItem: .close, target: self, action: #selector(closeHostedUI))
        let navigation = UINavigationController(rootViewController: host)
        navigation.modalPresentationStyle = .fullScreen
        navigation.isModalInPresentation = true
        statusLabel.text = kind == .minimal
            ? "已构建最小 SwiftUI，正在显示。"
            : "已构建原界面；其现有任务可能读取缓存。目标缓存写入仍被全局拒绝。"
        IOS16BootTrace.mark("host_present_before")
        present(navigation, animated: true) { [weak self] in
            IOS16BootTrace.mark("host_present_after")
            self?.refreshTrace()
        }
        updateButtons()
    }

    @objc private func closeHostedUI() {
        guard hostedKind != nil, presentedViewController != nil else { return }
        IOS16BootTrace.mark("host_close_before")
        dismiss(animated: true) { [weak self] in
            IOS16BootTrace.mark("host_close_after")
            self?.hostedKind = nil
            self?.statusLabel.text = "已返回 UIKit 诊断页。关闭界面不保证取消原界面的既有后台任务。"
            self?.refreshTrace()
        }
    }

    @objc private func scanContainer() {
        guard canStartTest else { return }
        scanInProgress = true
        statusLabel.text = "手动解析中；不会同时启动第二轮。此操作可能复用会话缓存，请稍候。"
        IOS16BootTrace.mark("manual_scan_requested")
        updateButtons()
        // No Task/static scan is created during bootstrap. The resolver itself
        // serializes discovery across callers, including tasks from the old UI.
        DispatchQueue.global(qos: .utility).async { [weak self] in
            IOS16BootTrace.mark("manual_resolver_construct_before")
            let resolver = ContainerResolver()
            IOS16BootTrace.mark("manual_resolver_construct_after")
            IOS16BootTrace.mark("manual_resolve_before")
            let message: String
            do {
                let resolved = try resolver.resolve()
                IOS16BootTrace.mark("manual_resolve_after_success")
                message = "解析成功：\(resolved.files.count) 个缓存目标（可能来自会话缓存）。未请求修改目标缓存。"
            } catch {
                IOS16BootTrace.mark("manual_resolve_after_failure")
                // Localized diagnostics stay on screen, not in boot stage marks.
                message = "解析失败：\(error.localizedDescription)"
            }
            DispatchQueue.main.async { [weak self] in
                guard let self = self else { return }
                self.scanInProgress = false
                self.statusLabel.text = message
                IOS16BootTrace.mark("manual_scan_ui_updated")
                self.refreshTrace()
            }
        }
    }

    @objc private func shareTrace() {
        guard presentedViewController == nil else { return }
        IOS16BootTrace.mark("boot_trace_share_requested")
        let snapshot = IOS16BootTrace.snapshot()
        // Share text only: do not hand a path (possibly replaced with a symlink)
        // to a share extension and do not read arbitrary files from Swift.
        let text = snapshot.isEmpty ? "CarCanvas 16：暂无可读取的启动阶段记录。" : snapshot
        let activity = UIActivityViewController(activityItems: [text], applicationActivities: nil)
        if let popover = activity.popoverPresentationController {
            popover.sourceView = shareButton
            popover.sourceRect = shareButton.bounds
        }
        activity.completionWithItemsHandler = { [weak self] _, _, _, _ in
            DispatchQueue.main.async {
                IOS16BootTrace.mark("boot_trace_share_finished")
                self?.refreshTrace()
            }
        }
        present(activity, animated: true)
        refreshTrace()
    }
}

/// Its lifecycle records distinguish construction from actually appearing.
@MainActor
private final class IOS16DiagnosticHostingController<Content: View>: UIHostingController<Content> {
    override func viewDidAppear(_ animated: Bool) {
        IOS16BootTrace.mark("swiftui_host_view_did_appear_before")
        super.viewDidAppear(animated)
        IOS16BootTrace.mark("swiftui_host_view_did_appear_after")
    }
}
#endif
