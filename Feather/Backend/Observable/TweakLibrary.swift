//
//  TweakLibrary.swift
//  Feather
//

import Foundation
import CryptoKit
import NimbleExtensions

/// A tweak Feather can download into the library on demand.
struct TweakCatalogEntry: Identifiable, Hashable {
	var id: String { fileName }
	let fileName: String
	let title: String
	let summary: String
	let url: URL
	/// Expected SHA-256 of the file, checked after download.
	let sha256: String
}

/// Saved tweaks (`.dylib` / `.deb`) kept in `Documents/Tweaks`, so they can be switched on
/// when signing instead of being imported again every time.
final class TweakLibrary: ObservableObject {
	static let shared = TweakLibrary()

	@Published private(set) var files: [URL] = []
	@Published private(set) var downloading: Set<String> = []

	private let _fileManager = FileManager.default

	init() {
		refresh()
	}

	var directory: URL { _fileManager.tweaks }

	func refresh() {
		try? _fileManager.createDirectoryIfNeeded(at: directory)
		let contents = (try? _fileManager.contentsOfDirectory(
			at: directory,
			includingPropertiesForKeys: nil,
			options: [.skipsHiddenFiles]
		)) ?? []

		let found = contents
			.filter { ["dylib", "deb"].contains($0.pathExtension.lowercased()) }
			.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }

		DispatchQueue.main.async { self.files = found }
	}

	func url(for fileName: String) -> URL {
		directory.appendingPathComponent(fileName)
	}

	func contains(_ fileName: String) -> Bool {
		_fileManager.fileExists(atPath: url(for: fileName).path)
	}

	/// Copies picked files into the library and returns their file names.
	@discardableResult
	func importFiles(_ urls: [URL]) -> [String] {
		try? _fileManager.createDirectoryIfNeeded(at: directory)
		var names: [String] = []

		for source in urls {
			let accessing = source.startAccessingSecurityScopedResource()
			defer { if accessing { source.stopAccessingSecurityScopedResource() } }

			let destination = url(for: source.lastPathComponent)
			try? _fileManager.removeFileIfNeeded(at: destination)
			if (try? _fileManager.copyItem(at: source, to: destination)) != nil {
				names.append(destination.lastPathComponent)
			}
		}

		refresh()
		return names
	}

	func delete(_ fileName: String) {
		try? _fileManager.removeFileIfNeeded(at: url(for: fileName))
		refresh()
	}

	/// Downloads a catalog entry into the library, verifying its checksum.
	func download(_ entry: TweakCatalogEntry) async throws {
		await MainActor.run { _ = downloading.insert(entry.fileName) }
		defer { Task { @MainActor in self.downloading.remove(entry.fileName) } }

		let (temporaryURL, response) = try await URLSession.shared.download(from: entry.url)
		defer { try? _fileManager.removeItem(at: temporaryURL) }

		if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
			throw TweakLibraryError.badResponse(http.statusCode)
		}

		let data = try Data(contentsOf: temporaryURL)
		let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
		guard digest == entry.sha256 else {
			throw TweakLibraryError.checksumMismatch(entry.fileName)
		}

		try _fileManager.createDirectoryIfNeeded(at: directory)
		let destination = url(for: entry.fileName)
		try? _fileManager.removeFileIfNeeded(at: destination)
		try data.write(to: destination)
		refresh()
	}

	/// Copies the chosen library tweaks to a temporary folder (signing consumes the files it
	/// injects) and returns those copies.
	func stagedCopies(of fileNames: [String]) throws -> [URL] {
		guard !fileNames.isEmpty else { return [] }

		let staging = _fileManager.temporaryDirectory
			.appendingPathComponent("FeatherLibraryTweak_\(UUID().uuidString)", isDirectory: true)
		try _fileManager.createDirectoryIfNeeded(at: staging)

		return try fileNames.compactMap { name in
			let source = url(for: name)
			guard _fileManager.fileExists(atPath: source.path) else { return nil }
			let copy = staging.appendingPathComponent(name)
			try _fileManager.copyItem(at: source, to: copy)
			return copy
		}
	}
}

enum TweakLibraryError: LocalizedError {
	case badResponse(Int)
	case checksumMismatch(String)

	var errorDescription: String? {
		switch self {
		case .badResponse(let code): "Download failed (HTTP \(code))."
		case .checksumMismatch(let name): "\(name) didn't match its expected checksum, so it wasn't saved."
		}
	}
}

// MARK: - Catalog

extension TweakLibrary {
	/// Tweaks from github.com/rifty600/dylibs, pinned to commit 1bf9026 with their checksums.
	/// Purchase/subscription unlockers, game cheats and cracked tweaks from that repo are
	/// deliberately not listed.
	static let catalog: [TweakCatalogEntry] = {
		let base = "https://raw.githubusercontent.com/rifty600/dylibs/1bf9026a86b47d306ea79bd0060c5131e418fd19/"
		func entry(_ file: String, _ title: String, _ summary: String, _ sha: String) -> TweakCatalogEntry {
			let encoded = file.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file
			return TweakCatalogEntry(fileName: file, title: title, summary: summary, url: URL(string: base + encoded)!, sha256: sha)
		}
		return [
			entry("FilePickerFix.dylib", "FilePickerFix",
				  "Fixes the document/file picker in re-signed apps.",
				  "be11843653b9649098b1c6b9f08b4ea995c539d9a832c523915762a0a9236588"),
			entry("NetworkBlocker(adblocker).dylib", "NetworkBlocker",
				  "Blocks ad and tracking network requests.",
				  "ed45cd35cf97d1aa69cd975e6dfe49c69e03e1eeaaee2215d19ea422f2070a6d"),
			entry("StopReviews.dylib", "StopReviews",
				  "Hides App Store review prompts. Needs libsubstrate.dylib in the app.",
				  "97edccfba5f467c7ff65357d5052443d5a34a8d46a65cf6eb4dbf33dd1e06ab8"),
			entry("YTLitePlus.dylib", "YTLitePlus",
				  "YouTube tweak bundle (YouTube only).",
				  "41c79bbccdbf06d697efaa15ad52d1af30a4e829a555d54512cc368872a38027"),
			entry("YouPiP.dylib", "YouPiP",
				  "Picture-in-Picture for YouTube.",
				  "1d449a3ad572dfaaa40b261923b4179cdd5884baf2bd20c653df3f7094448993"),
			entry("YouTubeDislikesReturn.dylib", "Return YouTube Dislike",
				  "Shows dislike counts on YouTube.",
				  "c2c2323e69841495ad58fe283e64df993c34816ff114f1f41d591ddf0e3cb684"),
			entry("iSponsorBlock.dylib", "iSponsorBlock",
				  "Skips sponsor segments on YouTube. Needs libcolorpicker.dylib in the app.",
				  "0215fac4e852daa2582b1fb9ad2fb28abb2b2ff7e3688b68ceae6e59af82e27f"),
			entry("fixipa1.dylib", "Sideload fix 1",
				  "Hides re-signing from apps that refuse to run when sideloaded.",
				  "5f70b67e8add4121f8f2b69c891bc5ae869b7841c9e3a354df75df9cd432f600"),
			entry("fixipa2.dylib", "Sideload fix 2",
				  "Alternative sideload-detection fix.",
				  "d3c68ca8b6563c55adbce5b4fc7e8b7dc4a17fa9fe26f5ee6b4a1eef1f8753e6"),
			entry("alternativeIPAfix.dylib", "Alternative IPA fix",
				  "Another sideload-detection fix variant.",
				  "7cadeeaf5880a2b3bf5e3bb40bd99e609f18eb62ddf5a1b889a0bea14eee9421"),
			entry("Sideloadbypass1.org.dylib", "Sideload bypass",
				  "Another sideload-detection fix variant.",
				  "09811f714673aef0d024569e6b319ae45ad9b94d471e0c57d19b57b72b98814d"),
		]
	}()
}
