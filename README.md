# Notification Service — Architecture Blueprint

Production-tested pattern for a Flutter push-notification pipeline: FCM ingestion, reactive unread/list state, tap-to-navigation routing, cross-isolate background delivery, and cold-start sequencing. Infrastructure layer only — no business logic, no app-specific event wiring. Extension points are marked where those plug in.

## Scope

Covers: message ingestion (foreground / background / tap), reactive notification state, tap→navigation routing, background-isolate delivery, cold-start replay, local (in-foreground) presentation, the storage contract, DI/bootstrap order.

Excludes by design: app-specific event classification and any service-to-service side effects triggered by a notification. Both are real capabilities of this architecture — the extension points are documented — but their content is unique to each app and doesn't belong in a reusable blueprint.

## Design Principles

| Principle | What it means here |
|---|---|
| Infra never calls app code | The messaging layer only emits on streams. Zero references to app state, business services, or navigation. |
| One dispatcher, one edge | Exactly one class subscribes to the infra streams and turns them into side effects. Everything else is downstream of it, not a second listener. |
| One router, all tap sources | In-app taps, OS taps (background/terminated), and local-banner taps all resolve through the same function. No per-source duplication. |
| Idempotency over prevention | Background delivery can double-fire by construction (isolate + storage + replay all in play). Make the second application a no-op instead of trying to prevent duplicates. |
| Cold start reuses the warm path | A buffered cold-start event replays onto the *same* stream a live event uses, so dispatcher side effects aren't a special case. |
| Last state wins, nothing queues | Pre-readiness events overwrite a single pending slot. The system answers "where do I navigate right now," not "replay everything that happened before ready." |

## Pipeline at a Glance

![Architecture overview](diagrams/architecture.png)

Cold start adds one thing in front of this — see [Cold Start & Startup Sequencing](#cold-start--startup-sequencing).

## Module Layout

| File | Responsibility | Example |
|---|---|---|
| `notification_model.dart` | Shared notification DTO | [examples/notification_model.dart](examples/notification_model.dart) |
| `messaging_interface.dart` | Contract: streams + lifecycle methods | [examples/messaging_interface.dart](examples/messaging_interface.dart) |
| `messaging_service.dart` | FCM implementation, isolate entry points | *(your implementation)* |
| `notification_state_interface.dart` | Reactive unread-count + cached-list contract | [examples/notification_state_interface.dart](examples/notification_state_interface.dart) |
| `notification_state_service.dart` | Implementation, backed by the storage provider | *(your implementation)* |
| `notification_event_dispatcher.dart` | Sole infra→app wiring point | [examples/notification_event_dispatcher.dart](examples/notification_event_dispatcher.dart) |
| `notification_tap_router.dart` | Tap → navigation, single entry point | [examples/notification_tap_router.dart](examples/notification_tap_router.dart) |
| `navigation_route_handler.dart` | Route → navigation contract | [examples/navigation_route_handler.dart](examples/navigation_route_handler.dart) |
| `notification_storage_provider.dart` | Key-value persistence, isolate-safe | [examples/notification_storage_provider.dart](examples/notification_storage_provider.dart) |
| `local_notification_service.dart` | Foreground banner presentation | *(your implementation)* |
| `app_route.dart` | Sealed route hierarchy | [examples/app_route.dart](examples/app_route.dart) |
| `route_parser.dart` | Reusable link-parsing pattern | [examples/route_parser.dart](examples/route_parser.dart) |

Full index, with the dependency graph between files: [examples/README.md](examples/README.md).

## Components

### 1. Messaging Service (infrastructure)

```dart
abstract interface class MessagingInterface {
  Stream<NotificationModel> get onForegroundMessage;
  Stream<NotificationModel> get onMessageTapped;

  Future<void> init();
  Future<void> syncPendingToken();
  Future<void> subscribeToTopic(String topic);
  Future<void> unsubscribeFromTopic(String topic);
  Future<void> processPendingInitialNotification();
  void dispose();
}
```

Full contract: [`examples/messaging_interface.dart`](examples/messaging_interface.dart).

Pure infrastructure — no reference to app-layer types anywhere in the implementation. It emits; it never calls app code directly. If the app needs to classify certain payloads into domain-specific events, add a third stream here (see [Extension Points](#extension-points)) and keep the classification logic thin.

**Bootstrap (`init()`), in order:**
1. Request notification permissions.
2. On iOS, wait for the APNS token to become available before requesting the FCM token — it fails silently without one. Poll with backoff (e.g. 5 attempts, linear delay) rather than a single try.
3. Retrieve the FCM token, persist it locally, and post it to the backend if the user is already authenticated.
4. Attach a token-refresh listener — tokens rotate; re-sync on rotation.
5. Bind the cross-isolate port (see [Cross-Isolate Background Delivery](#cross-isolate-background-delivery)) — do this before any background message can plausibly arrive.
6. Wire the underlying plugin's message handlers to the internal streams.

Wrap every step so a failure doesn't block app startup — log and continue.

**Token lifecycle:** posting the token must short-circuit when the user isn't authenticated yet. Call `syncPendingToken()` explicitly right after login completes — don't assume `init()` alone covers it, since `init()` typically runs before auth state is known. Persist the token locally regardless of auth state so a post-login sync has something to send.

### 2. Reactive Notification State

```dart
abstract interface class NotificationStateInterface {
  // Exposed as observable state — ValueNotifier, a Rx type, a
  // StateNotifier, or a Stream + cached value, depending on your
  // state-management choice. The UI observes these directly.
  int get unreadCount;
  List<NotificationModel> get cachedNotifications;

  Future<void> init();
  Future<void> loadCachedNotifications();
  void addNotification(NotificationModel notification); // idempotent by id, increments unread
  void markAsRead(String notificationId);                // clamps at 0
  void recomputeUnread();                                 // after bulk list mutation
  void setUnreadCount(int count);                          // authoritative server value
  Future<void> clearAll();
  void dispose();
}
```

Full contract: [`examples/notification_state_interface.dart`](examples/notification_state_interface.dart).

`unreadCount` has more than one legitimate writer: a server-provided value, a local increment on arrival, a local decrement on read, and a full recompute after bulk changes. The exposed field is the single source of truth for *reading* — but be deliberate about *write ordering*. A stale server value arriving after a fresher local decrement can silently revert the badge. If any backend endpoint returns an unread count, that's a write path into this state — audit all of them, not just the notification-specific one.

On load, reconcile the persisted count against the actual unread items in the cached list rather than trusting the persisted count blindly — this self-heals drift from an earlier version's bugs or an interrupted write.

Cap the cached list (e.g. 100 items). It's a rolling recent-activity feed, not an archive.

### 3. Event Dispatcher

![Event dispatcher detail](diagrams/dispatcher.png)

```dart
class NotificationEventDispatcher {
  NotificationEventDispatcher(this._messaging, this._state, this._tapRouter);

  final MessagingInterface _messaging;
  final NotificationStateInterface _state;
  final NotificationTapRouter _tapRouter;

  bool _started = false;

  void start() {
    if (_started) return;
    _started = true;
    _messaging.onForegroundMessage.listen(_state.addNotification);
    _messaging.onMessageTapped.listen(dispatchNotificationTap);
    // App-specific streams (event classification) get an additional
    // .listen() here — see Extension Points. Nowhere else.
  }

  void dispatchNotificationTap(NotificationModel notification) {
    _state.markAsRead(notification.id);
    _tapRouter.open(notification, openListOnMiss: true);
  }

  void dispose() {
    // cancel subscriptions
  }
}
```

Full implementation: [`examples/notification_event_dispatcher.dart`](examples/notification_event_dispatcher.dart).

`start()` is idempotent — safe to call from a bootstrap sequence that might run twice. `dispatchNotificationTap` is public and called from two places: the FCM tap stream, and directly from a local (foreground) notification's own tap handler — both need identical behavior, so neither reimplements it.

### 4. Tap Router

```dart
abstract interface class NavigationRouteHandler {
  Future<bool> handleRoute(AppRoute route);
}

class NotificationTapRouter {
  const NotificationTapRouter(this._navigation);

  final NavigationRouteHandler _navigation;

  Future<void> open(
    NotificationModel notification, {
    required bool openListOnMiss,
  }) async {
    final actionUrl = notification.actionUrl;
    if (actionUrl != null && actionUrl.isNotEmpty) {
      await _launchExternally(actionUrl); // terminal — no fallback, even on failure
      return;
    }

    final pageUrl = notification.pageUrl;
    if (pageUrl != null && pageUrl.isNotEmpty) {
      final route = RouteParser.parse(Uri.parse(pageUrl));
      if (route is! UnknownRoute) {
        await _navigation.handleRoute(route);
        return;
      }
    }

    if (openListOnMiss) {
      await _navigation.handleRoute(const NotificationListRoute());
    }
    // In-app taps with no target: no-op — already on the list.
  }
}
```

Full implementation: [`examples/notification_tap_router.dart`](examples/notification_tap_router.dart), depending on [`examples/navigation_route_handler.dart`](examples/navigation_route_handler.dart).

One function, three tap sources (in-app list, OS tap, local banner tap) — `openListOnMiss` is the only parameter, because it's the only behavior that legitimately differs between them: OS-originated taps with no target fall back to the notification list; in-app taps with no target just no-op, since the user is already looking at the list.

`actionUrl` precedence is deliberate and terminal: if set, `pageUrl` is never consulted, even if the external launch fails. That's a real trade-off — a failed external launch currently has no fallback and no user-visible signal. Decide deliberately whether the app needs one rather than inheriting the gap by default.

### 5. Storage Provider

```dart
abstract interface class NotificationStorageProvider {
  int getUnreadCount();
  Future<void> saveUnreadCount(int count);

  List<Map<String, dynamic>> getCachedNotifications();
  Future<void> saveNotificationsCache(List<Map<String, dynamic>> notifications);

  List<String> getProcessedMessageIds();
  Future<void> saveProcessedMessageIds(List<String> ids);

  Future<void> clearAll();
}
```

Full contract: [`examples/notification_storage_provider.dart`](examples/notification_storage_provider.dart).

Hard constraint, not a style choice: this must be constructible and usable from a background isolate — no Flutter engine guaranteed running, no plugin registry, no service locator. That rules out any storage backend that depends on plugin-channel initialization at the point of use. Verify the chosen backend (a lightweight key-value store — options like GetStorage, Hive, or `shared_preferences` all work if isolate-safe in your setup) works from a bare, `main()`-less isolate before committing, not after.

Don't register this in a DI container that isn't itself isolate-reachable — construct it directly wherever it's needed, including a `const`, `@pragma('vm:entry-point')`-annotated accessor for the background entry point.

### 6. Local Notification Layer

Top-level, not class-bound, functions — the background isolate calls into these without an object graph to hang them off:

- `initLocalNotificationsPlugin()` — idempotent, safe to call from both isolates.
- `showLocalNotification(...)` — renders the in-foreground banner. Needed because the OS-level foreground alert should be disabled at plugin registration — otherwise foreground messages double up: the OS's own banner plus this one.
- `cancelNotificationId(...)` / `cancelAllNotifications()`.
- `onDidSelectNotification(...)` — foreground-banner tap handler. Delegates to the dispatcher's `dispatchNotificationTap`, guarded by a registration/liveness check — the background isolate can trigger plugin callbacks without the app's DI graph being alive, so check before touching it.
- Track a bounded window of recently-shown message ids (e.g. last 50) to dedup *banners* for redelivered messages — a separate concern from the cached-list's idempotency-by-id, which prevents duplicate list entries, not duplicate banners.

No dedicated example file here — this layer is mostly glue code around whichever local-notification plugin you pick, not a reusable contract.

## Cross-Isolate Background Delivery

![Background isolate delivery](diagrams/background-isolate.png)

The registered background message handler runs in its own, freshly spawned isolate: no access to the app's `main()` state, no service locator, no live stream subscriptions from the foreground isolate. Consequences, in order:

1. **Firebase must be re-initialized locally** inside the handler — `Firebase.initializeApp()` runs again, isolate-local.
2. **State can't be updated directly** — there's no reachable `NotificationStateInterface` instance. Persist through the storage provider instead, constructed directly, not resolved from a locator.
3. **The rest of the app doesn't know a message arrived** unless told explicitly — forward a serialized envelope over a native isolate-to-isolate channel (`IsolateNameServer` in Dart) to a port the main isolate registered at startup. Treat this as best-effort: the main isolate might not be alive, or might not have registered the port yet.
4. **Design for double delivery, not against it.** Both the storage write (durable, always attempted) and the port forward (fast path, best-effort) can end up applying the same message. Make the consuming operation (`addNotification`) idempotent by id so applying it twice is a no-op, rather than trying to guarantee exactly-once delivery across an isolate boundary — that guarantee is expensive and this problem doesn't need it.
5. **Mark the entry point.** The background handler, and anything it calls into directly (the isolate-safe storage accessor, etc.), need `@pragma('vm:entry-point')` so the compiler doesn't tree-shake them — they're only ever reached via a platform callback, never from a visible call site in app code.

## Cold Start & Startup Sequencing

A push tap or deep link that cold-starts the app is pushed as the *only* route on the navigation stack — nothing beneath it, so the platform back gesture / AppBar back button has nowhere to go. The fix isn't in the tap handler; it's in sequencing.

![Cold start sequencing](diagrams/startup-sequence.png)

1. **Buffer, don't emit, at first launch.** Capture whatever cold-start payload the platform hands over into a single pending slot. Don't emit yet — nothing downstream has subscribed, and there's no base route to land on top of regardless.
2. **Splash owns the base route, not the destination.** It resolves auth state and pushes whatever the app's real base is (home, or an auth flow) — giving the eventual destination something to sit on top of.
3. **Flip a readiness signal once the base route is committed** — not on `initState`, not on the first frame, but after the push has actually landed, since the eventual replay does an imperative push that snapshots the current stack synchronously.
4. **Replay onto the same stream, not a separate code path.** Flush the pending slot by emitting onto the exact stream a live event would use. This is the detail that matters: mark-as-read, routing, and any other dispatcher-side wiring apply identically whether the event was cold-start or live. A tempting shortcut — pushing the destination directly from splash — silently skips all of that.
5. **Gate warm events on readiness too, and last-wins.** A tap or link arriving *before* the readiness flag flips (including a legitimate warm event racing a slow splash) overwrites the same pending slot rather than queuing. Only the most recent matters. After readiness, events emit immediately with no buffering.

One platform quirk worth anticipating: some OS-level link-handling plugins replay the cold-start link a second time immediately after you subscribe to their live stream (observed on Android with common `app_links`-style packages). If the buffer treats identical consecutive events as one pending slot (last-wins, not append), this replay is absorbed automatically — no extra dedup logic needed.

## Tap → Navigation: The Routing Pipeline

Treat a notification's navigation target as a deep link, even if it never crosses a network boundary — same parser, same route type, same navigation handler as universal/app links, if the app has those too. One shared pipeline beats two parallel ones that can drift apart.

![Routing decision flow](diagrams/routing-flow.png)

```dart
sealed class AppRoute {}

class HomeRoute extends AppRoute {}

class DetailRoute extends AppRoute {     // one variant per id-addressable entity type
  DetailRoute(this.id);
  final int id;
}

class NotificationListRoute extends AppRoute {}

class UnknownRoute extends AppRoute {
  UnknownRoute(this.originalPath);
  final String originalPath;
}

class RouteParser {
  static AppRoute parse(Uri uri) {
    final segments = uri.pathSegments;
    if (segments.isEmpty) return HomeRoute();

    switch (segments.first) {
      case 'items': // repeat this case per entity type the app deep-links into
        final id = int.tryParse(segments.length > 1 ? segments[1] : '');
        return (id != null && id > 0) ? DetailRoute(id) : UnknownRoute(uri.path);
      default:
        return UnknownRoute(uri.path);
    }
  }
}
```

Full source: [`examples/app_route.dart`](examples/app_route.dart) and [`examples/route_parser.dart`](examples/route_parser.dart).

Rules that generalize regardless of how many route types the app ends up with:

- **Stateless, static parser.** No dependencies, trivially testable, callable from both a universal-link handler and the notification tap router.
- **IDs only, never preloaded models.** A detail route carries an id; the destination screen fetches its own data. Keeps the route type small and keeps the parser from needing knowledge of the data layer.
- **Unknown is a first-class case, not an exception.** Malformed or unrecognized paths become `UnknownRoute`, handled explicitly (typically: log, then either a generic fallback screen or treated as a miss) — never thrown.
- **External path shape and internal navigation shape are allowed to differ.** A flat external path (`/items/42`) can map to a deeply nested internal route — that translation belongs in the navigation-handling layer, not the parser. Keeps the external link contract stable even if internal navigation structure changes later.
- **Validate the host before parsing.** If links arrive from outside the app (universal/app links), check the host against the app's own expected domain(s) first and drop anything else — don't rely solely on OS-level link verification as the only gate.

## Registration & Bootstrap Order

1. Construct the storage provider directly — not through the DI container (see the [Storage Provider](#5-storage-provider) constraint).
2. Register the state service, messaging service, and dispatcher as lazy singletons, in that dependency order.
3. `state.init()`, then `messaging.init()`, then `dispatcher.start()` — start the dispatcher only once both dependencies are ready, so nothing it subscribes to can fire into a half-built object graph.
4. Bind the cross-isolate port before step 3 completes — a background message can arrive at any time once the app process exists, even before foreground bootstrap finishes.
5. Once the app has established its base route (see [Cold Start](#cold-start--startup-sequencing)): call `processPendingInitialNotification()`.

None of this ordering is fragile in practice, because of the buffering — if the dispatcher subscribes a beat late, the cold-start event is sitting in a buffer, not lost on the floor.

The route→navigation handler (`NavigationRouteHandler` implementation) is typically stateless — cheap enough that each consumer (the tap router, a deep-link dispatcher if the app has one) can construct its own instance inline rather than resolving a shared singleton from the container.

## Integration Points

Generic hooks any app wires up, regardless of business domain:

- **Post-login** — call the token-sync method explicitly. Don't rely on `init()` alone; it likely ran before the user was authenticated.
- **App resume** (`AppLifecycleState.resumed`) — reload the cached list from storage. Background-isolate writes may have happened while backgrounded.
- **A notifications/inbox screen** — reads the cached list and unread count directly from the state service; calls `markAsRead` / bulk-read / clear as the user interacts.
- **Logout** — clear cached state and unsubscribe any topic subscriptions tied to the departing user.

## Extension Points

Two things this blueprint deliberately stops short of, because they're entirely app-specific:

**Domain-event classification.** Real payloads often carry more meaning than "a notification arrived" — a `type` field in the FCM `data` payload the app wants to classify into its own enum and react to structurally, independent of whether the user ever taps it. Add a third stream to the messaging interface for this, classified at the point the raw message is parsed. Keep the classification logic — the mapping from payload shape to the app's event type — outside the reusable parts of this pipeline entirely.

**Side effects tied to those events.** Once classified, some events should trigger app behavior beyond "show/store a notification" — refresh some cached app state, notify another in-memory service, whatever the app needs. Wire these in the dispatcher, and only in the dispatcher (principle #2, above). A second, parallel listener on the same stream is exactly the kind of distributed ownership this architecture exists to avoid. If a given event type has no side effect, that's a legitimate, explicit no-op — not a gap.

## Design Decisions — Quick Reference

| Decision | Why |
|---|---|
| Idempotent-by-id inserts everywhere a message can land | Background-isolate delivery can double-apply by construction; prevention is expensive, no-op-on-repeat is free |
| Cold-start replay uses the tap stream only, never the foreground-message stream | Avoids re-running event classification / side effects for a message already processed once in the background |
| `actionUrl` (external) takes precedence over `pageUrl` (internal) and is terminal | Keeps the two navigation modes from fighting; trade-off is a failed external launch has no fallback today — worth a deliberate per-app decision |
| Route parser is stateless and static | Callable from both notification taps and universal links with zero shared state or setup |
| Detail routes carry ids, never preloaded data | Keeps the routing layer decoupled from the data layer |
| Storage provider constructed directly, not via DI container | Must be reachable from a background isolate that has no access to the container |
| Pending-event buffer overwrites, never queues | The system answers "where now," not "replay everything since launch" |
| Dispatcher is the only stream subscriber | Every side effect traces to one file; no second listener can silently diverge |
