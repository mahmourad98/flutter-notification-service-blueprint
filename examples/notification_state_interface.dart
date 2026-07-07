import 'notification_model.dart';

/// Reactive unread-count + cached-list contract.
///
/// Expose the two getters as observable state — `ValueNotifier`, a `Rx`
/// type, a `StateNotifier`, or a `Stream` + cached value, depending on your
/// state-management choice. The UI observes these directly.
/// See ../README.md § Reactive Notification State.
abstract interface class NotificationStateInterface {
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
