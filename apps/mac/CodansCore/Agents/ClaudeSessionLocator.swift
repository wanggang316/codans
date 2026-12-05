import Foundation

/// Finds the session record of a Claude Code process, from the files
/// Claude Code keeps under `~/.claude`:
///
/// - `sessions/<pid>.json` names the session a running process has open
///   (`sessionId`, `cwd`), and follows it across `/clear` and `/resume`.
/// - `projects/<dir>/<sessionId>.jsonl` is the record itself, where
///   `<dir>` is the session's working directory with every character
///   outside `[A-Za-z0-9]` replaced by `-`.
///
/// Neither is a documented interface, so every step can come back empty
/// and the caller falls back to the terminal.
public nonisolated enum ClaudeSessionLocator {
  /// A running Claude Code process and the session it has open.
  public struct LiveSession: Equatable, Sendable {
    public let pid: Int32
    public let sessionID: String
    public let cwd: String?

    public init(pid: Int32, sessionID: String, cwd: String?) {
      self.pid = pid
      self.sessionID = sessionID
      self.cwd = cwd
    }
  }

  /// A session and where its record is. `transcript` is nil until Claude
  /// Code writes the first line, which is at the first prompt.
  public struct Located: Equatable, Sendable {
    public let sessionID: String
    public let transcript: URL?

    public init(sessionID: String, transcript: URL?) {
      self.sessionID = sessionID
      self.transcript = transcript
    }
  }

  public static var defaultHome: URL { URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true) }

  /// Claude Code's directory name for a working directory (verified
  /// against the on-disk store: `/a/.b` becomes `-a--b`).
  public static func projectDirName(for path: String) -> String {
    String(path.map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" })
  }

  /// Every process `sessions/` lists. A process that died without
  /// removing its file is still listed: match against live process ids.
  public static func liveSessions(home: URL = defaultHome) -> [LiveSession] {
    let directory = home.appendingPathComponent(".claude/sessions", isDirectory: true)
    guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else { return [] }
    return entries.compactMap { url in
      guard url.pathExtension == "json",
        let data = try? Data(contentsOf: url),
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
        let sessionID = object["sessionId"] as? String, !sessionID.isEmpty
      else { return nil }
      // The file is named for the process; the field says the same.
      let named = Int32(url.deletingPathExtension().lastPathComponent)
      guard let pid = (object["pid"] as? Int).map({ Int32(truncatingIfNeeded: $0) }) ?? named else { return nil }
      return LiveSession(pid: pid, sessionID: sessionID, cwd: object["cwd"] as? String)
    }
  }

  /// The record of `sessionID`, when it exists: in the directory of `cwd`
  /// first, else in any project directory (the session may have started
  /// in another directory than the one it reports now).
  public static func transcript(sessionID: String, cwd: String?, home: URL = defaultHome) -> URL? {
    // The id becomes a file name: refuse anything that is not one.
    guard isFileNameSafe(sessionID) else { return nil }
    let projects = home.appendingPathComponent(".claude/projects", isDirectory: true)
    let fileName = "\(sessionID).jsonl"
    if let cwd {
      let direct = projects.appendingPathComponent(projectDirName(for: normalized(cwd)), isDirectory: true)
        .appendingPathComponent(fileName)
      if FileManager.default.fileExists(atPath: direct.path) { return direct }
    }
    // By name, so the result is under `projects` as given: the URL form
    // resolves symlinks (`/var` to `/private/var`) and the direct match
    // above does not.
    guard let directories = try? FileManager.default.contentsOfDirectory(atPath: projects.path) else { return nil }
    for directory in directories {
      let candidate = projects.appendingPathComponent(directory, isDirectory: true).appendingPathComponent(fileName)
      if FileManager.default.fileExists(atPath: candidate.path) { return candidate }
    }
    return nil
  }

  /// The session of the Claude Code process among `processIDs` (a pane's
  /// foreground job), else the one live session whose working directory
  /// is `cwd`, else the most recently written record of `cwd`.
  ///
  /// The last two are guesses, for when the processes are not known (a
  /// pane the app does not observe) or Claude Code keeps no `sessions/`
  /// file: two sessions in one directory cannot be told apart by them.
  /// With `guess` false only the process match counts.
  public static func locate(
    processIDs: Set<Int32>, cwd: String, home: URL = defaultHome, guess: Bool = true
  ) -> Located? {
    let sessions = liveSessions(home: home)
    if let session = sessions.first(where: { processIDs.contains($0.pid) }) {
      return Located(
        sessionID: session.sessionID,
        transcript: transcript(sessionID: session.sessionID, cwd: session.cwd ?? cwd, home: home))
    }
    guard guess else { return nil }
    let directory = normalized(cwd)
    let inDirectory = sessions.filter { $0.cwd.map { normalized($0) } == directory }
    if processIDs.isEmpty, inDirectory.count == 1, let session = inDirectory.first {
      return Located(
        sessionID: session.sessionID, transcript: transcript(sessionID: session.sessionID, cwd: cwd, home: home))
    }
    guard let newest = newestTranscript(cwd: directory, home: home) else { return nil }
    return Located(sessionID: newest.deletingPathExtension().lastPathComponent, transcript: newest)
  }

  /// The most recently modified record in the directory of `cwd`.
  public static func newestTranscript(cwd: String, home: URL = defaultHome) -> URL? {
    let directory = home.appendingPathComponent(".claude/projects", isDirectory: true)
      .appendingPathComponent(projectDirName(for: normalized(cwd)), isDirectory: true)
    guard
      let entries = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
    else { return nil }
    return
      entries
      .filter { $0.pathExtension == "jsonl" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil }
      .compactMap { url -> (URL, Date)? in
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return nil }
        return (url, date)
      }
      .max { $0.1 < $1.1 }?
      .0
  }

  /// Trailing-slash-insensitive, so `/path/wt/` matches `/path/wt`.
  static func normalized(_ path: String) -> String {
    var result = path
    while result.count > 1, result.hasSuffix("/") { result.removeLast() }
    return result
  }

  static func isFileNameSafe(_ name: String) -> Bool {
    !name.isEmpty && name.count <= 128
      && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
  }
}
