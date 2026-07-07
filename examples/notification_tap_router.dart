import 'app_route.dart';
import 'navigation_route_handler.dart';
import 'notification_model.dart';
import 'route_parser.dart';

/// Single entry point turning a tapped notification into navigation —
/// shared by in-app taps, OS taps (background/terminated), and local-banner
/// taps. See ../README.md § Tap Router.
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
      await _navigation.handleRoute(NotificationListRoute());
    }
    // In-app taps with no target: no-op — already on the list.
  }

  Future<void> _launchExternally(String url) async {
    // Plug in url_launcher or your platform channel of choice.
  }
}
