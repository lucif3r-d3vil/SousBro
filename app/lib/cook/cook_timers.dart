import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../providers.dart';
import 'timer_alarms.dart';

/// One running (or paused) cook timer. Saved to disk, so the timer bar comes back after the
/// app is killed; removed once it's done or cancelled.
class CookTimer {
  const CookTimer({
    required this.id,
    required this.label,
    required this.recipeId,
    required this.recipeTitle,
    required this.step,
    this.endsAt,
    this.pausedLeft,
  }) : assert((endsAt == null) != (pausedLeft == null));

  final String id;
  final String label;
  final String recipeId;
  final String recipeTitle;

  /// The step it belongs to, from 0.
  final int step;

  /// Set while running.
  final DateTime? endsAt;

  /// Set while paused: the time that was left.
  final Duration? pausedLeft;

  bool get paused => pausedLeft != null;

  Duration leftAt(DateTime now) => pausedLeft ?? endsAt!.difference(now);

  Map<String, Object?> toJson() => {
    'id': id,
    'label': label,
    'recipe_id': recipeId,
    'recipe_title': recipeTitle,
    'step': step,
    'ends_at': endsAt?.toUtc().toIso8601String(),
    'paused_left_ms': pausedLeft?.inMilliseconds,
  };

  factory CookTimer.fromJson(Map<String, dynamic> j) => CookTimer(
    id: j['id'] as String,
    label: j['label'] as String,
    recipeId: j['recipe_id'] as String,
    recipeTitle: j['recipe_title'] as String,
    step: j['step'] as int,
    endsAt: j['ends_at'] == null ? null : DateTime.parse(j['ends_at'] as String),
    pausedLeft: j['paused_left_ms'] == null ? null : Duration(milliseconds: j['paused_left_ms'] as int),
  );
}

final timerAlarmsProvider = Provider<TimerAlarms>((ref) => MethodChannelTimerAlarms());

/// The clock timers run on (tests set their own).
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

const cookTimersKey = 'cook_timers';

class CookTimersController extends Notifier<List<CookTimer>> {
  Timer? _next;
  final _done = StreamController<CookTimer>.broadcast();

  /// Timers as they finish while the app is open (the notification fires either way).
  Stream<CookTimer> get done => _done.stream;

  TimerAlarms get _alarms => ref.read(timerAlarmsProvider);
  DateTime _now() => ref.read(clockProvider)();

  @override
  List<CookTimer> build() {
    ref.onDispose(() {
      _next?.cancel();
      _done.close();
    });
    final raw = ref.read(sharedPrefsProvider).getString(cookTimersKey);
    var timers = <CookTimer>[];
    if (raw != null) {
      try {
        timers = [for (final j in jsonDecode(raw) as List) CookTimer.fromJson(j as Map<String, dynamic>)];
      } on Object {
        timers = [];
      }
    }
    // Finished while the app was away: their alarm already rang.
    final now = _now();
    final live = [
      for (final t in timers)
        if (t.paused || t.endsAt!.isAfter(now)) t,
    ];
    if (live.length != timers.length) _save(live);
    // Alarms don't survive a reboot; scheduling again is harmless.
    for (final t in live) {
      if (!t.paused) _schedule(t);
    }
    _arm(live);
    return live;
  }

  Future<CookTimer> start({
    required String label,
    required int seconds,
    required String recipeId,
    required String recipeTitle,
    required int step,
  }) async {
    final t = CookTimer(
      id: const Uuid().v4(),
      label: label,
      recipeId: recipeId,
      recipeTitle: recipeTitle,
      step: step,
      endsAt: _now().add(Duration(seconds: seconds)),
    );
    _set([...state, t]);
    await _schedule(t);
    return t;
  }

  Future<void> cancel(String id) async {
    _set([
      for (final t in state)
        if (t.id != id) t,
    ]);
    await _unschedule(id);
  }

  Future<void> pause(String id) async {
    final t = state.where((t) => t.id == id).firstOrNull;
    if (t == null || t.paused) return;
    _replace(
      t,
      CookTimer(
        id: t.id,
        label: t.label,
        recipeId: t.recipeId,
        recipeTitle: t.recipeTitle,
        step: t.step,
        pausedLeft: t.leftAt(_now()),
      ),
    );
    await _unschedule(id);
  }

  Future<void> resume(String id) async {
    final t = state.where((t) => t.id == id).firstOrNull;
    if (t == null || !t.paused) return;
    final running = CookTimer(
      id: t.id,
      label: t.label,
      recipeId: t.recipeId,
      recipeTitle: t.recipeTitle,
      step: t.step,
      endsAt: _now().add(t.pausedLeft!),
    );
    _replace(t, running);
    await _schedule(running);
  }

  /// Removes timers that have run out and reports them on [done].
  void checkExpired() {
    final now = _now();
    final finished = [
      for (final t in state)
        if (!t.paused && !t.endsAt!.isAfter(now)) t,
    ];
    if (finished.isEmpty) return _arm(state);
    _set([
      for (final t in state)
        if (!finished.contains(t)) t,
    ]);
    finished.forEach(_done.add);
  }

  void _replace(CookTimer old, CookTimer next) => _set([for (final t in state) t.id == old.id ? next : t]);

  void _set(List<CookTimer> timers) {
    state = timers;
    _save(timers);
    _arm(timers);
  }

  void _save(List<CookTimer> timers) =>
      ref.read(sharedPrefsProvider).setString(cookTimersKey, jsonEncode([for (final t in timers) t.toJson()]));

  /// Wakes up when the next timer runs out.
  void _arm(List<CookTimer> timers) {
    _next?.cancel();
    final ends = [for (final t in timers) ?t.endsAt]..sort();
    if (ends.isEmpty) return;
    final wait = ends.first.difference(_now());
    _next = Timer(wait.isNegative ? Duration.zero : wait, checkExpired);
  }

  Future<void> _unschedule(String id) async {
    try {
      await _alarms.cancel(id);
    } on Object {
      // Nothing scheduled on this platform.
    }
  }

  Future<void> _schedule(CookTimer t) async {
    try {
      await _alarms.schedule(
        id: t.id,
        endsAt: t.endsAt!,
        title: 'Timer done: ${t.label}',
        text: '${t.recipeTitle} · step ${t.step + 1}',
        recipeId: t.recipeId,
      );
    } on Object {
      // No alarm (e.g. no platform side): the in-app timer still runs.
    }
  }
}

final cookTimersProvider = NotifierProvider<CookTimersController, List<CookTimer>>(CookTimersController.new);
