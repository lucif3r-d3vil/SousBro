import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/cook/cook_timers.dart';
import 'package:sousbro/cook/timer_alarms.dart';
import 'package:sousbro/providers.dart';

class MockAlarms extends Mock implements TimerAlarms {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => registerFallbackValue(DateTime.utc(2000)));

  late MockAlarms alarms;
  late SharedPreferences prefs;
  var now = DateTime.utc(2026, 12, 21, 18);

  void stubAlarms() {
    when(
      () => alarms.schedule(
        id: any(named: 'id'),
        endsAt: any(named: 'endsAt'),
        title: any(named: 'title'),
        text: any(named: 'text'),
        recipeId: any(named: 'recipeId'),
      ),
    ).thenAnswer((_) async {});
    when(() => alarms.cancel(any())).thenAnswer((_) async {});
  }

  ProviderContainer container() {
    final c = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        timerAlarmsProvider.overrideWithValue(alarms),
        clockProvider.overrideWithValue(() => now),
      ],
    );
    addTearDown(c.dispose);
    return c;
  }

  setUp(() async {
    now = DateTime.utc(2026, 12, 21, 18);
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    alarms = MockAlarms();
    stubAlarms();
  });

  Future<CookTimer> startOne(ProviderContainer c, {int seconds = 600}) => c
      .read(cookTimersProvider.notifier)
      .start(label: '10–12 min', seconds: seconds, recipeId: 'r1', recipeTitle: 'Dal', step: 2);

  List<dynamic> saved() => jsonDecode(prefs.getString(cookTimersKey) ?? '[]') as List;

  test('start schedules an alarm at the end time and saves the timer', () async {
    final c = container();
    final t = await startOne(c);
    expect(c.read(cookTimersProvider).single.id, t.id);
    verify(
      () => alarms.schedule(
        id: t.id,
        endsAt: now.add(const Duration(minutes: 10)),
        title: 'Timer done: 10–12 min',
        text: 'Dal · step 3',
        recipeId: 'r1',
      ),
    ).called(1);
    expect(saved().single['label'], '10–12 min');
    expect(saved().single['step'], 2);
  });

  test('cancel removes the timer and cancels its scheduled alarm', () async {
    final c = container();
    final t = await startOne(c);
    await c.read(cookTimersProvider.notifier).cancel(t.id);
    expect(c.read(cookTimersProvider), isEmpty);
    expect(saved(), isEmpty);
    verify(() => alarms.cancel(t.id)).called(1);
  });

  test('timers come back after a restart; finished ones are dropped', () async {
    final first = container();
    final short = await startOne(first, seconds: 60);
    final long = await startOne(first, seconds: 900);
    first.dispose();

    now = now.add(const Duration(minutes: 5));
    clearInteractions(alarms);
    final c = container();
    final restored = c.read(cookTimersProvider);
    expect([for (final t in restored) t.id], [long.id]);
    expect(restored.single.leftAt(now), const Duration(minutes: 10));
    expect(saved().length, 1, reason: 'the finished one is removed from disk too');
    verifyNever(() => alarms.cancel(short.id));
    verify(
      () => alarms.schedule(
        id: long.id,
        endsAt: any(named: 'endsAt'),
        title: any(named: 'title'),
        text: any(named: 'text'),
        recipeId: any(named: 'recipeId'),
      ),
    ).called(1);
  });

  test('pause cancels the alarm; resume schedules the time that was left', () async {
    final c = container();
    final ctl = c.read(cookTimersProvider.notifier);
    final t = await startOne(c);
    now = now.add(const Duration(minutes: 4));
    await ctl.pause(t.id);
    verify(() => alarms.cancel(t.id)).called(1);
    expect(c.read(cookTimersProvider).single.pausedLeft, const Duration(minutes: 6));

    now = now.add(const Duration(minutes: 30));
    clearInteractions(alarms);
    await ctl.resume(t.id);
    verify(
      () => alarms.schedule(
        id: t.id,
        endsAt: now.add(const Duration(minutes: 6)),
        title: any(named: 'title'),
        text: any(named: 'text'),
        recipeId: any(named: 'recipeId'),
      ),
    ).called(1);
  });

  test('a finished timer is removed and reported', () async {
    final c = container();
    final ctl = c.read(cookTimersProvider.notifier);
    final t = await startOne(c, seconds: 30);
    final done = expectLater(ctl.done, emits(predicate<CookTimer>((d) => d.id == t.id)));
    now = now.add(const Duration(seconds: 31));
    ctl.checkExpired();
    await done;
    expect(c.read(cookTimersProvider), isEmpty);
    expect(saved(), isEmpty);
  });

  test('the method channel sends schedule and cancel to the phone', () async {
    const channel = MethodChannel('sousbro/cook_timers');
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'canScheduleExact' ? false : null;
    });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
    );
    final a = MethodChannelTimerAlarms();
    await a.schedule(id: 'x', endsAt: DateTime.utc(2026, 12, 21), title: 'T', text: 'S', recipeId: 'r');
    await a.cancel('x');
    expect(await a.canScheduleExact(), isFalse);
    await a.openExactAlarmSettings();
    expect([for (final c in calls) c.method], ['schedule', 'cancel', 'canScheduleExact', 'openExactAlarmSettings']);
    expect(calls[0].arguments, containsPair('at', DateTime.utc(2026, 12, 21).millisecondsSinceEpoch));
    expect(calls[1].arguments, {'id': 'x'});
  });
}
