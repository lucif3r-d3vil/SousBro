import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sousbro/data/recipe.dart';
import 'package:sousbro/providers.dart';
import 'package:sousbro/theme/accent.dart';
import 'package:sousbro/theme/brand.dart';
import 'package:sousbro/ui/recipe_detail_screen.dart';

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

final _t = DateTime.utc(2026, 12, 1);

/// No photo (placeholder art), an intro, the inferred veg mark and every chip. Synthetic.
final _recipe = Recipe(
  id: 'golden',
  title: 'Paneer butter masala',
  servings: 4,
  totalMin: 40,
  cuisine: 'North Indian',
  ingredientGroups: const [
    IngredientGroup(
      items: [
        Ingredient(raw: '200 g paneer', quantity: 200, unit: 'g', item: 'paneer'),
        Ingredient(raw: '2 tbsp butter', quantity: 2, unit: 'tbsp', item: 'butter'),
        Ingredient(raw: '1 onion', quantity: 1, item: 'onion'),
        Ingredient(raw: '1 tsp garam masala', quantity: 1, unit: 'tsp', item: 'garam masala'),
      ],
    ),
  ],
  steps: const [RecipeStep(text: 'Simmer the gravy, then add the paneer.')],
  sourceUrl: 'https://kitchen.example/paneer',
  sourceAuthor: '@cook.example',
  intro: RecipeIntro(
    text: 'A rich, mildly spiced curry with soft paneer in a buttery tomato gravy.',
    tips: const ['Add the paneer at the end so it stays soft.'],
    promptVersion: 'intro-v1',
    createdAt: _t,
  ),
  createdAt: _t,
  updatedAt: _t,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(_loadFonts);

  final cases = [
    (Accent.tomato, 'light'),
    (Accent.tomato, 'dark'),
    (Accent.tomato, 'amoled'),
    for (final a in Accent.values.where((a) => a != Accent.tomato && a != Accent.wallpaper)) ...[
      (a, 'light'),
      (a, 'amoled'),
    ],
  ];

  for (final (accent, theme) in cases) {
    testWidgets('recipe page: ${accent.name} × $theme', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final data = switch (theme) {
        'light' => BrandTheme.build(Brightness.light, accent: accent),
        'dark' => BrandTheme.build(Brightness.dark, accent: accent),
        _ => BrandTheme.build(Brightness.dark, amoled: true, accent: accent),
      };
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sharedPrefsProvider.overrideWithValue(prefs),
            recipeProvider.overrideWith((ref, id) async => _recipe),
            translationsProvider.overrideWith((ref, id) => Stream.value(const [])),
            emojiOverridesProvider.overrideWith((ref) => Stream.value(const {})),
          ],
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: data,
            home: const RecipeDetailScreen(recipeId: 'golden'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('About this dish'), findsOneWidget);
      expect(find.text('Vegetarian'), findsOneWidget);
      await expectLater(find.byType(RecipeDetailScreen), matchesGoldenFile('goldens/recipe_${accent.name}_$theme.png'));
    });
  }
}
