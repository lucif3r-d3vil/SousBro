import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/import_panel.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('technical detail is hidden behind an expandable Details toggle', (tester) async {
    await tester.pumpWidget(
      wrap(ImportFailureView(message: "The import didn't finish.", detail: 'video fetch failed: boom', onClose: () {})),
    );

    expect(find.text("The import didn't finish."), findsOneWidget);
    expect(find.text('video fetch failed: boom'), findsNothing);

    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.text('video fetch failed: boom'), findsOneWidget);

    await tester.tap(find.text('Details'));
    await tester.pump();
    expect(find.text('video fetch failed: boom'), findsNothing);
  });

  testWidgets('no Details toggle without a detail', (tester) async {
    await tester.pumpWidget(wrap(ImportFailureView(message: 'Nope.', onClose: () {})));
    expect(find.text('Details'), findsNothing);
  });

  testWidgets('needs-key failures link to a free key and to Settings', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      wrap(ImportFailureView(message: 'Add a key.', needsAiKey: true, onOpenSettings: () => opened++, onClose: () {})),
    );
    expect(find.text('Get a free key at aistudio.google.com'), findsOneWidget);
    await tester.tap(find.text('Settings'));
    expect(opened, 1);
  });

  testWidgets('other failures have no key actions', (tester) async {
    await tester.pumpWidget(wrap(ImportFailureView(message: 'Nope.', onOpenSettings: () {}, onClose: () {})));
    expect(find.text('Settings'), findsNothing);
    expect(find.textContaining('aistudio'), findsNothing);
  });
}
