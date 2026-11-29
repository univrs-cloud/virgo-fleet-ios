#if os(macOS)
import AppKit
import WebKit

final class MacWebViewController: NSViewController, WKNavigationDelegate, WKScriptMessageHandlerWithReply {
	private static let host = "fleet.univrs.cloud"
	private static let origin = "https://" + host
	private static let bridgeName = "univrsFleet"
	private static let bridgeScript = """
		(() => {
		if (location.origin !== '\(origin)') return;
		const handler = window.webkit.messageHandlers.\(bridgeName);
		const bridge = new EventTarget();
		bridge.postMessage = (data) => {
		handler.postMessage(String(data)).then((reply) => {
		if (reply) bridge.dispatchEvent(new MessageEvent('message', { data: reply }));
		});
		};
		Object.defineProperty(window, '\(bridgeName)', { value: bridge });
		})();
		"""

	private let webView: WKWebView
	private let biometricBridge = BiometricBridge()
	private var openedLinkId: UUID?

	init() {
		let contentController = WKUserContentController()
		let configuration = WKWebViewConfiguration()
		configuration.userContentController = contentController
		webView = WKWebView(frame: .zero, configuration: configuration)
		super.init(nibName: nil, bundle: nil)
		contentController.addUserScript(WKUserScript(source: Self.bridgeScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .page))
		contentController.addScriptMessageHandler(self, contentWorld: .page, name: Self.bridgeName)
	}

	required init?(coder: NSCoder) {
		return nil
	}

	override func loadView() {
		view = webView
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		webView.allowsBackForwardNavigationGestures = true
		webView.navigationDelegate = self
		#if DEBUG
		webView.isInspectable = true
		#endif
		webView.load(URLRequest(url: URL(string: Self.origin + "/")!))
	}

	func open(_ link: IncomingLink) {
		guard link.id != openedLinkId else {
			return
		}
		openedLinkId = link.id
		loadViewIfNeeded()
		if Self.isFleet(link.url) {
			webView.load(URLRequest(url: link.url))
		}
	}

	func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
		guard let url = navigationAction.request.url else {
			return .cancel
		}
		let isMainFrame = navigationAction.targetFrame?.isMainFrame
		if isMainFrame == false {
			return .allow
		}
		if Self.isFleet(url) {
			if isMainFrame == nil {
				webView.load(navigationAction.request)
				return .cancel
			}
			return .allow
		}
		NSWorkspace.shared.open(url)
		return .cancel
	}

	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		webView.reload()
	}

	func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
		guard message.frameInfo.isMainFrame, Self.isFleet(message.frameInfo.securityOrigin), let data = message.body as? String else {
			return (nil, nil)
		}
		return (await biometricBridge.handle(data), nil)
	}

	private static func isFleet(_ url: URL) -> Bool {
		return url.scheme?.lowercased() == "https" && url.host?.lowercased() == host
	}

	private static func isFleet(_ origin: WKSecurityOrigin) -> Bool {
		return origin.protocol.lowercased() == "https" && origin.host.lowercased() == host
	}
}
#endif
