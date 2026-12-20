import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/background_import.dart';
import 'package:sousbro/import/import_panel.dart';
import 'package:sousbro/providers.dart';

const channel = MethodChannel('sousbro/background_import');
const url = 'https://greenbowl.example/fried-rice';

void main() {
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return c.method == 'enqueue' ? true : null;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  /// The service relays an event to the app's engine.
  Future<void> event(WidgetTester tester, String type, String id, [String? text]) async {
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall('event', {'type': type, 'id': id, 'text': text})),
      (_) {},
    );
    await tester.pump();
  }

  Future<void> pumpPanel(WidgetTester tester, {VoidCallback? onClose, void Function(String)? onResult}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [backgroundImportProvider.overrideWithValue(BackgroundImport())],
        child: MaterialApp(
          home: Scaffold(
            body: ImportPanel(url: url, onClose: onClose ?? () {}, onResult: onResult ?? (_) {}),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  String enqueuedId() => (calls.firstWhere((c) => c.method == 'enqueue').arguments as Map)['id'] as String;

  testWidgets('the paste flow queues the link in the service as "paste", shows progress, then hands over the result', (
    tester,
  ) async {
    String? result;
    await pumpPanel(tester, onResult: (id) => result = id);
    expect(calls.map((c) => c.method), ['requestPermission', 'enqueue']);
    final args = calls[1].arguments as Map;
    expect((args['url'], args['source']), (url, 'paste'));
    final id = enqueuedId();

    await event(tester, 'progress', 'someone-else', 'Not mine…');
    expect(find.text('Not mine…'), findsNothing);
    await event(tester, 'progress', id, 'Reading the recipe from the caption…');
    expect(find.text('Reading the recipe from the caption…'), findsOneWidget);

    await event(tester, 'failed', id);
    expect(result, id, reason: 'the result screen shows the error with Details');
  });

  testWidgets('Cancel cancels this import in the service', (tester) async {
    var closed = false;
    await pumpPanel(tester, onClose: () => closed = true);
    await tester.tap(find.text('Cancel'));
    await tester.pump();
    expect(closed, isTrue);
    final cancel = calls.lastWhere((c) => c.method == 'cancel');
    expect((cancel.arguments as Map)['id'], enqueuedId());
  });

  testWidgets('a cancel from the notification closes the panel', (tester) async {
    var closed = false;
    await pumpPanel(tester, onClose: () => closed = true);
    await event(tester, 'cancelled', enqueuedId());
    expect(closed, isTrue);
  });

  testWidgets('closing the panel mid-import cancels it; after the result it does not', (tester) async {
    await pumpPanel(tester);
    final first = enqueuedId();
    await tester.pumpWidget(const SizedBox());
    expect(calls.where((c) => c.method == 'cancel').map((c) => (c.arguments as Map)['id']), [first]);

    calls.clear();
    await pumpPanel(tester);
    await event(tester, 'ok', enqueuedId());
    await tester.pumpWidget(const SizedBox());
    expect(calls.where((c) => c.method == 'cancel'), isEmpty);
  });
}
