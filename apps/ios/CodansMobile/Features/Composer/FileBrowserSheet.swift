import CodansIPC
import SwiftUI

/// Browses the files of the Mac's project, one directory at a time, to
/// attach one to the prompt. The Mac lists names only, and only inside the
/// project (`hierarchy.listFiles`). `ComposerFeature` holds the state.
struct FileBrowserSheet: View {
  /// The name of the tree's root, shown as the title there.
  let rootName: String
  let browser: ComposerFeature.FileBrowser
  let onOpen: (_ path: String) -> Void
  /// A path relative to the tree's root.
  let onPick: (String) -> Void
  let onClose: () -> Void

  private var path: String { browser.path }

  var body: some View {
    VStack(spacing: 0) {
      header
        .padding(.horizontal, Theme.Space.md)
        .padding(.top, Theme.Space.md)
      content
    }
    .background(Color.surface)
  }

  private var header: some View {
    HStack(spacing: Theme.Space.sm) {
      Button {
        if path.isEmpty { onClose() } else { onOpen(ComposerAttachment.parent(of: path)) }
      } label: {
        Image(systemName: path.isEmpty ? "xmark" : "chevron.left")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(Color.ink)
          .frame(width: 44, height: 44)
      }
      .buttonStyle(.plain)
      .glassEffect(.regular.interactive(), in: .circle)
      .accessibilityLabel(path.isEmpty ? "Close" : "Back")
      .accessibilityIdentifier("files-back")
      Text(path.isEmpty ? rootName : path)
        .font(.system(size: 17, weight: .semibold))
        .foregroundStyle(Color.ink)
        .lineLimit(1)
        .truncationMode(.head)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      if !path.isEmpty {
        Button("Attach Folder") { onPick(path) }
          .font(.system(size: 15, weight: .medium))
          .foregroundStyle(Color.ink)
          .accessibilityIdentifier("files-attach-folder")
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    if let failure = browser.failure {
      message(failure, symbol: "exclamationmark.circle")
    } else if let listing = browser.listing {
      if listing.entries.isEmpty {
        message("This folder is empty.", symbol: "folder")
      } else {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(listing.entries) { entry in
              Button {
                let child = ComposerAttachment.child(entry.name, of: listing.path)
                if entry.isDirectory { onOpen(child) } else { onPick(child) }
              } label: {
                row(entry)
              }
              .buttonStyle(.plain)
              .accessibilityIdentifier("files-entry-\(entry.name)")
            }
            if listing.isTruncated {
              Text("More files are not shown.")
                .font(.system(size: 13))
                .foregroundStyle(Color.inkSecondary)
                .padding(.vertical, Theme.Space.sm)
            }
          }
          .padding(.horizontal, Theme.Space.lg)
          .padding(.top, Theme.Space.sm)
        }
      }
    } else {
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  private func row(_ entry: IPC.FileEntry) -> some View {
    HStack(spacing: 14) {
      Image(systemName: entry.isDirectory ? "folder" : "doc")
        .font(.system(size: 18, weight: .regular))
        .foregroundStyle(Color.inkSecondary)
        .frame(width: 26)
        .accessibilityHidden(true)
      Text(entry.name)
        .font(.system(size: 17))
        .foregroundStyle(Color.ink)
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer(minLength: 0)
      if entry.isDirectory {
        Image(systemName: "chevron.right")
          .font(.system(size: 12, weight: .medium))
          .foregroundStyle(Color.inkTertiary)
          .accessibilityHidden(true)
      }
    }
    .frame(minHeight: 48)
    .contentShape(.rect)
  }

  private func message(_ text: String, symbol: String) -> some View {
    VStack(spacing: Theme.Space.sm) {
      Image(systemName: symbol)
        .font(.system(size: 24))
        .foregroundStyle(Color.inkTertiary)
        .accessibilityHidden(true)
      Text(text)
        .font(.system(size: 15))
        .foregroundStyle(Color.inkSecondary)
        .multilineTextAlignment(.center)
    }
    .padding(Theme.Space.lg)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityIdentifier("files-message")
  }
}
