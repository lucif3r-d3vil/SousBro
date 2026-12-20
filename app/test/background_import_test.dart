import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart' hide Route;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/background_import.dart';
import 'package:sousbro/import/import_panel.dart';
import 'package:sousbro/import/import_service.dart';
import 'package:sousbro/import/web.dart';
import 'package:sousbro/providers.dart';

import 'helpers/fake_http.dart';

const channel = MethodChannel('sousbro/background_import');
const url = 'https://greenbowl.example/fried-rice';

void main() {
  late List<MethodCall> calls;

  setUp(() {
    calls = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return null;
    });
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> pumpPanel(
    WidgetTester tester,
    Route page, {
    bool keepAlive = true,
    VoidCallback? onClose,
  }) async {
    final service = ImportService(
      web: WebImporter(dio: fakeDio(FakeAdapter({url: page}))),
      loadAi: () async => null,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          importServiceProvider.overrideWithValue(service),
          backgroundImportProvider.overrideWithValue(BackgroundImport()),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: ImportPanel(
              url: url,
              saveOnSuccess: false,
              keepAliveInBackground: keepAlive,
              onClose: onClose ?? () {},
              onOpenSettings: () {},
              successBuilder: (_, r) => Text('ok: ${r.title}'),
            ),
          ),
        ),
      ),
    );
  }

  List<String> methods() => calls.map((c) => c.method).toList();

  testWidgets('app import in the background: service started, then "Recipe ready to review"', (tester) async {
    await pumpPanel(tester, html(fixture('greenbowl_fried_rice.html')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused); // the user switched apps
    for (var i = 0; i < 20 && !methods().contains('finish'); i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(methods().take(2), ['requestPermission', 'start']);
    expect(calls[1].arguments, {'text': 'greenbowl.example'});
    final finish = calls.lastWhere((c) => c.method == 'finish');
    expect((finish.arguments as Map)['title'], 'Recipe ready to review');
    expect(methods().where((m) => m == 'finish'), hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  });

  testWidgets('app import finished while the app is open: no result notification', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await pumpPanel(tester, html(fixture('greenbowl_fried_rice.html')));
    await tester.pumpAndSettle();
    final finish = calls.lastWhere((c) => c.method == 'finish');
    expect((finish.arguments as Map)['title'], isNull);
  });

  testWidgets('Cancel in the notification cancels the import', (tester) async {
    final never = Completer<ResponseBody>();
    var closed = false;
    await pumpPanel(tester, (_) => never.future, onClose: () => closed = true);
    await tester.pump();
    expect(methods(), contains('start'));

    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      channel.name,
      const StandardMethodCodec().encodeMethodCall(const MethodCall('cancel')),
      (_) {},
    );
    await tester.pump();
    expect(closed, isTrue);
    expect(methods().last, 'finish');
    expect((calls.last.arguments as Map)['title'], isNull);
    never.complete(ResponseBody.fromString('', 404));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(minutes: 5));
  });

  testWidgets('the share sheet (no keep-alive) never touches the service', (tester) async {
    await pumpPanel(tester, html(fixture('greenbowl_fried_rice.html')), keepAlive: false);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
  });
}
