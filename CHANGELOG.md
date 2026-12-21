# Changelog

All notable changes to `dashx-ios` are documented in this file. Format loosely follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/), versions follow [SemVer](https://semver.org/).

## [Unreleased]

## [1.10.0] — 2026-12-21

### Added

- **A dismissal can hide every run of a Live Notification key.**
  `DashXLiveNotifications.register(_:notificationType:notificationKey:dismissalScope:dismissalHoldSeconds:)`
  and `track(notificationKey:activity:notificationType:dismissalScope:dismissalHoldSeconds:)` take a
  `DashXLiveNotificationDismissalScope`, `.run` by default, which DashX applies to a run it creates
  when an activity the app started joins. When the user dismisses a card whose run is `.key`
  scoped, the device holds the key: an activity of it the app starts, or one DashX started for the
  dismissed run, is ended at once, until DashX ends the key, `dismissalHoldSeconds` (30 days when
  nil) pass or the user signs out. An activity DashX says this device dismissed is ended as it
  joins. The holds are kept across launches and checked with DashX when the app becomes active
  and when the identity changes.
- **`DashXLiveNotifications.isDismissed(notificationKey:)`** answers, synchronously, whether the
  key is held, or its latest card was dismissed and none has started since.
- **`DashXLiveNotifications.isHeld(notificationKey:)`** answers whether a `.key` dismissal holds
  the key, so an app can skip requesting an activity the SDK would end at once.
- **`DashXLiveNotifications.dismissals()`** streams each card the user dismisses, as a
  `DashXLiveNotificationDismissal` with its `notificationKey` and `liveNotificationId`, to any
  number of subscribers.
- **`DashXLiveNotifications.end(_:state:dismissalPolicy:)`** ends an activity from the app. Use it
  instead of `Activity.end`.

### Fixed

- **A card the app ends at once is no longer reported as dismissed by the user.** ActivityKit
  reports an activity ended with `.immediate` exactly as one the user swiped away, so the SDK
  reported it as a dismissal, DashX stopped updating the run on that device, and a `.key`-scoped
  run held its key. An end through `DashXLiveNotifications.end` is told apart.

## [1.9.0] — 2026-12-12

### Added

- **Live Notifications**, shown as iOS Live Activities.
  `DashXLiveNotifications.register(_:notificationType:notificationKey:)` connects an
  `ActivityAttributes` type to DashX, which can then start (iOS 17.2+), update and end its
  activities by push, over an iOS 18 broadcast channel where Direct APNs is configured. It reports
  the push-to-start token, each activity's push token, and a card the user dismisses or that goes
  stale. An activity the app starts itself is recorded in DashX with its attributes and state, so
  the server can update and end it.
  `DashXLiveNotifications.track(notificationKey:activity:notificationType:)` reports one activity,
  for attributes that do not hold their key. An activity DashX started is reported with its run,
  which DashX sends as `liveNotificationId` in the attributes (declare
  `liveNotificationId: String?` in custom attributes to keep it), so a token or dismissal reported
  after a later run of the key started still reaches its own; a card with no run named is not
  reported. Signing out retires the push-to-start token registered for the previous user, also one
  who was identified by an identity token alone, and ends that user's activities on the device, so
  it stops showing them. A retirement DashX has not received yet is kept across launches, and
  `reset()`, or `setIdentity` leaving a signed-in user, queues it even before Live Notifications
  are registered in that launch; a notification type registered after a sign-out ends the cards
  it finds left on screen instead of reporting them. Tokens are reported for the user identified
  with `setIdentity` and held until there is one; after `reset()` or a switch to another user, the
  push-to-start token is registered for the next user and the previous user's activities are no
  longer reported.
- **`DashXWidgetAttributes`**, a new product (SPM) and subspec `DashX/WidgetAttributes`
  (CocoaPods), with `DashXDefaultActivityAttributes`, the attributes DashX starts activities with
  by default, and `DashXLiveNotificationState`, which reads the standard `state` fields (`title`,
  `body`, `shortCriticalText`, `etaTimestamp`, `progress`, `custom`). Link it into both the app and
  its widget extension: ActivityKit matches attributes across the two by module and type name.
- ActivityKit is weakly linked, so the SDK still loads on iOS 15.

## [1.8.2] — 2026-12-08

### Fixed

- **A silent push is recorded as delivered when it arrives.** `DashXAppDelegate` tracked the
  delivered status only when a notification was presented while the app was in the foreground, so
  a silent push received in the background, or one with no title, body or image, was missing from
  delivery metrics. `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)` now
  tracks it as soon as the `dashx` block is parsed, whether or not a notification is shown, and
  holds its fetch result until that request has finished, for up to 3 seconds, so iOS does not
  suspend the app before the status is sent.
- **A notification presented in the foreground is recorded as delivered once.** The notification
  `DashXAppDelegate` schedules for a silent push, and an alert push whose delivery
  `DashXNotificationService` tracks, were tracked again by
  `userNotificationCenter(_:willPresent:withCompletionHandler:)`. Both now carry
  `DashXNotificationKeys.deliveryTracked` (`dashx_delivery_tracked`) set to `true` in `userInfo`,
  and a notification with that key is not tracked again. An app sees the key in the `userInfo` it
  receives for these notifications.

## [1.8.1] — 2026-12-08

### Fixed

- **A notification without a title or without a body is recognised as a DashX notification.**
  The payload's `dashx` block leaves out `title` and `body` when the notification has none, and
  `DashXNotificationData` required both, so `dashxNotificationData()` returned `nil` for such a
  notification: its delivered, clicked and dismissed statuses were not tracked, a tap resolved to no
  navigation action, and `dashxNotificationUrl()` returned `nil`. Both now decode to an empty string
  when absent. Their type is unchanged, so no code needs updating. A silent push whose `dashx` block
  has no title, body or image is still not shown: `DashXAppDelegate` skips it, and
  `DashXNotificationData.hasDisplayableContent` tells you whether there is anything to show. An
  image counts only when the new `DashXNotificationData.imageURL` accepts it: an absolute `http` or
  `https` URL with a host. `DashXAppDelegate` and `DashXNotificationServiceExtension` download only
  that URL, so a relative path such as `image.png` no longer starts a download that cannot succeed.
- **A silent push whose image cannot be attached is shown without it.** `DashXAppDelegate` posted
  the notification only once its image had downloaded and attached, so a failed download, an HTTP
  error, or a file iOS would not attach lost the notification. It now shows the title and body
  without the image, and skips only a push that has nothing else to show. It also calls
  `application(_:didReceiveRemoteNotification:fetchCompletionHandler:)`'s completion handler once
  the notification is added, with `.failed` when none is shown, instead of before the download
  started, so iOS no longer suspends the app mid-download. The download gives up after 20 seconds,
  inside the 30 seconds iOS allows.

## [1.8.0] — 2026-12-05

### Breaking

- **Links iOS delivers to the app are recorded, not passed on.** `DashXSceneDelegate`'s
  `scene(_:openURLContexts:)` and `scene(_:continue:)`, and `handleUserActivity(userActivity:)`,
  passed the link to `linkHandler`, and so to `DashXAppDelegate.handleLink(url:)`, whose default
  opens it with `UIApplication.shared.open`: the app's own universal links went to Safari, and its
  own custom-scheme links came back to `scene(_:openURLContexts:)` without end. They now only record
  `Deep Link Opened` and set the link's campaign. Route these links in your scene delegate (override,
  call `super`, then route) or with `onOpenURL`. `linkHandler` and `handleLink(url:)`
  receive only the links DashX opens itself, from notification taps.
- **`processURL(_:source:forwardToLinkHandler:)` no longer passes the link on by default.**
  `forwardToLinkHandler` now defaults to `false`, so a call from `onOpenURL`,
  `application(_:open:options:)` or a scene delegate only records the link. With the old default,
  such a call passed the app's own link to `DashXAppDelegate.handleLink(url:)`, whose default opened
  it again, back into the same handler, without end. Pass `forwardToLinkHandler: true` for a link
  you want DashX to open. A link `openLink(_:)` hands back to the app is now skipped even by a call
  that forwards it, so no handler can loop on it.

### Added

- **Campaign attribution.** `setCampaign(source:medium:name:term:content:)`, `setCampaign(from:)` and `clearCampaign()` attribute the session's events to a campaign, sent as the event context's `campaign` as the web SDK does with a landing page's utm_* parameters. The campaign lasts until the session ends (30 minutes without an event, 24 hours after it started, the clock falls more than a minute behind the session's timestamps, or `reset()`), a new one replaces it, and it is kept across relaunches inside the session (an event that only extends the session is saved at most every 10 seconds, as on Android). `processURL` and `trackNotificationNavigation` set it from a link's utm_* parameters before tracking their event, so a notification tap is attributed to its campaign even when `onNotificationClicked` handles navigation, and a queued event keeps the campaign it was tracked with.
- **`processConnectionOptions(_:)` records a link that launches the app.** iOS delivers that link to `scene(_:willConnectTo:options:)`, which `DashXSceneDelegate` does not handle, so it was never recorded and its campaign was never set. Call `DashX.processConnectionOptions(connectionOptions)` there, then route the link.
- **A notification's link to your own app opens in your app.** `handleLink(url:)`'s default called
  `UIApplication.shared.open`, which opens an app's own universal link in Safari, and sent the app's
  own custom-scheme link back through `scene(_:openURLContexts:)`, where it was recorded as a second
  `Deep Link Opened`. It now calls the new `openLink(_:)`. That hands a link on one of the new
  `universalLinkDomains` to the app's `scene(_:continue:)`, and opens a link with one of the app's URL
  schemes (`CFBundleURLTypes`) through iOS as before. `DashXSceneDelegate` does not record such a link
  again when it comes back.

### Fixed

- **A `UserDefaults.didChangeNotification` observer no longer deadlocks the SDK.** The SDK
  saved the uid and identity token to `UserDefaults` while holding its state lock, and a write
  posts that notification synchronously, so an observer that read `connectionState`,
  `hasIdentityToken` or `isAdTrackingRequested`, or called `track()`, hung the thread calling
  `setIdentity`, `setIdentityTokenProvider`, `reset()` or a token load. The identity is now saved
  after the lock is released, and still ends at the latest one.
- **A first launch under such an observer no longer crashes.** Creating the client saved a new
  anonymous uid inside its initializer, so an observer that touched `DashX` re-entered that
  initializer and trapped. The anonymous uid is now saved after the client is created, with the
  rest of the identity.
- **`try await subscribe()` before `configure()` or the FCM token returns.** `subscribe` waited
  for both, but dropped its completion: the subscribe that `configure()` or `setFCMToken(to:)`
  ran later had none, so an awaiting caller never resumed. Those calls now complete when that
  subscribe does, and a deferral can no longer miss a token or `configure()` arriving at the same
  moment. A response with no data now fails the call instead of leaving it waiting.
  `unsubscribe()` and `reset()` cancel a subscribe still waiting: it fails with `.sessionEnded`,
  and a token or `configure()` arriving later no longer subscribes the signed-out device. The
  waiting subscribe runs once, however `configure()` and the token race, and never after it was
  cancelled. The subscription carries the uid and anonymous uid of one identity.
- **`configure()` sets the public key last.** It used to set it before the base URI, target
  environment and library info, so a subscribe or launch event on another thread that saw the key
  could go out to the default base URI, without the target environment or library info.
- **Events keep their context, and get a location, on any network.** The SDK sent the device's
  own interface address as `ipV4`, and sent no system context at all when it had no IPv4 address
  (an IPv6-only network) or the locale had no region, dropping the event's campaign, app, device
  and screen. On Wi-Fi that address is usually a private one, which the API kept and could not
  locate. The SDK now sends `ipV4: "NA"`, as the web SDK does, so the API uses the IP the request
  came from over IPv4 or IPv6, and an empty locale when it has no region.

## [1.7.2] — 2026-11-19

### Breaking

- **`DashXConversationLease` has a new requirement**, `loadPreviousPage(onError:onComplete:)`.
  Code that calls a lease the SDK returned is unaffected. A type of your own that conforms to the
  protocol, such as a test fake, no longer compiles until it adds the method: call `onComplete`
  exactly once per call, after `onError` on failure, and also when the call does nothing.

### Added

- `loadPreviousPage(onError:onComplete:)` reports completion for every pagination call:
  successful, failed, ignored (another load in flight, no older history, history not loaded yet,
  lease closed or session ended) and discarded after a history rebuild. `onError` is called
  before `onComplete`, both on the main queue. This lets bridges release per-request callbacks
  even when no conversation state changes.

### Changed

- **`loadPreviousPage` on a closed lease, or after the session has ended, does nothing**, with
  either overload: no page is fetched and `onError` is not called. A closed lease used to fetch
  the page for the shared conversation when another lease kept it open, and a call after the
  session ended still made the request. The existing `loadPreviousPage(onError:)` signature is
  unchanged.

## [1.7.1] — 2026-11-18

### Fixed

- **A streamed reply overtaken by a later turn is dropped.** When the visitor sent a message
  while the previous turn's reply was streaming, that reply kept showing and growing, then
  vanished once the server discarded it. It now gives way as soon as a later turn reaches
  `messages`, and its remaining frames are ignored.
- **A stored reply whose message frame was lost is fetched even after a later turn.** The
  history checks that recover it (5 seconds after a finished run, 20 seconds after an
  unfinished run goes quiet) ran only while that run's preview was still shown, so a later
  turn or a newer run's first frame cancelled them, and a reply whose frames a lagging socket
  dropped stayed missing until the next sync. Both checks now run regardless, and are skipped
  only when the stored reply has arrived. A run's `END` replaces its quiet check, so a run that
  stored nothing fetches nothing.
- **A reply that arrives during that history check shows at once.** Live messages were held
  until the check's fetch finished, and through its retries if it failed. On a loaded
  conversation they now appear in `messages` while it runs, and are still marked read only once
  the server confirms them. After a reconnect, including one during that fetch, live messages
  wait until a fetch started after it succeeds, so none shows past messages missed while
  disconnected.

## [1.7.0] — 2026-11-16

### Breaking

- **Minimum deployment target is now iOS 15.0** (was 13.0) for `Package.swift`, the podspec and
  the shipped xcframeworks. Xcode 27 no longer builds for earlier versions.
- **`setIdentity(uid:token:)` with a nil token for the current uid keeps the held token** (1.6.x
  cleared it). `reset()` clears it, but signs the user out as a whole: it also unsubscribes the
  device from push, regenerates the anonymous uid and ends open chat sessions. No single call
  clears only the token while keeping the uid.

In-app chat. The SDK now manages a realtime WebSocket connection and exposes a conversation API
on top of it. Conversation creation is
server-only: the host's backend creates the conversation and returns the
`(conversationId, chatIdentityId)` pair the SDK consumes.

### Added

- **`DashX.chat(chatIdentityId:)`** — `openConversation(_:)` returns a `DashXConversationLease`
  with `state` (`.loading` / `.ready(messages:hasOlderMessages:streamingReply:)` / `.error`),
  `addStateListener(_:)` (replays the current state on add), `sendMessage(content:completion:)`
  (returns the client message id synchronously — the idempotency key a retry must reuse),
  `loadPreviousPage`, `setVisible(_:)` (drives read-marking and push suppression) and `close()`.
  A lease that is closed, or whose session has ended, sends nothing and completes with
  `.sessionEnded`. Opening a conversation again after its first history load failed retries
  that load.
  Missed messages are reconciled after a reconnect; the first load shows at least a full page when
  the history has one, and `hasOlderMessages` tells a host when to offer "load older". Also `fetchConversations`, `fetchConversation`, `summarizeConversations`,
  `summarizeUnread` and `resolveConversation`, plus the same operations as raw `DashXClient`
  methods (`fetchInAppChatMessages`, `sendInAppChatMessage`, `markInAppChatConversationRead`, …),
  each with a completion and an `async` overload. Results are SDK models (`DashXChatMessage`,
  `DashXChatConversationSummary`); no Apollo type is exposed.
- **Streamed agent replies** — for a deployment that streams replies, `.ready`'s
  `streamingReply` (`DashXStreamingReply`: `turnSeq`, `text`, `isComplete`) carries the agent's
  reply while it is generated, built from `IN_APP_CHAT_STREAM` frames. A retried run replaces
  the one it superseded, text stops at a missing frame rather than showing a hole, and the
  stream gives way to the stored reply once that reaches `messages`, whichever arrives first.
  A run that ends without storing a reply, or is cut off by a reconnect, is dropped. A lost
  frame cannot strand a preview: an unfinished run quiet for 20 seconds is hidden until it
  streams again, a finished run whose stored reply has not arrived within 5 seconds is dropped,
  and either one reconciles history, after a first load still in flight. A finished run missing
  a delta stays hidden rather than show truncated text as the whole reply. A stream never
  replaces a `.loading` or `.error` state.
- **Managed realtime connection** — connects only while a conversation is open, the app is
  foregrounded and an identity token exists; reconnects with backoff. Observe it via
  `DashX.connectionState` / `addConnectionStateListener(_:)` (`DashXConnectionState`); override
  the endpoint with `DashX.setRealtimeBaseURI(_:)`.
- **`DashX.setIdentityTokenProvider(uid:provider:)`** — on-demand identity token loading through
  `DashXTokenProvider` (adapters: `DashXClosureTokenProvider`, `DashXAsyncTokenProvider`), called
  with `forceRefresh: true` after a rejection. Register it at launch. A chat operation made while
  it loads waits for its token, and one made after a failed load asks it again; `.notIdentified`
  means neither a token nor a provider is set. After a failed load, or a realtime rejection no
  refresh recovered, opening a conversation (again, too) or returning to the foreground with one
  open asks the provider again (with `forceRefresh: true` while a token is held). A provider that
  does not answer within 30 seconds is reported unavailable even if it blocks its calling thread,
  and a load that times out while queued behind it never reaches it.
- **Composable push** — `DashXPush.isDashXMessage(_:)` / `shouldDisplay(_:)` for hosts with their
  own `UNUserNotificationCenterDelegate`. A chat push for the conversation on screen is not
  presented in the foreground (`DashXAppDelegate` applies this before
  `notificationDeliveredInForeground(message:)`; delivery is still tracked), and
  `setVisible(true)` on a lease clears that conversation's delivered notifications.
  `DashX.setNotificationDisplayDecider(_:)` lets a host veto any foreground notification.
- `DashXClientError.sessionEnded`, `DashXClientError.subscriptionFailed`,
  `DashXGraphQLErrors.code` (the response's `extensions.code`) and `DashX.hasIdentityToken`.

### Changed

- **`DashXClientError.graphQLErrors` now carries `DashXGraphQLErrors`** instead of `[String]`.
  It iterates as the messages, is array-literal-expressible and compares by the messages alone,
  so `case .graphQLErrors(let messages)`, `messages.count`, `messages.joined(...)`,
  `messages == ["…"]` and `case .graphQLErrors(["…"])` behave as in 1.6.x; compare `code`
  explicitly to match on it. Code that handed the payload to a `[String]` parameter should use
  `.messages`.
- The identity token is attached to every GraphQL request at send time, and a request rejected as
  `UNAUTHORIZED` before execution is retried once after a token refresh. When no provider is bound
  and the token has expired, the SDK drops it and continues on the public key alone, so
  `identify` / `track` / `subscribe` keep working as in 1.6.x; with a provider bound the token is
  kept and the next rejection asks the provider again. Dropping the token of an identity set
  without a uid ends that identity and the chat sessions opened under it; their leases hear of it
  only once the identity has ended, so a conversation reopened from `setOnTerminated` belongs to
  whichever identity follows. The public-key retry
  goes out only while the account the drop left is unchanged and still has no token; otherwise
  the original rejection is returned. A chat operation needs an identity token, so it is not
  retried: its expired token is dropped and the rejection is returned.
- A first identity connects conversations already waiting for one, whether it carries a
  uid, a token or both; a later token change keeps them only under the same non-nil uid.
  Switching uid and `reset()` end open chat sessions (leases receive `.error(.sessionEnded)`, once
  the next identity is committed) and recycle the realtime connection.
- GraphQL code regenerated: `SystemContextScreenInput.density` is now `Double` (was `Int`), and
  `SearchRecordsInput` gained an optional `project` field.

## [1.6.2] — 2026-10-30

### Fixed

- **No crash on a network interface without an address.** Collecting the device's IP address for every event's system context read each interface's `ifa_addr` without checking it, and `getifaddrs` may report a null one, which is a fatal error the app cannot catch. Interfaces without an address, or with a family other than IPv4 or IPv6, are now skipped, and an address is used only when `getnameinfo` succeeds.
- **A replayed event keeps the identity it was queued with.** An event that was queued offline or after a failed send while signed out was replayed with the account uid of whoever had signed in by then, crediting their account with it. Replay now sends the queued account uid as it was, nil included, and only an event queued before identities were stored takes the current identity.

## [1.6.1] — 2026-10-28

### Breaking

- **`dx_notification_navigated` is renamed to `Push Notification Tapped`** (data unchanged), matching the Android SDK. Reports, flows or filters on the old name need updating. The `Constants.EVENT_NOTIFICATION_NAVIGATED` name is unchanged; only its value is.

## [1.6.0] — 2026-10-28

### Breaking

- **Screen and deep link events are renamed.** `Screen Viewed` is now `$screen`, with the screen name in `$screen_name` instead of `name`, and `dx_deep_link_opened` is now `Deep Link Opened` (data unchanged). Reports, flows or filters on the old names or the `name` key need updating. The `Constants.INTERNAL_EVENT_APP_SCREEN_VIEWED` and `Constants.EVENT_DEEP_LINK_OPENED` names are unchanged; only their values are. Lifecycle event names and keys are unchanged.

### Fixed

- **`Application Backgrounded` and from-background `Application Opened` are now actually sent.** `enableLifecycleTracking()` created its lifecycle observer without retaining it, so it was deallocated straight away and its `NotificationCenter` observers went with it: only the cold-start event (and the crash handler) ever worked. The observer is now a retained shared instance. **Apps that call `enableLifecycleTracking()` will see `Application Backgrounded` and `Application Opened` with `from_background: true` for the first time, so lifecycle event volume will rise after upgrading.**
- **`Application Backgrounded` fires only when the app actually enters the background.** It was wired to `willResignActive`, which also fires for Control Center, Notification Center, incoming calls and the app switcher. It now uses `didEnterBackground`; returning uses `willEnterForeground` and sends `Application Opened` with `from_background: true`. `session_length` (seconds) is measured from the matching open on a monotonic clock.
- **`enableLifecycleTracking()` is idempotent.** Each call sent another cold-start event and reinstalled the crash handler. Repeat calls are now no-ops.
- **A cold start sends exactly one event**: `Application Installed` (first launch), `Application Updated` (stored build is lower than the current one) or `Application Opened`. A downgrade sends `Application Opened` and stores the current build, so a later upgrade reports `Application Updated`.
- **A launch in the background is not reported as an open.** The cold-start event used to be sent from `enableLifecycleTracking()` itself, so a launch for a silent push or background fetch counted as `Application Opened`. It is now sent when the app first becomes active (or its first scene enters the foreground). A launch that stays in the background sends nothing, and when the user later opens the app it sends the cold-start event, not a from-background `Application Opened`, with `session_length` counting foreground time only.
- **An install or update seen before `configure()` is deferred.** The launch event is checked when the app first becomes active, so calling `configure()` any time before then is enough. If `configure()` still has not been called by then, no launch event is sent and the stored build is left untouched, so the install or update is reported on the next launch after `configure()`.
- **`track()` no longer does work on the calling thread.** It used to build the event (device details, data, timestamp, debug log text) on the caller's thread, which is the main thread for lifecycle and screen events and most app code. It now returns immediately and builds and sends the event on a background queue, in call order. Debug log messages are only built when logging is on: `DashXLog.d`, `.i` and `.e` take an `@autoclosure` message, which existing call sites compile against unchanged. Events queued while offline or after a failed send keep the time `track()` was called, not the time they were queued.
- **The crash handler chains to any previously installed `NSUncaughtExceptionHandler`** instead of replacing it (e.g. a crash reporter installed earlier).

### Added

- **`Application Updated` carries `previous_build` and `previous_version`** (strings), the build and version the app was upgraded from. The version is recorded from this release on, so the first update after upgrading the SDK has no `previous_version`.
- **`enableScreenTracking()`** - opt-in automatic `$screen` events. Sent on every `viewDidAppear(_:)` with `$screen_name` set to the controller's `title`, else `navigationItem.title`, else its class name. Container and system controllers (`UINavigationController`, `UITabBarController`, `UISplitViewController`, `UIPageViewController`, `UIAlertController`, keyboard and other private UIKit controllers) are skipped, as are SwiftUI `UIHostingController`s and other system controllers without a title. The previous automatic screen tracking hooked `viewDidLoad`, sent no screen name, and was never actually enabled.

## [1.5.1] — 2026-05-06

### Fixed

- **`requestNotificationPermission` now requests `.timeSensitive` on iOS 15+.** Without it, payloads with `interruption-level: time-sensitive` silently downgrade to standard alerts on the device and stay subject to Focus / Reduce Interruptions / Scheduled Summary filtering — visible on iOS 18 / 26 as "notification not received, second attempt works." Only takes effect for fresh installs; iOS won't add new options to an already-granted authorization.
- **`subscribe()` re-fires after an SDK upgrade.** The cache-hit gate now compares both FCM token *and* the stored library version (new `USER_PREFERENCES_KEY_SUBSCRIBED_LIBRARY_VERSION`) so contact `metadata.library` refreshes once per device per upgrade.
- **`subscribe()` defers when called before `configure()`.** Previously the Apollo mutation fired with no `X-PUBLIC-KEY` header and the contact was silently never registered. Now sets `mustSubscribe = true` and returns; `configure()` flushes at the end of its init.

### Added

- **`requestNotificationPermission(fallbackToSettings:)`.** New optional `Bool` parameter (default `false`). When `true` and the user has already granted or denied, opens the app's notification settings page instead of calling `requestAuthorization` (which iOS no-ops in that state). Use this to route existing users to the Time Sensitive toggle after upgrading from 1.5.0 or earlier.

## [1.5.0] — 2026-04-23

### Breaking

- **`unsubscribe` now reports a `Bool` success status.** Backend mutation `unsubscribeContact` changed its return type from `Contact!` (with `id`, `value`) to `UnsubscribeContactResponse!` (with `success: Boolean!`). The SDK now forwards this value to callers:
  - `public func unsubscribe(completion: ((Result<Void, Error>) -> Void)? = nil)` → `public func unsubscribe(completion: ((Result<Bool, Error>) -> Void)? = nil)`
  - `public func unsubscribe() async throws` → `@discardableResult public func unsubscribe() async throws -> Bool`
  - `success: false` is a non-error outcome meaning "no matching contact found to unsubscribe" — typically happens when the anonymous UID rotated since subscribe, the FCM token is stale, or the contact is already unsubscribed. From the end-user's perspective the state is equivalent in both cases; the boolean is useful for diagnostics and analytics.
- **Call-site migration:**
  - Call sites using `case .success:` without a value binding or `try await DashX.unsubscribe()` without capturing the return compile unchanged (the async overload is `@discardableResult`).
  - Call sites that extracted the old `Void`/`()` value (rare — `.success(let v)` where `v: Void`) now capture a `Bool` instead. Rename or branch accordingly.
- **Early-return paths now call completion.** Previously, calling `unsubscribe(completion:)` when no FCM token was saved locally (or when `accountAnonymousUid` was missing) silently dropped the completion handler. These paths now always fire completion so callers awaiting the result don't hang. Differentiation between the two:
  - **No saved FCM token** (the "user hasn't subscribed in this device session" case) → `completion(.success(false))`. Same semantics as the backend's "no matching contact" outcome.
  - **No `accountAnonymousUid`** (the "`unsubscribe()` called before `configure()`" SDK-misuse case) → `completion(.failure(DashXClientError.customError(message: ...)))`. Distinct from `success: false` so callers can branch — and so the boolean stays a clean signal for legitimate non-error outcomes only.

### Fixed

- **`reset()` no longer races with the in-flight `unsubscribe()` mutation it triggers.** `reset()` calls `unsubscribe()` and then immediately wipes `self.accountUid`. The unsubscribe mutation was reading `self.accountUid` lazily (inside Firebase's `deleteToken` callback that fires after `reset()` has already returned) — so the mutation went to the backend with `accountUid: null` even when the user had a non-null UID at unsubscribe-call time. For contacts created during an identified session, the backend's lookup couldn't match, the mutation silently returned `success: false`, and the contact remained subscribed on the server. `unsubscribe()` now snapshots `self.accountUid` into a local at call-entry alongside the existing `token` and `anonymousUid` snapshots, so the mutation sees the pre-reset identity correctly even when the wipe happens concurrently. `reset()`'s public behavior is unchanged — still synchronous, still wipes state immediately on the calling thread.

## [1.4.1] — 2026-04-21

### Fixed

- **Main-thread deadlock on cold-launch notification tap.** `SystemContextEnvironment.live`'s static-init path gated off-main `UIScreen` reads through `DispatchQueue.main.sync`. On cold launch, `DashX.configure()`'s `EventQueue.shared.flush()` dispatch made the background serial queue the first thread to touch `SystemContext.shared` — it grabbed the `.live` init lock and began `main.sync`'ing for the screen. Meanwhile iOS delivered `userNotificationCenter(_:didReceive:)` on main, which flowed into `DashXClient.track(...)` and also tried to touch `SystemContext.shared` — blocking on the same Swift static-init lock the background was holding. Main waited on background, background waited on main → app froze with a white screen until the iOS watchdog killed it. Fix drops the `main.sync` hop and reads the screen directly from whatever thread touches `.live` first — restores the pre-1.3.0 behaviour. Bug was introduced in 1.3.0 (silent → alert push migration); 1.3.x and 1.4.0 are all affected. See `Sources/DashX/SystemContext.swift`.

## [1.4.0] — 2026-04-20

### Breaking

- **SPM now ships binary XCFrameworks instead of compiling from source.** `Package.swift`'s `DashX` and `DashXNotificationServiceExtension` targets are `.binaryTarget` entries pointing at the committed `xcframeworks/` — the same artifacts CocoaPods consumers already link. Apollo is statically baked into `DashX.xcframework` and hidden behind `@_implementationOnly import`, so it no longer appears in the consumer's SPM dependency graph and cannot collide with a host app's own Apollo version. This is the entire motivation for the release — consumers on any Apollo version can now upgrade without hitting SPM resolver conflicts.
- **`DashXCore` is no longer an SPM product.** Its public types (`NavigationAction`, `ActionButton`, `DashXNotificationData`, `DashXNotificationKeys`, `DashXNotificationMessage`, `Constants`, and the `KeyedDecodingContainer` / `Dictionary` extensions) are re-exported through the `DashX` module. Migration: remove any `import DashXCore` from consumer code — `import DashX` already covers them.
- **`apollo-ios` dropped from `Package.swift` dependencies.** If you were importing `Apollo` or `ApolloAPI` transitively through DashX (unsupported — they were flagged `@_implementationOnly`), declare the package explicitly in your own `Package.swift`.

### Added

- `build-project/DashX.xcodeproj` now carries unit-test targets (`DashXTests`, `DashXNotificationServiceExtensionTests`) and an aggregate `DashXTests` scheme. Tests live here rather than in `Package.swift`'s `.testTarget` because binary SPM targets can't satisfy `@testable import`. `project.yml` splits settings per config — Debug builds with `ENABLE_TESTABILITY=YES` for tests, Release builds with `BUILD_LIBRARIES_FOR_DISTRIBUTION=YES` for xcframework archiving.
- `README.md` and `CONTRIBUTING.md` updated to describe the binary-SPM layout and the xcodeproj-based test flow.

### Unchanged

- `DashXFirebase` stays a regular source target with `FirebaseMessaging` as a declared dep. Firebase is a runtime-shared singleton (`FirebaseApp`, `Messaging.delegate`, APNs token registration) and has to be the same instance the host app uses — we can't bake our own copy in.
- CocoaPods path is unchanged. `DashX.podspec` still ships the two `vendored_frameworks` subspecs (`DashX/SDK`, `DashX/NotificationServiceExtension`) from the same `xcframeworks/` directory. Consumer Podfile snippets don't change.

## [1.3.2] — 2026-04-20

Previous releases — see git log.
