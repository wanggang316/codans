import CodansCore
import CodansIPC
import Foundation

/// Lists one directory under a root, and nothing outside it. Names only:
/// no file is opened.
nonisolated enum ProjectFileLister {
  enum Failure: Error, Equatable {
    /// The path is absolute, has a `..`, or leaves the root through a link.
    case outsideRoot
    case notADirectory
  }

  static let limit = 500

  /// The entries of `relativePath` under `root`, directories first, each
  /// group by name. `.git` is left out. At most `limit` entries.
  static func list(root: URL, relativePath: String) throws(Failure) -> IPC.FileListResponse {
    let components = relativePath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    guard !relativePath.hasPrefix("/"), !components.contains(".."), !components.contains(".") else {
      throw .outsideRoot
    }
    let resolvedRoot = root.resolvingSymlinksInPath()
    let directory = components.reduce(resolvedRoot) { $0.appending(path: $1, directoryHint: .isDirectory) }
      .resolvingSymlinksInPath()
    // A link inside the root can point anywhere: compare resolved paths.
    let rootPath = resolvedRoot.path(percentEncoded: false).trimmingSuffix("/")
    let directoryPath = directory.path(percentEncoded: false).trimmingSuffix("/")
    guard directoryPath == rootPath || directoryPath.hasPrefix(rootPath + "/") else { throw .outsideRoot }

    let keys: [URLResourceKey] = [.isDirectoryKey]
    guard
      let urls = try? FileManager.default.contentsOfDirectory(
        at: directory, includingPropertiesForKeys: keys, options: [])
    else { throw .notADirectory }
    let entries = urls.compactMap { url -> IPC.FileEntry? in
      let name = url.lastPathComponent
      guard name != ".git", name != ".DS_Store" else { return nil }
      let isDirectory = (try? url.resourceValues(forKeys: Set(keys)))?.isDirectory ?? false
      return IPC.FileEntry(name: name, isDirectory: isDirectory)
    }
    .sorted {
      $0.isDirectory != $1.isDirectory
        ? $0.isDirectory : $0.name.localizedStandardCompare($1.name) == .orderedAscending
    }
    return IPC.FileListResponse(
      path: components.joined(separator: "/"), entries: Array(entries.prefix(limit)),
      isTruncated: entries.count > limit)
  }
}

extension String {
  fileprivate nonisolated func trimmingSuffix(_ suffix: String) -> String {
    count > suffix.count && hasSuffix(suffix) ? String(dropLast(suffix.count)) : self
  }
}

/// `hierarchy.listFiles`: one directory of a project's working tree,
/// read-only, for a paired phone that attaches a file to a prompt by its
/// path. The caller names a project or worktree and a path under it; the
/// handler never reads outside that directory (`ProjectFileLister`).
extension HierarchyHandlers {
  public func listFiles(_ params: JSONValue) async -> RouterOutcome {
    guard let request = try? params.decoded(as: IPC.FileListRequest.self) else {
      return .failed(.invalidParams(message: "listFiles requires {projectID}", path: nil))
    }
    guard let project = manager.catalog.projects.first(where: { $0.id == request.projectID }) else {
      return .failed(.notFound(kind: "project", id: request.projectID.description))
    }
    guard project.isOnThisMac else {
      return .failed(.unsupported(reason: "Files of a project on another host cannot be listed"))
    }
    let root: URL
    if let worktreeID = request.worktreeID {
      guard let worktree = project.worktrees.first(where: { $0.id == worktreeID && !$0.archived }) else {
        return .failed(.notFound(kind: "worktree", id: worktreeID.description))
      }
      root = URL(fileURLWithPath: worktree.path, isDirectory: true)
    } else if let start = SkillLocationResolver.projectStartDirectory(in: project, branch: nil) {
      // A worktree that does not exist yet: the main checkout stands in.
      root = start
    } else {
      return .failed(.notFound(kind: "directory", id: project.name))
    }
    let path = request.path ?? ""
    let result = await Task.detached { () -> Result<IPC.FileListResponse, ProjectFileLister.Failure> in
      do throws(ProjectFileLister.Failure) {
        return .success(try ProjectFileLister.list(root: root, relativePath: path))
      } catch {
        return .failure(error)
      }
    }.value
    switch result {
    case .failure(.outsideRoot):
      return .failed(.invalidParams(message: "path must be inside the project directory", path: ["path"]))
    case .failure(.notADirectory):
      return .failed(.notFound(kind: "directory", id: path))
    case .success(let response):
      do {
        return .unary(try JSONValue.encoded(response))
      } catch {
        return .failed(.internal("encode file list: \(error)"))
      }
    }
  }
}
