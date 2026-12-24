//
//  PackagePickerFallback.swift
//  Feather
//

import UIKit
import UniformTypeIdentifiers
import NimbleExtensions

/// Fallback for "Open with Feather" / tapping an `.ipa` in Files or Safari when iOS won't let
/// Feather read the file in place (seen on re-signed installs whose bundle ID doesn't match
/// their provisioning profile).
///
/// The system file picker runs out of process and hands Feather a private copy, so it works
/// regardless of how Feather was signed. We open it in the file's folder so it's one more tap.
final class PackagePickerFallback: NSObject, UIDocumentPickerDelegate {
	static let shared = PackagePickerFallback()

	func offer(for url: URL, error: Error) {
		let choose = UIAlertAction(title: .localized("Choose File"), style: .default) { _ in
			self._presentPicker(startingAt: url.deletingLastPathComponent())
		}
		let cancel = UIAlertAction(title: .localized("Cancel"), style: .cancel)

		UIAlertController.showAlert(
			title: .localized("Import"),
			message: "iOS didn't let Feather open \"\(url.lastPathComponent)\" directly "
				+ "(\(error.localizedDescription)). Pick it once more to import it.",
			actions: [choose, cancel]
		)
	}

	private func _presentPicker(startingAt directory: URL) {
		let types = [UTType.ipa, UTType.tipa, UTType("com.apple.itunes.ipa")].compactMap { $0 }
		let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
		picker.allowsMultipleSelection = true
		picker.directoryURL = directory
		picker.delegate = self
		UIApplication.topViewController()?.present(picker, animated: true)
	}

	func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
		guard !urls.isEmpty else { return }
		NotificationCenter.default.post(name: .featherShowLibrary, object: nil)
		DownloadManager.shared.importPackageFiles(urls)
	}
}
