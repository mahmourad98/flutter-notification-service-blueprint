/// Shared notification payload used across the pipeline.
///
/// See ../README.md for how each field is used.
class NotificationModel {
  const NotificationModel({
    required this.id,
    this.title,
    this.body,
    this.actionUrl,
    this.pageUrl,
    this.data = const {},
  });

  final String id;
  final String? title;
  final String? body;

  /// External URL — takes precedence over [pageUrl] and is terminal.
  final String? actionUrl;

  /// Internal deep-link-style path, e.g. "items/42".
  final String? pageUrl;

  final Map<String, dynamic> data;
}
