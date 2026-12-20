import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sousbro/import/ingredients.dart';

/// Every case in ingredient_cases.json was produced by the original Python parser. The Dart port
/// must give exactly the same fields, which proves the two implementations behave the same.
void main() {
  final doc = jsonDecode(File('test/fixtures/ingredient_cases.json').readAsStringSync()) as Map<String, dynamic>;
  final cases = (doc['cases'] as List).cast<Map<String, dynamic>>();

  test('fixture has the exported cases', () => expect(cases.length, greaterThanOrEqualTo(62)));

  for (final c in cases) {
    test('parses "${c['raw']}"', () {
      final ing = parseIngredient(c['raw'] as String);
      expect(
        {
          'raw': ing.raw,
          'quantity': ing.quantity,
          'quantity_max': ing.quantityMax,
          'unit': ing.unit,
          'item': ing.item,
          'note': ing.note,
        },
        {
          'raw': c['raw'],
          'quantity': (c['quantity'] as num?)?.toDouble(),
          'quantity_max': (c['quantity_max'] as num?)?.toDouble(),
          'unit': c['unit'],
          'item': c['item'],
          'note': c['note'],
        },
      );
    });
  }

  test('normalizeFractions', () {
    expect(normalizeFractions('1½ cups'), '1 1/2 cups');
    expect(normalizeFractions('⅓ cup'), '1/3 cup');
    expect(normalizeFractions('3\u20444'), '3/4');
  });
}
