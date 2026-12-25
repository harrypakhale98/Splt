import CoreSpotlight
import SpltCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// How groups appear in Spotlight and how a tapped result is turned back into a group.
enum GroupSpotlight {
    static let domain = "com.harrypakhale.splt.groups"
    private static let prefix = "group."

    static func identifier(for id: GroupID) -> String {
        prefix + id.description
    }

    static func groupID(fromIdentifier identifier: String) -> GroupID? {
        guard identifier.hasPrefix(prefix) else { return nil }
        return GroupID(uuidString: String(identifier.dropFirst(prefix.count)))
    }

    /// The group a Spotlight result opens, or nil for an activity that is not one of ours.
    static func groupID(from activity: NSUserActivity) -> GroupID? {
        guard activity.activityType == CSSearchableItemActionType,
              let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String else { return nil }
        return groupID(fromIdentifier: identifier)
    }

    /// Groups worth finding: the ones that are active and that people made themselves.
    static func isIndexed(_ group: SplitGroup) -> Bool {
        !group.isArchived && group.kind != .friend
    }

    /// A group you left stays in the shared data but must not be found from outside the app.
    static func isIndexed(_ group: SplitGroup, left: LeftGroupsStore) -> Bool {
        isIndexed(group) && !left.contains(group.id)
    }

    static func item(for group: SplitGroup, memberNames: [String], covers: PhotoStore = .covers) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .content)
        attributes.title = group.name
        attributes.contentDescription = memberNames.isEmpty
            ? String(localized: "Splt group")
            : String(localized: "Splt group with \(ListFormatter.localizedString(byJoining: memberNames))")
        attributes.keywords = [group.name, "Splt", "group"] + memberNames
        // the cover photo, as in the app, or the symbol while there is none on this device
        attributes.thumbnailData = group.shownCoverFileName.flatMap { covers.thumbnail(named: $0) } ?? thumbnail(symbol: group.symbol)
        let item = CSSearchableItem(
            uniqueIdentifier: identifier(for: group.id), domainIdentifier: domain, attributeSet: attributes
        )
        // so Siri and Shortcuts know the result is this group, as they do for friends
        item.associateAppEntity(GroupEntity(group), priority: 1)
        return item
    }

    /// The group's glyph in ink on paper, like it looks in the app. Color is kept for people.
    private static func thumbnail(symbol: String) -> Data? {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let paper = UIColor(Ink.paper).resolvedColor(with: light)
        let ink = UIColor(Ink.text).resolvedColor(with: light)
        let size = CGSize(width: 120, height: 120)
        let image = UIGraphicsImageRenderer(size: size).image { context in
            paper.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let configuration = UIImage.SymbolConfiguration(pointSize: 56, weight: .regular)
            guard let glyph = UIImage(systemName: symbol, withConfiguration: configuration)?
                .withTintColor(ink, renderingMode: .alwaysOriginal) else { return }
            let origin = CGPoint(x: (size.width - glyph.size.width) / 2, y: (size.height - glyph.size.height) / 2)
            glyph.draw(at: origin)
        }
        return image.pngData()
    }
}
