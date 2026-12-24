//
//  SigningTweaksView.swift
//  Feather
//
//  Created by samara on 20.04.2025.
//

import SwiftUI
import NimbleViews
import NimbleExtensions

// MARK: - View
struct SigningTweaksView: View {
	@State private var _isAddingPresenting = false
	@StateObject private var _library = TweakLibrary.shared

	@Binding var options: Options

	// MARK: Body
	var body: some View {
		NBList(.localized("Tweaks")) {
			NBSection(.localized("Injection")) {
				SigningOptionsView.picker(
					.localized("Injection Path"),
					systemImage: "doc.badge.gearshape",
					selection: $options.injectPath,
					values: Options.InjectPath.allCases
				)
				SigningOptionsView.picker(
					.localized("Injection Folder"),
					systemImage: "folder.badge.gearshape",
					selection: $options.injectFolder,
					values: Options.InjectFolder.allCases
				)

				Toggle(isOn: $options.injectIntoExtensions) {
					Label(.localized("Inject into Extensions"), systemImage: "syringe")
				}

				if options.injectIntoExtensions {
					SigningOptionsView.picker(
						.localized("Extension Dylib Location"),
						systemImage: "puzzlepiece.extension",
						selection: $options.extensionInjectLocation,
						values: Options.ExtensionInjectLocation.allCases
					)
				}
			}

			NBSection(.localized("Saved Tweaks")) {
				if !_library.files.isEmpty {
					ForEach(_library.files, id: \.lastPathComponent) { file in
						_savedTweak(file)
					}
				} else {
					Text(verbatim: .localized("No saved tweaks. Tap + to add one, or get one below."))
						.font(.footnote)
						.foregroundColor(.disabled())
				}
			}

			NBSection(.localized("Get Tweaks")) {
				ForEach(TweakLibrary.catalog) { entry in
					_catalogEntry(entry)
				}
			}

			if !options.injectionFiles.isEmpty {
				NBSection(.localized("This Signing Only")) {
					ForEach(options.injectionFiles, id: \.absoluteString) { tweak in
						_file(tweak: tweak)
					}
				}
			}
		}
		.toolbar {
			NBToolbarButton(
				systemImage: "plus",
				style: .icon,
				placement: .topBarTrailing
			) {
				_isAddingPresenting = true
			}
		}
		.sheet(isPresented: $_isAddingPresenting) {
			FileImporterRepresentableView(
				allowedContentTypes: [.dylib, .deb],
				allowsMultipleSelection: true,
				onDocumentsPicked: { urls in
					guard !urls.isEmpty else { return }
					// Save to the library so it's there next time, and switch it on now.
					for name in _library.importFiles(urls) where !options.libraryTweaks.contains(name) {
						options.libraryTweaks.append(name)
					}
				}
			)
			.ignoresSafeArea()
		}
		.onAppear {
			_library.refresh()
			// Drop selections whose files were deleted.
			options.libraryTweaks.removeAll { !_library.contains($0) }
		}
		.animation(.smooth, value: options.injectionFiles)
		.animation(.smooth, value: _library.files)
	}
}

// MARK: - Extension: View
extension SigningTweaksView {
	private func _isOn(_ name: String) -> Binding<Bool> {
		Binding(
			get: { options.libraryTweaks.contains(name) },
			set: { isOn in
				if isOn {
					if !options.libraryTweaks.contains(name) { options.libraryTweaks.append(name) }
				} else {
					options.libraryTweaks.removeAll { $0 == name }
				}
			}
		)
	}

	@ViewBuilder
	private func _savedTweak(_ file: URL) -> some View {
		let name = file.lastPathComponent

		Toggle(isOn: _isOn(name)) {
			Label(name, systemImage: file.pathExtension.lowercased() == "deb" ? "shippingbox.fill" : "puzzlepiece.fill")
				.lineLimit(2)
		}
		.swipeActions(edge: .trailing, allowsFullSwipe: true) {
			Button(role: .destructive) {
				options.libraryTweaks.removeAll { $0 == name }
				_library.delete(name)
			} label: {
				Label(.localized("Delete"), systemImage: "trash")
			}
		}
	}

	@ViewBuilder
	private func _catalogEntry(_ entry: TweakCatalogEntry) -> some View {
		HStack {
			VStack(alignment: .leading, spacing: 2) {
				Text(entry.title)
				Text(entry.summary)
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			Spacer()

			if _library.downloading.contains(entry.fileName) {
				ProgressView()
			} else if _library.files.contains(where: { $0.lastPathComponent == entry.fileName }) {
				Image(systemName: "checkmark.circle.fill")
					.foregroundStyle(.secondary)
			} else {
				Button(.localized("Get")) {
					Task {
						do {
							try await _library.download(entry)
							await MainActor.run {
								if !options.libraryTweaks.contains(entry.fileName) {
									options.libraryTweaks.append(entry.fileName)
								}
							}
						} catch {
							await MainActor.run {
								UIAlertController.showAlertWithOk(
									title: .localized("Error"),
									message: error.localizedDescription
								)
							}
						}
					}
				}
				.buttonStyle(.borderless)
			}
		}
	}

	@ViewBuilder
	private func _file(tweak: URL) -> some View {
		Label(tweak.lastPathComponent, systemImage: "folder.fill")
			.lineLimit(2)
			.frame(maxWidth: .infinity, alignment: .leading)
			.swipeActions(edge: .trailing, allowsFullSwipe: true) {
				_fileActions(tweak: tweak)
			}
			.contextMenu {
				_fileActions(tweak: tweak)
			}
	}

	@ViewBuilder
	private func _fileActions(tweak: URL) -> some View {
		Button(role: .destructive) {
			FileManager.default.deleteStored(tweak) { url in
				if let index = options.injectionFiles.firstIndex(where: { $0 == url }) {
					options.injectionFiles.remove(at: index)
				}
			}
		} label: {
			Label(.localized("Delete"), systemImage: "trash")
		}
	}
}
