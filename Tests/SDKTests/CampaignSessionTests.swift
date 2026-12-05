import XCTest
@testable import DashX

final class CampaignSessionTests: XCTestCase {
    private var defaults: UserDefaults!
    private let suiteName = "CampaignSessionTests"
    private let minute: TimeInterval = 60
    private let spring = DashXCampaign(name: "spring", source: "newsletter", medium: "email")

    override func setUp() {
        super.setUp()
        UserDefaults().removePersistentDomain(forName: suiteName)
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        UserDefaults().removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    private func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: 1_700_000_000 + seconds)
    }

    func testCampaignLastsForTheSessionAndIsKeptAcrossRelaunches() {
        let session = CampaignSession(defaults: defaults)

        session.set(spring, at: at(0))
        XCTAssertEqual(session.touch(at(29 * minute)), spring)
        // A relaunch inside the session keeps it.
        let relaunched = CampaignSession(defaults: defaults)
        XCTAssertEqual(relaunched.touch(at(58 * minute)), spring)
        XCTAssertEqual(relaunched.touch(at(87 * minute)), spring)
        // 30 minutes without an event end the session and its campaign.
        XCTAssertNil(relaunched.touch(at(117 * minute)))

        // A new campaign replaces the old one; a session ends 24 hours after it started however active.
        let day = CampaignSession.maxLength
        let summer = DashXCampaign(source: "ads")
        let busy = CampaignSession(defaults: UserDefaults(suiteName: "\(suiteName).busy")!)
        busy.end()
        busy.set(spring, at: at(0))
        busy.set(summer, at: at(minute))
        var now = minute
        while now + 20 * minute < day {
            now += 20 * minute
            XCTAssertEqual(busy.touch(at(now)), summer)
        }
        XCTAssertNil(busy.touch(at(day)))
        busy.end()

        // reset() ends the session.
        session.set(spring, at: at(day))
        session.end()
        XCTAssertNil(CampaignSession(defaults: defaults).touch(at(day + minute)))
    }

    func testAnEventThatOnlyMovesTheActivityIsSavedOnceTheSaveIntervalAhead() {
        let interval = CampaignSession.activitySaveInterval
        let session = CampaignSession(defaults: defaults)
        session.set(spring, at: at(0))
        let writes = Atomic(0)
        let observer = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification,
            object: defaults,
            queue: nil
        ) { _ in _ = writes.increment() }
        defer { NotificationCenter.default.removeObserver(observer) }

        XCTAssertEqual(session.touch(at(interval - 1)), spring)
        XCTAssertEqual(writes.value, 0)
        XCTAssertEqual(session.touch(at(interval)), spring)
        XCTAssertEqual(writes.value, 1, "only the activity time is written")

        // A relaunch finds the activity saved at `interval`.
        let relaunched = CampaignSession(defaults: defaults)
        XCTAssertEqual(relaunched.touch(at(interval + CampaignSession.idleTimeout - 1)), spring)
    }

    func testClearDropsTheCampaignForThisAndLaterLaunches() {
        let session = CampaignSession(defaults: defaults)
        session.set(spring, at: at(0))

        session.clear()

        XCTAssertNil(session.touch(at(minute)))
        XCTAssertNil(CampaignSession(defaults: defaults).touch(at(2 * minute)))
    }

    func testClockSetBackBeyondTheSkewToleranceEndsTheSession() {
        let tolerance = CampaignSession.clockSkewTolerance
        let session = CampaignSession(defaults: defaults)

        session.set(spring, at: at(10 * minute))
        XCTAssertEqual(session.touch(at(10 * minute - tolerance)), spring)
        XCTAssertNil(session.touch(at(10 * minute - tolerance - 1)))

        // Hours back no longer keeps the campaign past the idle timeout.
        session.set(spring, at: at(10 * 60 * minute))
        XCTAssertNil(session.touch(at(7 * 60 * minute)))
    }

    func testCampaignFromURLReadsUtmParameters() {
        let url = URL(string: "cnh://doctors?utm_source=newsletter&utm_medium=email&utm_campaign=spring+sale"
            + "&utm_content=a%26b&utm_source=second&utm_term=#utm_term=fragment")!
        XCTAssertEqual(
            DashXCampaign(url: url),
            DashXCampaign(name: "spring sale", source: "newsletter", medium: "email", content: "a&b")
        )
        XCTAssertNil(DashXCampaign(url: URL(string: "https://example.com/path?ref=home#utm_source=x")!))
        XCTAssertNil(DashXCampaign(url: URL(string: "https://example.com/path")!))
    }
}

/// Drives campaign attribution through the client's public surface, capturing new events instead of
/// sending them.
final class CampaignAttributionTests: XCTestCase {
    private var client: DashXClient { DashXClient.instance }
    private let sent = Atomic<[DashXClient.LiveEvent]>([])
    private let springURL = URL(string: "cnh://doctors?utm_source=newsletter&utm_medium=email&utm_campaign=spring")!
    private let spring = DashXCampaign(name: "spring", source: "newsletter", medium: "email")
    private let ads = DashXCampaign(source: "ads")

    override func setUp() {
        super.setUp()
        client.campaignSession.end()
        let sent = self.sent
        client.stateLock.lock()
        client._liveEventSender = { event in sent.mutate { $0.append(event) } }
        client.stateLock.unlock()
    }

    override func tearDown() {
        client.stateLock.lock()
        client._liveEventSender = nil
        client.stateLock.unlock()
        client.campaignSession.end()
        super.tearDown()
    }

    func testAUserDefaultsObserverCanTrackWhileTheCampaignIsSaved() {
        let springURL = springURL
        assertUserDefaultsObserverCanReadClient(client, observerTracks: true) { client in
            client.track("Event")
            client.processURL(springURL, forwardToLinkHandler: false)
            client.setCampaign(source: "ads")
            client.clearCampaign()
        }

        XCTAssertTrue(sent.value.contains { $0.name == "Defaults Changed" }, "the observer tracked")
    }

    func testANotificationTapIsAttributedToTheCampaignOfItsLink() {
        client.setCampaign(source: "ads")

        client.trackNotificationNavigation(.deepLink(url: springURL), notificationId: "notification-1")
        client.processURL(springURL, source: "notification", forwardToLinkHandler: false)

        XCTAssertEqual(sent.value.map(\.name), [Constants.EVENT_NOTIFICATION_NAVIGATED, Constants.EVENT_DEEP_LINK_OPENED])
        XCTAssertEqual(sent.value.map(\.campaign), [spring, spring])
    }

    func testARichLandingTapSetsTheCampaignWhenTheAppHandlesNavigation() {
        client.trackNotificationNavigation(.richLanding(url: springURL), notificationId: nil)
        client.track("Checkout")

        XCTAssertEqual(sent.value.map(\.campaign), [spring, spring])
    }

    func testATapOrLinkWithoutUtmParametersKeepsTheSessionCampaign() {
        client.setCampaign(source: "ads")

        client.trackNotificationNavigation(.screen(name: "Home", data: nil), notificationId: nil)
        client.trackNotificationNavigation(.deepLink(url: URL(string: "cnh://doctors")!), notificationId: nil)
        client.trackNotificationNavigation(nil, notificationId: nil)
        client.processURL(URL(string: "https://example.com/path")!, forwardToLinkHandler: false)

        XCTAssertEqual(sent.value.map(\.campaign), [ads, ads, ads, ads])
    }

    func testALinkIOSDeliveredIsRecordedAndOnlyANotificationLinkIsPassedOn() {
        let routed = Atomic<[URL]>([])
        let previousLinkHandler = client.linkHandler
        client.linkHandler = { url in routed.mutate { $0.append(url) } }
        defer { client.linkHandler = previousLinkHandler }
        let universalLink = URL(string: "https://example.com/doctors?utm_source=newsletter&utm_medium=email&utm_campaign=spring")!
        let activity = NSUserActivity(activityType: NSUserActivityTypeBrowsingWeb)
        activity.webpageURL = universalLink

        client.handleUserActivity(userActivity: activity)
        client.processURL(springURL, source: "notification", forwardToLinkHandler: true)

        XCTAssertEqual(sent.value.map(\.name), [Constants.EVENT_DEEP_LINK_OPENED, Constants.EVENT_DEEP_LINK_OPENED])
        XCTAssertEqual(sent.value.map { $0.data?["source"] as? String }, ["universal_link", "notification"])
        XCTAssertEqual(sent.value.first?.campaign, spring)
        XCTAssertEqual(routed.value, [springURL], "the app routes the universal link itself")
    }

    func testALinkHandedBackToTheAppIsRecordedOnce() {
        let otherURL = URL(string: "cnh://appointments")!
        let previousLinkHandler = client.linkHandler
        client.linkHandler = nil
        defer { client.linkHandler = previousLinkHandler }

        client.processURL(springURL, source: "notification", forwardToLinkHandler: true)
        client.expectReturningLink(springURL)
        client.processURL(otherURL, source: "scene_url")
        client.processURL(springURL, source: "scene_url")
        client.processURL(springURL, source: "scene_url")

        XCTAssertEqual(
            sent.value.map { "\($0.data?["source"] ?? "") \($0.data?["url"] ?? "")" },
            ["notification \(springURL)", "scene_url \(otherURL)", "scene_url \(springURL)"],
            "the link coming back is skipped once"
        )
    }

    func testALinkIsMarkedAsRecordedOnlyWhileItIsPassedToTheLinkHandler() {
        let markedInHandler = Atomic<Bool?>(nil)
        let previousLinkHandler = client.linkHandler
        client.linkHandler = { url in markedInHandler.value = DashXClient.instance.isForwardingLink(url) }
        defer { client.linkHandler = previousLinkHandler }

        client.processURL(springURL, source: "notification", forwardToLinkHandler: true)

        XCTAssertEqual(markedInHandler.value, true)
        XCTAssertFalse(client.isForwardingLink(springURL), "openLink called on its own leaves the link to be recorded")
    }

    func testALinkIsNotPassedToTheLinkHandlerByDefault() {
        let routed = Atomic<[URL]>([])
        let previousLinkHandler = client.linkHandler
        client.linkHandler = { url in routed.mutate { $0.append(url) } }
        defer { client.linkHandler = previousLinkHandler }

        client.processURL(springURL)

        XCTAssertEqual(sent.value.map(\.name), [Constants.EVENT_DEEP_LINK_OPENED])
        XCTAssertEqual(routed.value, [])
    }

    func testALinkComingBackIsNeitherRecordedNorForwardedEvenWhenForwarding() {
        let routed = Atomic<[URL]>([])
        let previousLinkHandler = client.linkHandler
        client.linkHandler = { url in routed.mutate { $0.append(url) } }
        defer { client.linkHandler = previousLinkHandler }
        client.expectReturningLink(springURL)

        client.processURL(springURL, source: "scene_url", forwardToLinkHandler: true)
        XCTAssertEqual(sent.value.count, 0)
        XCTAssertEqual(routed.value, [], "a handler that forwards the link coming back cannot open it again")

        client.processURL(springURL, source: "scene_url", forwardToLinkHandler: true)
        XCTAssertEqual(sent.value.count, 1)
        XCTAssertEqual(routed.value, [springURL])
    }

    func testANewNotificationTapIsNotTakenForTheLinkComingBack() {
        let previousLinkHandler = client.linkHandler
        client.linkHandler = nil
        defer { client.linkHandler = previousLinkHandler }
        client.expectReturningLink(springURL)

        client.trackNotificationNavigation(.deepLink(url: springURL), notificationId: nil)
        client.processURL(springURL, source: "notification", forwardToLinkHandler: true)

        XCTAssertEqual(sent.value.map(\.name), [Constants.EVENT_NOTIFICATION_NAVIGATED, Constants.EVENT_DEEP_LINK_OPENED])
    }

    func testALinkThatDoesNotComeBackInTimeIsRecorded() {
        client.expectReturningLink(springURL, until: Date().addingTimeInterval(-1))

        client.processURL(springURL, source: "scene_url")

        XCTAssertEqual(sent.value.count, 1)
    }

    func testResetEndsTheCampaignWithTheIdentity() {
        client.setCampaign(from: springURL)
        client.track("Before Reset")

        client.reset()
        client.track("After Reset")

        XCTAssertEqual(sent.value.first?.campaign, spring)
        let afterReset = sent.value.last
        XCTAssertNil(afterReset?.campaign)
        XCTAssertNil(afterReset?.accountUid)
        XCTAssertEqual(afterReset?.accountAnonymousUid, client.account.anonymousUid)
        XCTAssertNotEqual(afterReset?.accountAnonymousUid, sent.value.first?.accountAnonymousUid)
    }
}
