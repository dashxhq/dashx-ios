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
        XCTAssertEqual(CampaignSession(defaults: defaults).touch(at(58 * minute)), spring)
        // 30 minutes without an event end the session and its campaign.
        XCTAssertNil(session.touch(at(88 * minute)))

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
