//
//  OpenedPackageImporter.swift
//  Feather
//

import UIKit
import UniformTypeIdentifiers
import NimbleExtensions

/// Imports `.ipa`/`.tipa` files that iOS hands to Feather ("Open with", a tap in Files,
/// AirDrop, the share sheet) through the same steps as Library → Import from Files.
///
/// The same file can be reported by both SwiftUI's `onOpenURL` and `OpenURLSceneDelegate`,
/// and picked up by the inbox scan, so repeats are dropped here.
@MainActor
final class OpenedPackageImporter {
	static let shared = OpenedPackageImporter()

	private static let _repeatInterval: TimeInterval = 3

	private var _active = Set<String>()
	private var _finished: [String: Date] = [:]

	/// - Parameter consumesSource: `url` is our own inbox copy; delete it once copied.
	func receive(_ url: URL, route: String, consumesSource: Bool = false) {
		let name = url.lastPathComponent

		// Must happen before returning to iOS, and be held until the copy is finished.
		let hasScope = url.startAccessingSecurityScopedResource()
		let key = Self._key(for: url)

		if _active.contains(key) || _finished[key].map({ Date().timeIntervalSince($0) < Self._repeatInterval }) == true {
			OpenLog.write("\(route): \(name) already handled")
			if hasScope {
				url.stopAccessingSecurityScopedResource()
			}
			return
		}

		let isInboxFile = consumesSource || url.path.contains("/Documents/Inbox/")
		if isInboxFile && !FileManager.default.fileExists(atPath: url.path) {
			OpenLog.write("\(route): \(name) is no longer in the inbox")
			if hasScope {
				url.stopAccessingSecurityScopedResource()
			}
			return
		}

		_active.insert(key)
		OpenLog.write("\(route): received \(name), security scope: \(hasScope), readable: \(FileManager.default.isReadableFile(atPath: url.path))")

		Task {
			await _import(url, isInboxFile: isInboxFile)
			if hasScope {
				url.stopAccessingSecurityScopedResource()
			}
			_active.remove(key)
			_finished[key] = Date()
		}
	}

	/// The file's identity on disk. Paths can't be compared: the same file arrives as both
	/// `/var/…` and `/private/var/…`. Only readable once security-scoped access has started.
	private static func _key(for url: URL) -> String {
		var info = stat()
		guard stat(url.path, &info) == 0 else {
			return url.standardizedFileURL.path
		}
		return "\(info.st_dev):\(info.st_ino)"
	}

	private func _import(_ url: URL, isInboxFile: Bool) async {
		let fileManager = FileManager.default
		let name = url.lastPathComponent

		guard Self.isPackageFile(url) else {
			OpenLog.write("\(name) is not an .ipa or .tipa")
			await _waitUntilPresentable()
			UIAlertController.showAlertWithOk(
				title: .localized("Error"),
				message: "Feather can't import \"\(name)\". Only .ipa and .tipa files are supported."
			)
			return
		}

		let copyDirectory = fileManager.temporaryDirectory
			.appendingPathComponent("FeatherOpenIn_\(UUID().uuidString)", isDirectory: true)

		// Shown in the download header right away, before the copy has finished.
		let download = DownloadManager.shared.startArchive(
			from: url,
			id: "FeatherManualDownload_\(UUID().uuidString)"
		)

		do {
			let localURL = try await Task.detached(priority: .userInitiated) {
				try Self._copy(url, into: copyDirectory)
			}.value
			OpenLog.write("\(name) copied")

			if isInboxFile {
				try? fileManager.removeItem(at: url)
			}

			await _waitUntilPresentable()
			NotificationCenter.default.post(name: .featherShowLibrary, object: nil)

			try DownloadManager.shared.handlePachageFile(url: localURL, dl: download) { error in
				try? fileManager.removeItem(at: copyDirectory)

				if let error {
					OpenLog.write("\(name) import failed: \(OpenLog.describe(error))")
				} else {
					OpenLog.write("\(name) imported")
					UINotificationFeedbackGenerator().notificationOccurred(.success)
				}
			}
		} catch {
			OpenLog.write("\(name) copy failed: \(OpenLog.describe(error))")
			try? fileManager.removeItem(at: copyDirectory)
			DownloadManager.shared.downloads.removeAll { $0.id == download.id }

			await _waitUntilPresentable()
			UINotificationFeedbackGenerator().notificationOccurred(.error)

			if isInboxFile {
				UIAlertController.showAlertWithOk(
					title: .localized("Error"),
					message: error.localizedDescription
				)
			} else {
				// Opened in place but unreadable: let the system file picker hand us a copy.
				PackagePickerFallback.shared.offer(for: url, error: error)
			}
		}
	}

	/// On a cold launch the file arrives before there is a window to present alerts on, and
	/// UIKit drops alerts presented then.
	private func _waitUntilPresentable() async {
		for _ in 0..<100 {
			if
				UIApplication.shared.applicationState == .active,
				let top = UIApplication.topViewController(),
				top.viewIfLoaded?.window != nil,
				!top.isBeingPresented,
				!top.isBeingDismissed
			{
				return
			}
			try? await Task.sleep(nanoseconds: 100_000_000)
		}
		OpenLog.write("timed out waiting for the window")
	}

	static func isPackageFile(_ url: URL) -> Bool {
		let pathExtension = url.pathExtension.lowercased()
		if pathExtension == "ipa" || pathExtension == "tipa" {
			return true
		}

		guard let contentType = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType else {
			return false
		}

		return [UTType.ipa, UTType.tipa, UTType("com.apple.itunes.ipa")]
			.compactMap { $0 }
			.contains { contentType.conforms(to: $0) }
	}

	/// Coordinates the read so files in iCloud Drive or another app's file provider are
	/// downloaded first. That can block for a while, so this must stay off the main thread.
	nonisolated private static func _copy(_ url: URL, into directory: URL) throws -> URL {
		let fileManager = FileManager.default
		try fileManager.createDirectoryIfNeeded(at: directory)

		var pathExtension = url.pathExtension.lowercased()
		if pathExtension != "ipa" && pathExtension != "tipa" {
			pathExtension = "ipa"
		}

		let destinationURL = directory
			.appendingPathComponent(url.deletingPathExtension().lastPathComponent)
			.appendingPathExtension(pathExtension)

		var coordinatorError: NSError?
		var copyError: Error?
		NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinatorError) { readURL in
			do {
				try fileManager.copyItem(at: readURL, to: destinationURL)
			} catch {
				copyError = error
			}
		}

		if let error = copyError ?? coordinatorError {
			throw error
		}

		return destinationURL
	}
}

/// Receives opened files straight from UIKit, for when SwiftUI's `onOpenURL` isn't called.
/// `feather://` links are left to `onOpenURL`.
final class OpenURLSceneDelegate: NSObject, UIWindowSceneDelegate {
	func scene(
		_ scene: UIScene,
		willConnectTo session: UISceneSession,
		options connectionOptions: UIScene.ConnectionOptions
	) {
		OpenLog.write("launched with \(connectionOptions.urlContexts.count) URL(s), \(connectionOptions.userActivities.count) activities")
		_receive(connectionOptions.urlContexts, route: "scene launch")
	}

	func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
		OpenLog.write("scene activity: \(userActivity.activityType)")
	}

	func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
		_receive(URLContexts, route: "scene open")
	}

	private func _receive(_ contexts: Set<UIOpenURLContext>, route: String) {
		for context in contexts where context.url.isFileURL {
			OpenedPackageImporter.shared.receive(context.url, route: route)
		}
	}
}

/// Documents/OpenLog.txt: a short trace of opened files that can be read in the Files app.
/// File names and errors only; never log `feather://` URLs, which can carry certificates.
enum OpenLog {
	private static let _maximumSize = 64 * 1024
	private static let _queue = DispatchQueue(label: "Feather.OpenLog")

	static func write(_ message: String) {
		let date = Date()
		_queue.async {
			let url = URL.documentsDirectory.appendingPathComponent("OpenLog.txt")
			var data = (try? Data(contentsOf: url)) ?? Data()
			if data.count > _maximumSize {
				data = Data(data.suffix(_maximumSize / 2))
			}
			data.append(Data("\(date.formatted(.iso8601)) \(message)\n".utf8))
			try? data.write(to: url, options: .atomic)
		}
	}

	/// iOS can refuse to hand files to an app whose signed identifier doesn't match its bundle ID.
	static func writeLaunch(options: [UIApplication.LaunchOptionsKey: Any]?) {
		let bundleID = Bundle.main.bundleIdentifier ?? "none"
		let signed = SharedInbox.entitlement("application-identifier") as? String
		// Drop the team prefix: the log may be shared.
		let signedID = signed?.split(separator: ".", maxSplits: 1).last.map(String.init) ?? "none"
		let info = Bundle.main.infoDictionary ?? [:]

		write("started: iOS \(UIDevice.current.systemVersion), build \((info["CFBundleVersion"] as? String ?? "?").prefix(7)), "
			+ "bundle ID \(bundleID), signed ID \(signedID), match: \(bundleID == signedID), "
			+ "document browser: \(info["UISupportsDocumentBrowser"] ?? "unset"), "
			+ "in place: \(info["LSSupportsOpeningDocumentsInPlace"] ?? "unset"), "
			+ "launch options: \(options?.keys.map(\.rawValue) ?? [])")
	}

	static func describe(_ error: Error) -> String {
		let error = error as NSError
		return "\(error.domain) \(error.code): \(error.localizedDescription)"
	}
}
