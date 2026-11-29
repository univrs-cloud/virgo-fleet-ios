import SwiftUI

struct IncomingLink: Equatable {
	let id = UUID()
	let url: URL
}

@main
struct FleetApp: App {
	@State private var link: IncomingLink?

	var body: some Scene {
		WindowGroup {
			FleetView(link: link)
				.ignoresSafeArea()
				.onOpenURL { url in
					link = IncomingLink(url: url)
				}
		}
		#if os(macOS)
		.defaultSize(width: 1440, height: 900)
		#endif
	}
}

#if os(macOS)
struct FleetView: NSViewControllerRepresentable {
	let link: IncomingLink?

	func makeNSViewController(context: Context) -> MacWebViewController {
		return MacWebViewController()
	}

	func updateNSViewController(_ controller: MacWebViewController, context: Context) {
		if let link {
			controller.open(link)
		}
	}
}
#else
struct FleetView: UIViewControllerRepresentable {
	let link: IncomingLink?

	func makeUIViewController(context: Context) -> WebViewController {
		return WebViewController()
	}

	func updateUIViewController(_ controller: WebViewController, context: Context) {
		if let link {
			controller.open(link)
		}
	}
}
#endif
