import Foundation
import Observation
import SwiftUI

/// A folder of tabs. Created by hand, by "Organize" (auto folders), or automatically
/// when a tab opens links (the opener becomes the "mother" tab of a link group).
@Observable @MainActor
final class TabGroup: Identifiable {
    enum Kind: String, Codable { case manual, auto, linked }

    let id: UUID
    var name: String
    var kind: Kind
    var isCollapsed = false
    /// Set once the user renames the folder; the model never overrides a name the user chose.
    var userNamed = false
    var colorIndex: Int
    var isRenaming = false
    /// Icon chosen by Apple Intelligence from the folder's contents.
    var symbol: String?
    var displaySymbol: String { symbol ?? icon }

    static let palette: [Color] = [.blue, .purple, .pink, .orange, .green, .teal, .indigo, .mint, .red, .yellow]
    var color: Color { Self.palette[colorIndex % Self.palette.count] }

    init(id: UUID = UUID(), name: String, kind: Kind, colorIndex: Int = Int.random(in: 0..<10)) {
        self.id = id
        self.name = name
        self.kind = kind
        self.colorIndex = colorIndex
    }

    var icon: String {
        switch kind {
        case .manual: "folder"
        case .auto: "sparkles.rectangle.stack"
        case .linked: "point.3.connected.trianglepath.dotted"
        }
    }
}
