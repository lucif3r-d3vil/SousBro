import 'package:drift/drift.dart' show Value, driftRuntimeOptions;

import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/cookbooks/smart.dart';
import 'package:sousbro/cookbooks/sort_filter.dart';
import 'package:sousbro/data/db/database.dart';
import 'package:sousbro/data/diet_mark.dart';
import 'package:sousbro/data/image_store.dart';
import 'package:sousbro/data/recipe.dart';

DateTime _t(String s) => DateTime.parse(s).toUtc();

Recipe _recipe(
  String id, {
  String title = 'Dal',
  String created = '2026-03-01T10:00:00Z',
  String? image,
  String? url,
}) => Recipe(
  id: id,
  title: title,
  ingredientGroups: const [
    IngredientGroup(
      items: [Ingredient(raw: '1 cup toor dal', quantity: 1, unit: 'cup', item: 'toor dal')],
    ),
  ],
  sourceUrl: 'https://blog.example/$id',
  imageUrl: url,
  imagePath: image,
  createdAt: _t(created),
  updatedAt: _t(created),
);

RecipeSummary _s(
  String id, {
  String title = 'X',
  int? min,
  String? cuisine,
  String? platform,
  String? url,
  String? method,
  String? mark,
  List<String> items = const ['rice'],
  bool fav = false,
  DateTime? created,
  DateTime? added,
}) => RecipeSummary(
  id: id,
  title: title,
  totalMin: min,
  cuisine: cuisine,
  sourcePlatform: platform,
  sourceUrl: url,
  extractionMethod: method,
  dietMark: mark,
  ingredientNames: items,
  favourite: fav,
  createdAt: created ?? DateTime.utc(2026, 1, 1),
  addedAt: added,
);

void main() {
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);

  group('membership (DB)', () {
    late AppDatabase db;
    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      await db.saveRecipe(_recipe('r1', title: 'Dal'));
      await db.saveRecipe(_recipe('r2', title: 'Poha', url: 'https://img.example/poha.jpg'));
      await db.saveRecipe(_recipe('r3', title: 'Upma', image: 'upma.jpg'));
    });
    tearDown(() => db.close());

    test('a recipe can be in several cookbooks; counts and the automatic cover follow', () async {
      await db.createCookbook(id: 'a', name: 'Breakfast', emoji: '🍳');
      await db.createCookbook(id: 'b', name: 'Weeknights');
      await db.setRecipeCookbooks('r2', {'a', 'b'}, now: _t('2026-04-01T00:00:00Z'));
      await db.setRecipeCookbooks('r3', {'a'}, now: _t('2026-04-02T00:00:00Z'));
      await db.setRecipeCookbooks('r1', {'a'}, now: _t('2026-03-31T00:00:00Z')); // no image

      expect(await db.cookbookIdsFor('r2'), {'a', 'b'});
      final books = await db.watchCookbooks().first;
      expect([for (final b in books) (b.name, b.position, b.count)], [('Breakfast', 0, 3), ('Weeknights', 1, 1)]);
      // First added recipe with a picture: r1 has none, so r2's image.
      expect(books.first.cover, (path: null, url: 'https://img.example/poha.jpg'));

      await db.updateCookbook('a', coverPath: const Value('cover-x.jpg'));
      expect((await db.watchCookbooks().first).first.cover, (path: 'cover-x.jpg', url: null));

      // In a cookbook, each recipe has its added time.
      final inA = await db.watchRecipes(cookbookId: 'a').first;
      expect(
        {for (final r in inA) r.id: r.addedAt},
        {'r1': _t('2026-03-31T00:00:00Z'), 'r2': _t('2026-04-01T00:00:00Z'), 'r3': _t('2026-04-02T00:00:00Z')},
      );
      expect((await db.watchRecipes(query: 'upma', cookbookId: 'a').first).map((r) => r.id), ['r3']);
      expect((await db.watchRecipes(query: 'upma', cookbookId: 'b').first), isEmpty);
    });

    test('setRecipeCookbooks replaces, keeps the original added time; add and remove in bulk', () async {
      await db.createCookbook(id: 'a', name: 'A');
      await db.createCookbook(id: 'b', name: 'B');
      await db.setRecipeCookbooks('r1', {'a'}, now: _t('2026-04-01T00:00:00Z'));
      await db.setRecipeCookbooks('r1', {'a', 'b'}, now: _t('2026-05-01T00:00:00Z'));
      final inA = await db.watchRecipes(cookbookId: 'a').first;
      expect(inA.single.addedAt, _t('2026-04-01T00:00:00Z'));
      await db.setRecipeCookbooks('r1', {'b'});
      expect(await db.cookbookIdsFor('r1'), {'b'});
      await db.setRecipeCookbooks('r1', {});
      expect(await db.cookbookIdsFor('r1'), isEmpty);

      await db.addToCookbooks(['r1', 'r2', 'r3'], ['a', 'b']);
      await db.addToCookbooks(['r1'], ['a']); // already there: no error, no duplicate
      expect((await db.watchCookbooks().first).map((b) => b.count), [3, 3]);
      await db.removeFromCookbook('a', ['r1', 'r2']);
      expect((await db.watchRecipes(cookbookId: 'a').first).map((r) => r.id), ['r3']);
      expect(await db.getRecipe('r1'), isNotNull, reason: 'removing never deletes the recipe');
    });

    test('deleting a cookbook keeps its recipes; Undo brings it back whole', () async {
      await db.createCookbook(id: 'a', name: 'A', emoji: '🍲');
      await db.addToCookbooks(['r1', 'r2'], ['a']);
      final gone = (await db.deleteCookbook('a'))!;
      expect(await db.watchCookbooks().first, isEmpty);
      expect(await db.watchRecipes().first, hasLength(3));
      expect(await db.cookbookIdsFor('r1'), isEmpty);

      await db.restoreCookbook(gone.$1, gone.$2);
      final book = (await db.watchCookbooks().first).single;
      expect((book.name, book.emoji, book.count), ('A', '🍲', 2));
    });

    test('a soft-deleted recipe is hidden from counts; a purged one leaves its cookbooks', () async {
      await db.createCookbook(id: 'a', name: 'A');
      await db.addToCookbooks(['r1', 'r2'], ['a']);
      await db.setDeleted('r1', _t('2026-01-01T00:00:00Z'));
      expect((await db.watchCookbooks().first).single.count, 1);
      expect((await db.watchRecipes(cookbookId: 'a').first).map((r) => r.id), ['r2']);
      await db.setDeleted('r1', null); // Undo
      expect((await db.watchCookbooks().first).single.count, 2);
      await db.setDeleted('r1', _t('2026-01-01T00:00:00Z'));
      await db.purgeDeleted(_t('2026-02-01T00:00:00Z'));
      expect(await db.select(db.cookbookRecipes).get(), hasLength(1));
    });

    test('picked covers nobody uses are deleted on app start; recipe photos are not', () async {
      final images = ImageStore(Directory.systemTemp.createTempSync('sousbro_covers'));
      final src = File('${images.dir.path}/../pick.jpg')..writeAsBytesSync([1, 2, 3]);
      final used = await images.add(src.path, prefix: 'cover-');
      final unused = await images.add(src.path, prefix: 'cover-');
      final photo = await images.add(src.path);
      expect(used, startsWith('cover-'));
      await db.createCookbook(id: 'a', name: 'A');
      await db.updateCookbook('a', coverPath: Value(used));
      await purgeTombstones(db, images);
      expect(images.file(used).existsSync(), isTrue);
      expect(images.file(unused).existsSync(), isFalse);
      expect(images.file(photo).existsSync(), isTrue);
    });

    test('reorder and rename', () async {
      await db.createCookbook(id: 'a', name: 'A');
      await db.createCookbook(id: 'b', name: 'B');
      await db.createCookbook(id: 'c', name: 'C');
      await db.reorderCookbooks(['c', 'a', 'b']);
      await db.updateCookbook('a', name: 'Alpha', emoji: const Value('⭐'));
      final books = await db.watchCookbooks().first;
      expect([for (final b in books) '${b.emoji ?? ''}${b.name}'], ['C', '⭐Alpha', 'B']);
    });

    test('favourite is stored, survives an edit save and shows in the summary', () async {
      await db.setFavourite('r1', true);
      final r = (await db.getRecipe('r1'))!;
      expect(r.favourite, isTrue);
      await db.saveRecipe(r.copyWith(title: 'Dal fry'));
      expect((await db.getRecipe('r1'))!.favourite, isTrue);
      final s = (await db.watchRecipes().first).firstWhere((s) => s.id == 'r1');
      expect(s.favourite, isTrue);
    });
  });

  group('smart cookbooks', () {
    final now = DateTime.utc(2026, 6, 30);

    test('each rule', () {
      bool m(SmartCookbook c, RecipeSummary r) => c.matches(r, now: now);
      expect(m(SmartCookbook.favourites, _s('a', fav: true)), isTrue);
      expect(m(SmartCookbook.favourites, _s('a')), isFalse);
      expect(m(SmartCookbook.recent, _s('a', created: DateTime.utc(2026, 6, 1))), isTrue);
      expect(m(SmartCookbook.recent, _s('a', created: DateTime.utc(2026, 5, 30))), isFalse);
      expect(m(SmartCookbook.quick, _s('a', min: 30)), isTrue);
      expect(m(SmartCookbook.quick, _s('a', min: 31)), isFalse);
      expect(m(SmartCookbook.quick, _s('a')), isFalse, reason: 'unknown time is not quick');
      expect(m(SmartCookbook.veg, _s('a', items: ['paneer', 'peas'])), isTrue);
      expect(m(SmartCookbook.veg, _s('a', items: ['egg', 'onion'])), isFalse, reason: 'eggs are non-veg (FSSAI)');
      expect(
        m(SmartCookbook.veg, _s('a', items: ['chicken'], mark: 'veg')),
        isTrue,
        reason: "the user's mark wins",
      );
      expect(m(SmartCookbook.aiCreated, _s('a', method: 'ai_generated')), isTrue);
      expect(
        m(SmartCookbook.instagram, _s('a', platform: 'instagram', url: 'https://www.instagram.com/reel/x')),
        isTrue,
      );
      expect(m(SmartCookbook.youtube, _s('a', url: 'https://youtu.be/abc')), isTrue);
      expect(m(SmartCookbook.youtube, _s('a', platform: 'blog.example', url: 'https://blog.example/x')), isFalse);
    });

    test('ids round-trip; sources are classified', () {
      for (final s in SmartCookbook.values) {
        expect(SmartCookbook.fromId(s.id), s);
      }
      expect(SmartCookbook.fromId('some-uuid'), isNull);
      expect(sourceOf(_s('a', url: 'https://blog.example/x')), RecipeSource.website);
      expect(sourceOf(_s('a', platform: 'tiktok', url: 'https://www.tiktok.com/@x/video/1')), RecipeSource.tiktok);
      expect(sourceOf(_s('a')), RecipeSource.manual);
      expect(sourceOf(_s('a', method: 'ai_generated', url: 'https://youtube.com/x')), RecipeSource.aiCreated);
    });
  });

  group('sorting and filtering', () {
    final list = [
      _s(
        'a',
        title: 'banana bread',
        min: 60,
        cuisine: 'American',
        url: 'https://blog.example/a',
        created: DateTime.utc(2026, 1, 3),
      ),
      _s(
        'b',
        title: 'Aloo paratha',
        min: 25,
        cuisine: 'Indian',
        platform: 'youtube',
        url: 'https://youtube.com/w',
        created: DateTime.utc(2026, 1, 1),
      ),
      _s(
        'c',
        title: 'Chicken curry',
        items: ['chicken'],
        cuisine: 'indian',
        created: DateTime.utc(2026, 1, 2),
        url: 'https://instagram.com/p/1',
        platform: 'instagram',
      ),
      _s('d', title: 'Dosa', min: 15, created: DateTime.utc(2026, 1, 4)),
    ];
    List<String> ids(List<RecipeSummary> l) => [for (final r in l) r.id];

    test('sorts: recent, A–Z, time and kcal with missing values last', () {
      expect(ids(sortAndFilter(list)), ['d', 'a', 'c', 'b']);
      expect(ids(sortAndFilter(list, sort: RecipeSort.az)), ['b', 'a', 'c', 'd']);
      expect(ids(sortAndFilter(list, sort: RecipeSort.time)), ['d', 'b', 'a', 'c']);
      final kcal = {'a': 300.0, 'b': 120.0, 'd': 300.0};
      expect(ids(sortAndFilter(list, sort: RecipeSort.kcal, kcalOf: (id) => kcal[id])), ['b', 'a', 'd', 'c']);
    });

    test('in a cookbook, recent means recently added to it', () {
      final inBook = [
        _s('x', created: DateTime.utc(2026, 1, 9), added: DateTime.utc(2026, 2, 1)),
        _s('y', created: DateTime.utc(2026, 1, 1), added: DateTime.utc(2026, 3, 1)),
      ];
      expect(ids(sortAndFilter(inBook)), ['y', 'x']);
    });

    test('filters: diet, time, cuisine (any case) and source, combined', () {
      expect(ids(sortAndFilter(list, filter: const RecipeFilter(diet: DietMark.nonVeg))), ['c']);
      expect(ids(sortAndFilter(list, filter: const RecipeFilter(time: TimeLimit.min30))), ['d', 'b']);
      expect(ids(sortAndFilter(list, filter: const RecipeFilter(cuisine: 'INDIAN'))), ['c', 'b']);
      expect(ids(sortAndFilter(list, filter: const RecipeFilter(source: RecipeSource.youtube))), ['b']);
      expect(
        ids(
          sortAndFilter(
            list,
            filter: const RecipeFilter(cuisine: 'Indian', diet: DietMark.veg),
          ),
        ),
        ['b'],
      );
      expect(const RecipeFilter().isEmpty, isTrue);
      expect(const RecipeFilter(time: TimeLimit.min15).copyWith(time: null).isEmpty, isTrue);
    });

    test('chips offer only what the recipes have', () {
      expect(cuisinesIn(list), ['American', 'Indian']);
      expect(sourcesIn(list), [
        RecipeSource.website,
        RecipeSource.instagram,
        RecipeSource.youtube,
        RecipeSource.manual,
      ]);
    });
  });
}
