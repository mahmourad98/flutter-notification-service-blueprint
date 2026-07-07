import 'app_route.dart';

/// Stateless, static URL → typed route conversion.
///
/// No dependencies, trivially testable, callable from both a universal-link
/// handler and the notification tap router. See ../README.md § Tap →
/// Navigation: The Routing Pipeline.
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
