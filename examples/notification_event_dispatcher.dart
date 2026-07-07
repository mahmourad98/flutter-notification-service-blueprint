import 'messaging_interface.dart';
import 'notification_model.dart';
import 'notification_state_interface.dart';
import 'notification_tap_router.dart';

/// The sole infra → app-layer edge.
///
/// Every side effect that results from a push notification traces back to
/// this one file — see ../README.md § Event Dispatcher and § Extension
/// Points.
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
    // .listen() here — see README § Extension Points. Nowhere else.
  }

  void dispatchNotificationTap(NotificationModel notification) {
    _state.markAsRead(notification.id);
    _tapRouter.open(notification, openListOnMiss: true);
  }

  void dispose() {
    // cancel subscriptions
  }
}
