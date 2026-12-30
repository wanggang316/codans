import CodansCore
import CodansIPC
import SwiftUI
import UIKit

/// Marks the Mac's sidebar uses for a project, kept the same here.
nonisolated enum ProjectMark {
  /// Follows the name of a project on a remote host.
  static let remoteSymbol = "wifi"
}

extension IPC.ProjectSummary {
  /// The Mac's icon for the project when it is a symbol this system has,
  /// else the glyph for the kind of project: a stack for a workspace, a
  /// folder for the rest. A remote project keeps its glyph and gets the
  /// remote mark after its name, as on the Mac.
  var glyphSymbol: String {
    if let name = iconSymbol, UIImage(systemName: name) != nil { return name }
    return isWorkspace == true ? "square.stack.3d.up" : "folder"
  }

  /// The project's color on the Mac, which tints its icon there too. Nil
  /// for a project with no color: each surface has its own plain tint.
  var glyphTint: Color? {
    colorHex.flatMap(ProjectColor.parseHex)
  }
}
