import Foundation
import Observation
import SpltCore

/// Owns tab selection, one navigation path per tab and the presented sheet.
/// Features push routes through it so deep links and in-app taps share one path.
@MainActor
@Observable
final class Router {
    var selectedTab: AppTab = .groups
    var sheet: AppSheet? {
        didSet {
            // the invitation belongs to the add friend sheet and goes with it, however it was closed
            if oldValue == .newFriend, sheet != .newFriend { pendingInvite = nil }
            if oldValue == .reviewReply, sheet != .reviewReply { pendingReply = nil }
        }
    }
    /// True while an open form holds typed work. A link then waits, so it cannot close the form
    /// or the screen under it, and opens once the form is gone.
    var hasUnsavedForm = false {
        didSet {
            // a link that came in during the welcome tour opens when the tour closes instead
            guard !hasUnsavedForm, !isTourUp, let link = waitingLink else { return }
            waitingLink = nil
            open(link)
        }
    }
    private var waitingLink: DeepLink?

    /// A form saved its work while still open, so it holds nothing back any more. Returns true when a link
    /// was waiting and has just opened, which then wins over whatever the form would open.
    func formWasSaved() -> Bool {
        let before = openedLinks
        hasUnsavedForm = false
        return openedLinks != before
    }

    /// Counts the links that were opened. A screen watches it to close the sheets it presents
    /// itself, which the router cannot reach, so a link never opens out of sight under one.
    private(set) var openedLinks = 0
    /// The welcome tour, shown on first launch and from Account.
    var showsOnboarding = false {
        didSet { if showsOnboarding { isTourUp = true } }
    }
    /// True from when the tour is asked for until its cover has finished closing. Alerts and sheets
    /// that sync raises wait for it, since they can't show over the cover.
    private(set) var isTourUp = false

    /// An invite opened while the tour shows. The tour ends for it, as it does for a pasted one. Nil once the
    /// tour is closing, since the invite then opens by itself.
    var inviteDuringTour: PastedInvite? {
        guard showsOnboarding else { return nil }
        return switch waitingLink {
        case .join(let invite): .group(invite)
        case .invite(let invite): .friend(invite)
        default: nil
        }
    }

    /// Whether the invite opened while the tour is up couldn't be read.
    var isInviteDuringTourBroken: Bool { isTourUp && waitingLink == .brokenJoin }

    private var showsTourAfterSheet = false
    /// A sheet the tour asked for on its way out, opened once the tour has closed, since a sheet
    /// can't open while the full screen cover is still going.
    private(set) var sheetAfterTour: AppSheet?
    /// An invite that was opened from a link or a scan, waiting for the add friend sheet to confirm it.
    var pendingInvite: FriendInvite?
    /// A reply from a balance link, still packed, for the review sheet.
    var pendingReply: String?
    /// A friend whose settle up sheet should open as soon as their screen appears.
    var pendingSettleFriend: UUID?
    /// A payment from To Split to open in the expense form once Activity shows.
    var pendingPayment: UUID?
    /// A trip whose Wrap Up sheet should open once Activity shows.
    var pendingWrapUp: UUID?
    /// A group invite made for one person, waiting for sync to accept it.
    var pendingJoin: JoinInvite?
    /// A join link that couldn't be read was opened, waiting to be said.
    var hasBrokenJoin = false
    /// A page of Splt's website to open in the browser, for a link there that Splt can't show itself.
    var webPage: URL?

    var friendsPath: [Route] = []
    var groupsPath: [Route] = []
    var activityPath: [Route] = []
    var searchPath: [Route] = []
    var accountPath: [Route] = []
    /// A backup file opened from Files or another app, waiting for Account to show what it holds.
    var openedBackup: OpenedBackup?

    init(selectedTab: AppTab = .groups, showsOnboarding: Bool = false) {
        self.selectedTab = selectedTab
        self.showsOnboarding = showsOnboarding
        isTourUp = showsOnboarding
    }

    func push(_ route: Route, in tab: AppTab? = nil) {
        let target = tab ?? selectedTab
        selectedTab = target
        switch target {
        case .friends: friendsPath.append(route)
        case .groups: groupsPath.append(route)
        case .activity: activityPath.append(route)
        case .search: searchPath.append(route)
        }
    }

    /// Swaps the screen on top of the selected tab for another, such as the friend a merge kept
    /// in place of the one it removed. The screen asking is on that tab, whichever one it is.
    func replaceTop(with route: Route) {
        switch selectedTab {
        case .friends: friendsPath = Array(friendsPath.dropLast()) + [route]
        case .groups: groupsPath = Array(groupsPath.dropLast()) + [route]
        case .activity: activityPath = Array(activityPath.dropLast()) + [route]
        case .search: searchPath = Array(searchPath.dropLast()) + [route]
        }
    }

    func present(_ sheet: AppSheet) {
        self.sheet = sheet
    }

    /// Opens the Account sheet at its top, whatever tab you are on.
    func openAccount() {
        accountPath = []
        sheet = .account
    }

    /// Shows the tour, closing any sheet first because a full screen cover can't open over one.
    func showWelcomeTour() {
        isTourUp = true
        guard sheet != nil else {
            showsOnboarding = true
            return
        }
        showsTourAfterSheet = true
        sheet = nil
    }

    func sheetDidDismiss() {
        guard showsTourAfterSheet else { return }
        showsTourAfterSheet = false
        showsOnboarding = true
    }

    /// The tour is done. A link or a backup opened while it showed, such as the invite or the file
    /// that launched Splt the first time, opens now.
    func onboardingDidDismiss() {
        // the cover is gone, so what sync held back can show now
        isTourUp = false
        // the link the person tapped wins over a sheet the tour asked for
        if let link = waitingLink, !hasUnsavedForm {
            waitingLink = nil
            sheetAfterTour = nil
            open(link)
            return
        }
        if let next = sheetAfterTour {
            sheetAfterTour = nil
            if sheet == nil, !hasUnsavedForm {
                sheet = next
                return
            }
        }
        guard openedBackup != nil, !hasUnsavedForm, sheet == nil else { return }
        openAccount()
    }

    /// Opens a sheet as soon as the tour has finished closing. Call it right before dismissing the tour.
    func presentAfterTour(_ sheet: AppSheet) {
        sheetAfterTour = sheet
    }

    @discardableResult
    func open(_ url: URL) -> Bool {
        if url.isFileURL, url.pathExtension.lowercased() == BackupDocument.fileExtension {
            openedBackup = OpenedBackup(url: url)
            // A form with typed work stays open, and Account can't open over the welcome tour. The
            // backup waits for the tour to end, or for the next time Account opens.
            if !hasUnsavedForm, !isTourUp { openAccount() }
            return true
        }
        guard let link = DeepLink(url: url) else {
            webPage = DeepLink.webPage(for: url)
            return webPage != nil
        }
        open(link)
        return true
    }

    /// Opens the group or friend of a tapped Spotlight result. Returns false for any other activity.
    @discardableResult
    func open(_ activity: NSUserActivity) -> Bool {
        if let id = GroupSpotlight.groupID(from: activity) {
            open(.group(id.rawValue))
            return true
        }
        if let id = FriendSpotlight.personID(from: activity) {
            open(.friend(id.rawValue))
            return true
        }
        return false
    }

    /// Shows what a link points at. The router's own sheet is closed here and the sheets screens
    /// present themselves close through `closingSheetsOnLink`, unless a form holds unsaved work.
    /// A link also waits for the welcome tour, since a sheet can't open over it.
    func open(_ link: DeepLink) {
        guard !hasUnsavedForm, !isTourUp else {
            waitingLink = link
            return
        }
        openedLinks += 1
        switch link {
        case .group(let id):
            sheet = nil
            groupsPath = [.group(id)]
            selectedTab = .groups
        case .friend(let id):
            sheet = nil
            friendsPath = [.friend(id)]
            selectedTab = .friends
        case .expense(let id):
            sheet = nil
            activityPath = [.expense(id)]
            selectedTab = .activity
        case .settle(let id):
            sheet = nil
            friendsPath = [.friend(id)]
            pendingSettleFriend = id
            selectedTab = .friends
        case .addExpense:
            sheet = .addExpense
        case .activity:
            sheet = nil
            activityPath = []
            selectedTab = .activity
        case .friends:
            sheet = nil
            friendsPath = []
            selectedTab = .friends
        case .payment(let id):
            sheet = nil
            activityPath = []
            selectedTab = .activity
            pendingPayment = id
            pendingWrapUp = nil
        case .wrapUp(let id):
            sheet = nil
            activityPath = []
            selectedTab = .activity
            pendingWrapUp = id
            pendingPayment = nil
        case .invite(let invite):
            pendingInvite = invite
            sheet = .newFriend
        case .join(let invite):
            sheet = nil
            pendingJoin = invite
        case .brokenJoin:
            sheet = nil
            hasBrokenJoin = true
        case .reply(let packed):
            // set after the sheet, whose change clears a reply that was showing before
            sheet = .reviewReply
            pendingReply = packed
        }
    }
}

/// A group just joined from an invite, and who the invite was made for: nil when it was for the whole
/// group chat, or a plain iCloud link, and the person joining picks themselves.
struct JoinClaim: Identifiable, Hashable, Sendable {
    let group: GroupID
    let person: PersonID?
    var id: GroupID { group }
}

/// A backup file handed to the app, shown in its own restore sheet.
struct OpenedBackup: Identifiable, Hashable, Sendable {
    let id = UUID()
    let url: URL
}
