#if os(iOS)
import UIKit
import WebKit

final class WebViewController: UIViewController, WKNavigationDelegate, WKScriptMessageHandler, WKScriptMessageHandlerWithReply {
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
	private static let barsName = "univrsFleetBars"
	private static let barsScript = """
		(() => {
		if (location.origin !== '\(origin)') return;
		const canvas = document.createElement('canvas');
		canvas.width = 1;
		canvas.height = 1;
		const context = canvas.getContext('2d', { willReadFrequently: true });
		let last = '';
		let isQueued = false;
		let retries = 0;
		let lastElement = null;
		const parentOf = (node) => node.parentElement || node.getRootNode().host || null;
		const chainOf = (element) => {
		const chain = [];
		for (let node = element; node; node = parentOf(node)) chain.unshift(node);
		return chain;
		};
		const colorOf = (elements) => {
		context.fillStyle = '#fff';
		context.fillRect(0, 0, 1, 1);
		for (const element of elements) {
		context.fillStyle = 'transparent';
		context.fillStyle = getComputedStyle(element).backgroundColor;
		context.fillRect(0, 0, 1, 1);
		}
		const [r, g, b] = context.getImageData(0, 0, 1, 1).data;
		return [r, g, b];
		};
		const elementAt = (x, y) => {
		let element = document.elementFromPoint(x, y);
		while (element?.shadowRoot) {
		const inner = element.shadowRoot.elementFromPoint(x, y);
		if (!inner || inner === element) break;
		element = inner;
		}
		return element || document.body;
		};
		const sample = () => {
		isQueued = false;
		if (!document.body) return;
		let element = elementAt(innerWidth / 2, innerHeight - 1);
		if (element === document.documentElement && lastElement?.isConnected) {
		element = lastElement;
		}
		if (element === document.documentElement && retries < 60) {
		retries += 1;
		queue();
		return;
		}
		retries = 0;
		lastElement = element;
		const top = colorOf(chainOf(document.body));
		const bottom = colorOf(chainOf(element));
		const key = top.join() + '|' + bottom.join();
		if (key === last) return;
		last = key;
		window.webkit.messageHandlers.\(barsName).postMessage({ top, bottom });
		};
		const queue = () => {
		if (isQueued) return;
		isQueued = true;
		requestAnimationFrame(sample);
		};
		new MutationObserver(queue).observe(document.documentElement, { attributes: true, childList: true, subtree: true });
		addEventListener('DOMContentLoaded', queue);
		addEventListener('load', queue);
		addEventListener('resize', queue);
		addEventListener('scroll', queue, { capture: true, passive: true });
		addEventListener('transitionend', queue, { capture: true });
		matchMedia('(prefers-color-scheme: dark)').addEventListener('change', queue);
		})();
		"""

	private let webView: WKWebView
	private let bottomBar = UIView()
	private let refreshControl = UIRefreshControl()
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
		contentController.addUserScript(WKUserScript(source: Self.barsScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .defaultClient))
		contentController.add(self, contentWorld: .defaultClient, name: Self.barsName)
	}

	required init?(coder: NSCoder) {
		return nil
	}

	override func viewDidLoad() {
		super.viewDidLoad()
		view.backgroundColor = UIColor(named: "Background")
		webView.isOpaque = false
		webView.backgroundColor = .clear
		webView.allowsBackForwardNavigationGestures = true
		webView.navigationDelegate = self
		webView.scrollView.alwaysBounceVertical = true
		if ProcessInfo.processInfo.isiOSAppOnMac {
			webView.scrollView.contentInsetAdjustmentBehavior = .never
		}
		#if DEBUG
		webView.isInspectable = true
		#endif
		webView.scrollView.refreshControl = refreshControl
		refreshControl.addTarget(self, action: #selector(refresh), for: .valueChanged)
		bottomBar.backgroundColor = view.backgroundColor
		bottomBar.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(bottomBar)
		webView.translatesAutoresizingMaskIntoConstraints = false
		view.addSubview(webView)
		NSLayoutConstraint.activate([
			webView.topAnchor.constraint(equalTo: ProcessInfo.processInfo.isiOSAppOnMac ? view.topAnchor : view.safeAreaLayoutGuide.topAnchor),
			webView.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor),
			webView.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor),
			webView.bottomAnchor.constraint(equalTo: ProcessInfo.processInfo.isiOSAppOnMac ? view.bottomAnchor : view.keyboardLayoutGuide.topAnchor),
			bottomBar.topAnchor.constraint(equalTo: webView.bottomAnchor),
			bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
			bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
			bottomBar.bottomAnchor.constraint(equalTo: view.bottomAnchor)
		])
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

	@objc private func refresh() {
		webView.reload()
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
		UIApplication.shared.open(url, options: [:], completionHandler: nil)
		return .cancel
	}

	func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
		refreshControl.endRefreshing()
	}

	func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
		refreshControl.endRefreshing()
	}

	func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
		refreshControl.endRefreshing()
	}

	func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
		webView.reload()
	}

	func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
		guard message.frameInfo.isMainFrame, Self.isFleet(message.frameInfo.securityOrigin), let colors = message.body as? [String: [Int]] else {
			return
		}
		if let top = colors["top"].flatMap(Self.color) {
			view.backgroundColor = top
		}
		if let bottom = colors["bottom"].flatMap(Self.color) {
			bottomBar.backgroundColor = bottom
		}
	}

	func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) async -> (Any?, String?) {
		guard message.frameInfo.isMainFrame, Self.isFleet(message.frameInfo.securityOrigin), let data = message.body as? String else {
			return (nil, nil)
		}
		return (await biometricBridge.handle(data), nil)
	}

	private static func color(_ rgb: [Int]) -> UIColor? {
		guard rgb.count == 3 else {
			return nil
		}
		return UIColor(red: CGFloat(rgb[0]) / 255, green: CGFloat(rgb[1]) / 255, blue: CGFloat(rgb[2]) / 255, alpha: 1)
	}

	private static func isFleet(_ url: URL) -> Bool {
		return url.scheme?.lowercased() == "https" && url.host?.lowercased() == host
	}

	private static func isFleet(_ origin: WKSecurityOrigin) -> Bool {
		return origin.protocol.lowercased() == "https" && origin.host.lowercased() == host
	}
}
#endif
