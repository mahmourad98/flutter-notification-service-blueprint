import 'app_route.dart';

/// Turns a parsed route into actual navigation.
///
/// Implementations wrap whatever router the app uses (GoRouter, Navigator
/// 2.0, etc.) — this contract stays router-agnostic on purpose so the rest
/// of the pipeline doesn't care which one you picked.
abstract interface class NavigationRouteHandler {
  Future<bool> handleRoute(AppRoute route);
}
