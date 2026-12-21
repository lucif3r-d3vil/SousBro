import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/import/background_import.dart';
import 'package:sousbro/import/import_inbox.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/theme/brand.dart';
import 'package:sousbro/ui/recipes_list_screen.dart';

Future<void> _loadFonts() async {
  for (final (family, files) in [
    ('Inter', ['Inter-Regular', 'Inter-Medium', 'Inter-SemiBold']),
    ('BricolageGrotesque', ['BricolageGrotesque-Bold', 'BricolageGrotesque-ExtraBold']),
  ]) {
    final loader = FontLoader(family);
    for (final f in files) {
      loader.addFont(Future.value(ByteData.sublistView(File('assets/fonts/$f.ttf').readAsBytesSync())));
    }
    await loader.load();
  }
}

void main() {
  setUpAll(_loadFonts);

  // 320dp: the smallest phone width Android supports. 411dp: a typical phone.
  for (final width in [320.0, 411.0]) {
    for (final (name, theme) in [('light', BrandTheme.light), ('dark', BrandTheme.dark)]) {
      testWidgets('header at ${width.toInt()}dp ($name): bigger lockup, aligned, no overflow', (tester) async {
        await tester.binding.setSurfaceSize(Size(width, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        SharedPreferences.setMockInitialValues({}); // Discover on (the default): its icon is in the header
        final prefs = await SharedPreferences.getInstance();
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              sharedPrefsProvider.overrideWithValue(prefs),
              recipesProvider.overrideWith((ref, q) => Stream.value(const <RecipeSummary>[])),
              backgroundImportProvider.overrideWithValue(BackgroundImport()),
              importInboxProvider.overrideWithValue(ImportInbox(Directory('/nonexistent-sousbro-test'))),
            ],
            child: MaterialApp(debugShowCheckedModeBanner: false, theme: theme, home: const RecipesListScreen()),
          ),
        );
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200))); // SVG decode
        await tester.pump();
        expect(tester.takeException(), isNull, reason: 'no overflow');

        final lockup = tester.getRect(find.byType(HomeLockup));
        final svg = tester.getRect(find.descendant(of: find.byType(AppBar), matching: find.byType(SvgPicture)));
        // The icon is homeLockupIcon tall in both themes; the wordmark scales with it.
        final iconUnits = name == 'light' ? 72 : 72 + 2 * 24; // the dark asset has a 24-unit plate
        expect(svg.height * 72 / iconUnits, closeTo(homeLockupIcon, 0.01));
        expect(lockup.width, lessThan(180));
        final settings = tester.getRect(find.byTooltip('Settings'));
        expect(lockup.center.dy, closeTo(settings.center.dy, 0.5), reason: 'aligned with the settings icon');
        expect(lockup.right, lessThan(tester.getRect(find.byTooltip('Imports')).left), reason: 'room for actions');

        await expectLater(find.byType(AppBar), matchesGoldenFile('goldens/home_header_${width.toInt()}_$name.png'));
        await tester.pumpWidget(const SizedBox()); // stops the Imports badge's refresh timer
      });
    }
  }
}
