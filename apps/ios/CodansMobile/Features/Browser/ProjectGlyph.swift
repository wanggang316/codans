import CodansCore
import CodansIPC
import SwiftUI
import UIKit

extension IPC.ProjectSummary {
  /// The Mac's icon for the project when it is a symbol this system has,
  /// else the glyph for the kind of project.
  var glyphSymbol: String {
    if let name = iconSymbol, UIImage(systemName: name) != nil { return name }
    if isWorkspace == true { return "square.stack.3d.up" }
    return isRemote ? "network" : "folder"
  }

  /// The project's color on the Mac, which tints its icon there too. Nil
  /// for a project with no color: each surface has its own plain tint.
  var glyphTint: Color? {
    colorHex.flatMap(ProjectColor.parseHex)
  }
}
