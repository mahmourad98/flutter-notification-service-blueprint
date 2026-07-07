import 'notification_model.dart';

/// Pure infrastructure contract. Implementations wrap FCM (or an equivalent
/// push provider) and must never call into app-layer code directly — only
/// emit on these streams. See ../README.md § Messaging Service.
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
