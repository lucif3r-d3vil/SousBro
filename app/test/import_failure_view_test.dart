import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/import_panel.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('server detail is hidden behind an expandable Details toggle', (tester) async {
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
}
