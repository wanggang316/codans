import Foundation

/// Attaches a file of the Mac's project to the New Agent prompt by its
/// path, as the Mac's dialog does. Pure, so it is tested without a view.
nonisolated enum ComposerAttachment {
  /// The prompt with the path at its end, after a space when a word comes
  /// before it, and a space after it for what is typed next.
  static func inserting(_ path: String, into text: String) -> String {
    let quoted = quoted(path)
    guard let last = text.last, !last.isWhitespace else { return text + quoted + " " }
    return text + " " + quoted + " "
  }

  /// The path as one shell word: single-quoted when it has a character a
  /// shell or an agent could split or expand.
  static func quoted(_ path: String) -> String {
    let plain = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "/._-+@%:,"))
    guard path.isEmpty || path.unicodeScalars.contains(where: { !plain.contains($0) }) else { return path }
    return "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }

  /// `name` under the directory `path`; an empty `path` is the root.
  static func child(_ name: String, of path: String) -> String {
    path.isEmpty ? name : path + "/" + name
  }

  /// The directory that holds `path`; the root's parent is the root.
  static func parent(of path: String) -> String {
    path.lastIndex(of: "/").map { String(path[..<$0]) } ?? ""
  }
}
