/// Sealed route hierarchy for the tap → navigation pipeline.
///
/// Kept together in one file on purpose — Dart's exhaustive `switch` over a
/// sealed class wants its variants close by. See ../README.md § Tap →
/// Navigation: The Routing Pipeline.
sealed class AppRoute {}

class HomeRoute extends AppRoute {}

/// One variant per id-addressable entity type your app deep-links into.
/// Add a sibling class per entity type — don't overload this one.
class DetailRoute extends AppRoute {
  DetailRoute(this.id);
  final int id;
}

class NotificationListRoute extends AppRoute {}

class UnknownRoute extends AppRoute {
  UnknownRoute(this.originalPath);
  final String originalPath;
}
