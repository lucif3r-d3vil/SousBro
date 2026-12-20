import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/app.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/theme/app_theme.dart';
import 'package:sousbro/theme/brand.dart';

ThemeData themeFor(AppThemeMode m) => switch (m) {
  AppThemeMode.light => BrandTheme.light,
  AppThemeMode.dark || AppThemeMode.system => BrandTheme.dark,
  AppThemeMode.amoled => BrandTheme.amoled,
};

/// A bit of everything the app draws: text styles, a card, buttons, a list tile, a banner.
class Sampler extends StatelessWidget {
  const Sampler({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Paneer tikka')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text('Ingredients', style: theme.textTheme.titleLarge),
          Text('200 g paneer, cubed', style: theme.textTheme.bodyLarge),
          Text('Source · spice.example', style: theme.textTheme.bodyMedium),
          const SizedBox(height: 12),
          Card(
            child: ListTile(title: const Text('Recipe card'), subtitle: const Text('Pasted · Saved'), onTap: () {}),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              FilledButton(onPressed: () {}, child: const Text('Save')),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: () {}, child: const Text('Retry')),
              TextButton(onPressed: () {}, child: const Text('Details')),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.all(12),
            color: theme.colorScheme.tertiaryContainer,
            child: Text('Check this import.', style: TextStyle(color: theme.colorScheme.onTertiaryContainer)),
          ),
          const Divider(),
          const Chip(label: Text('dinner')),
        ],
      ),
    );
  }
}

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
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  group('contrast (WCAG AA)', () {
    for (final m in [AppThemeMode.light, AppThemeMode.dark, AppThemeMode.amoled]) {
      test('${m.label}: text 4.5:1, accents 3:1', () {
        final t = themeFor(m);
        final c = t.colorScheme;
        final bg = t.scaffoldBackgroundColor;
        expect(contrastRatio(c.onSurface, bg), greaterThanOrEqualTo(4.5), reason: 'body text');
        expect(contrastRatio(c.onSurfaceVariant, bg), greaterThanOrEqualTo(4.5), reason: 'secondary text');
        expect(contrastRatio(c.onSurface, t.cardTheme.color!), greaterThanOrEqualTo(4.5), reason: 'text on cards');
        final buttonText = t.textButtonTheme.style!.foregroundColor!.resolve({})!;
        expect(contrastRatio(buttonText, bg), greaterThanOrEqualTo(4.5), reason: 'text buttons');
        expect(contrastRatio(c.primary, bg), greaterThanOrEqualTo(3), reason: 'Tomato accents and large text');
        expect(contrastRatio(c.onTertiaryContainer, c.tertiaryContainer), greaterThanOrEqualTo(4.5), reason: 'banners');
        expect(c.onPrimary, Brand.charcoal, reason: 'Charcoal text and icons on Tomato');
        expect(contrastRatio(c.onPrimary, c.primary), greaterThanOrEqualTo(4.5), reason: 'text on Tomato');
        expect(contrastRatio(c.onPrimaryContainer, c.primaryContainer), greaterThanOrEqualTo(4.5), reason: 'FAB');
        expect(contrastRatio(c.onError, c.error), greaterThanOrEqualTo(4.5), reason: 'badges');
      });
    }

    test('AMOLED: pure black surfaces, near-black outlined cards, Tomato accents', () {
      final t = BrandTheme.amoled;
      expect(t.scaffoldBackgroundColor, const Color(0xFF000000));
      expect(t.colorScheme.surface, const Color(0xFF000000));
      expect(t.appBarTheme.backgroundColor, const Color(0xFF000000));
      expect(t.cardTheme.color, const Color(0xFF0A0A0A));
      final side = (t.cardTheme.shape! as RoundedRectangleBorder).side;
      expect(side.style, BorderStyle.solid);
      // The outline (white 16% over black) is subtle but visible: cards stay distinguishable
      // without turning into heavy boxes.
      final outline = Color.alphaBlend(side.color, const Color(0xFF000000));
      expect(contrastRatio(outline, const Color(0xFF000000)), inInclusiveRange(1.4, 3));
      expect(t.colorScheme.primary, Brand.tomatoOnDark);
      expect(t.dialogTheme.backgroundColor, const Color(0xFF0A0A0A));
    });

    test('Dark keeps Charcoal (AMOLED is a separate choice)', () {
      expect(BrandTheme.dark.scaffoldBackgroundColor, Brand.charcoal);
      expect(AppThemeMode.system.darkTheme.scaffoldBackgroundColor, Brand.charcoal);
    });
  });

  for (final m in [AppThemeMode.light, AppThemeMode.dark, AppThemeMode.amoled]) {
    testWidgets('${m.label}: every Tomato-filled component has AA text/icons', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: themeFor(m),
          home: Builder(
            builder: (c) {
              ctx = c;
              return const SizedBox();
            },
          ),
        ),
      );
      void check(String what, ButtonStyle style) {
        final bg = style.backgroundColor!.resolve({})!;
        final fg = style.foregroundColor!.resolve({})!;
        expect(contrastRatio(fg, bg), greaterThanOrEqualTo(4.5), reason: what);
      }

      check('FilledButton', FilledButton(onPressed: () {}, child: const Text('Save')).defaultStyleOf(ctx));
      check(
        'FilledButton.icon',
        FilledButton.icon(onPressed: () {}, icon: const Icon(Icons.add), label: const Text('Add')).defaultStyleOf(ctx),
      );
      final c = Theme.of(ctx).colorScheme;
      // Step numbers on the recipe page, checkbox/radio marks: onPrimary on primary.
      expect(contrastRatio(c.onPrimary, c.primary), greaterThanOrEqualTo(4.5), reason: 'step avatar, checkmarks');
    });
  }

  group('choosing a theme', () {
    late List<MethodCall> calls;

    setUp(() {
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(themeChannel, (
        c,
      ) async {
        calls.add(c);
        return null;
      });
    });
    tearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        themeChannel,
        null,
      ),
    );

    Future<ProviderContainer> pumpApp(WidgetTester tester, Map<String, Object> prefs) async {
      SharedPreferences.setMockInitialValues(prefs);
      final container = ProviderContainer(
        overrides: [sharedPrefsProvider.overrideWithValue(await SharedPreferences.getInstance())],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: SousBroApp(
            routerConfig: GoRouter(
              routes: [GoRoute(path: '/', builder: (_, _) => const Sampler())],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      return container;
    }

    Color scaffoldColor(WidgetTester tester) => Theme.of(tester.element(find.byType(Sampler))).scaffoldBackgroundColor;

    SystemUiOverlayStyle navBar(WidgetTester tester) => tester
        .widget<AnnotatedRegion<SystemUiOverlayStyle>>(find.byType(AnnotatedRegion<SystemUiOverlayStyle>).first)
        .value;

    testWidgets('applies at once (no restart), is saved, and tells Android', (tester) async {
      final container = await pumpApp(tester, {});
      expect(scaffoldColor(tester), Brand.cream, reason: 'System, phone in light mode');

      await container.read(appThemeProvider.notifier).set(AppThemeMode.amoled);
      await tester.pumpAndSettle();
      expect(scaffoldColor(tester), const Color(0xFF000000));
      expect(navBar(tester).systemNavigationBarColor, const Color(0xFF000000));
      expect(navBar(tester).systemNavigationBarIconBrightness, Brightness.light);
      expect((await SharedPreferences.getInstance()).getString('app_theme'), 'amoled');
      expect(calls.single.arguments, {'mode': 'amoled'});

      await container.read(appThemeProvider.notifier).set(AppThemeMode.light);
      await tester.pumpAndSettle();
      expect(scaffoldColor(tester), Brand.cream);
      expect(navBar(tester).systemNavigationBarColor, Brand.cream);
      expect(navBar(tester).systemNavigationBarIconBrightness, Brightness.dark);
    });

    testWidgets('a saved choice is used at start', (tester) async {
      await pumpApp(tester, {'app_theme': 'dark'});
      expect(scaffoldColor(tester), Brand.charcoal);
    });

    testWidgets('System follows the phone: dark mode gives Dark, not AMOLED', (tester) async {
      tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
      await pumpApp(tester, {});
      expect(scaffoldColor(tester), Brand.charcoal);
      expect(navBar(tester).systemNavigationBarColor, Brand.charcoal);
    });

    test('unknown saved values fall back to System', () {
      expect(AppThemeMode.fromName('neon'), AppThemeMode.system);
      expect(AppThemeMode.fromName(null), AppThemeMode.system);
    });
  });

  group('goldens', () {
    for (final m in [AppThemeMode.light, AppThemeMode.dark, AppThemeMode.amoled]) {
      testWidgets(m.label, (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 640));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(debugShowCheckedModeBanner: false, theme: themeFor(m), home: const Sampler()),
        );
        await expectLater(find.byType(Sampler), matchesGoldenFile('goldens/theme_${m.name}.png'));
      });
    }
  });
}
