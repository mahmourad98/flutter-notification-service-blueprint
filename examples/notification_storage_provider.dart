/// Key-value persistence contract.
///
/// Hard constraint, not a style choice: must be constructible and usable
/// from a background isolate — no Flutter engine guaranteed running, no
/// plugin registry, no service locator. See ../README.md § Storage Provider.
abstract interface class NotificationStorageProvider {
  int getUnreadCount();
  Future<void> saveUnreadCount(int count);

  List<Map<String, dynamic>> getCachedNotifications();
  Future<void> saveNotificationsCache(List<Map<String, dynamic>> notifications);

  List<String> getProcessedMessageIds();
  Future<void> saveProcessedMessageIds(List<String> ids);

  Future<void> clearAll();
}
