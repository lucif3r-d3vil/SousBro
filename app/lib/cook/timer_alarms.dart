import 'package:flutter/services.dart';

/// The phone's side of cook timers (`CookTimers.kt`): an exact alarm per timer that posts a
/// "Timer done" notification with sound, even when the app is in the background or killed.
abstract class TimerAlarms {
  Future<void> schedule({
    required String id,
    required DateTime endsAt,
    required String title,
    required String text,
    required String recipeId,
  });
  Future<void> cancel(String id);

  /// False when Android 12+ hasn't granted "Alarms & reminders": alarms may then be late.
  Future<bool> canScheduleExact();

  /// Opens the system "Alarms & reminders" screen for SousBro.
  Future<void> openExactAlarmSettings();
  Future<void> requestNotificationPermission();
}

class MethodChannelTimerAlarms implements TimerAlarms {
  MethodChannelTimerAlarms([this._channel = const MethodChannel('sousbro/cook_timers')]);
  final MethodChannel _channel;

  @override
  Future<void> schedule({
    required String id,
    required DateTime endsAt,
    required String title,
    required String text,
    required String recipeId,
  }) => _channel.invokeMethod('schedule', {
    'id': id,
    'at': endsAt.millisecondsSinceEpoch,
    'title': title,
    'text': text,
    'recipeId': recipeId,
  });

  @override
  Future<void> cancel(String id) => _channel.invokeMethod('cancel', {'id': id});

  @override
  Future<bool> canScheduleExact() async => await _channel.invokeMethod<bool>('canScheduleExact') ?? true;

  @override
  Future<void> openExactAlarmSettings() => _channel.invokeMethod('openExactAlarmSettings');

  @override
  Future<void> requestNotificationPermission() => _channel.invokeMethod('requestNotificationPermission');
}
