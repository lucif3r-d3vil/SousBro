from __future__ import annotations

import pytest

from sousbro.postprocess.ingredients import parse_ingredient

# raw, quantity, quantity_max, unit, item, note
CASES: list[tuple[str, float | None, float | None, str | None, str, str | None]] = [
    ("1 1/2 cups all-purpose flour", 1.5, None, "cup", "all-purpose flour", None),
    ("1½ tsp salt", 1.5, None, "tsp", "salt", None),
    ("½ cup milk", 0.5, None, "cup", "milk", None),
    ("3/4 cup sugar", 0.75, None, "cup", "sugar", None),
    ("1.5 kg mutton", 1.5, None, "kg", "mutton", None),
    ("2-3 cloves garlic, minced", 2, 3, "clove", "garlic", "minced"),
    ("2\u20133 green chillies, slit", 2, 3, None, "green chillies", "slit"),
    ("2 to 3 cups water", 2, 3, "cup", "water", None),
    ("200g paneer, cubed", 200, None, "g", "paneer", "cubed"),
    ("500 ml water", 500, None, "ml", "water", None),
    ("1 lb chicken thighs", 1, None, "lb", "chicken thighs", None),
    ("8 oz cream cheese, softened", 8, None, "oz", "cream cheese", "softened"),
    ("2 tbsp. butter, melted", 2, None, "tbsp", "butter", "melted"),
    ("2 T olive oil", 2, None, "tbsp", "olive oil", None),
    ("1 t vanilla extract", 1, None, "tsp", "vanilla extract", None),
    ("1/2 teaspoon turmeric powder", 0.5, None, "tsp", "turmeric powder", None),
    ("1 (14 oz) can diced tomatoes, drained", 1, None, "can", "diced tomatoes", "14 oz; drained"),
    ("1 katori toor dal (soaked)", 1, None, "katori", "toor dal", "soaked"),
    ("2 katoris rice", 2, None, "katori", "rice", None),
    ("1 no. Green chilli", 1, None, None, "Green chilli", None),
    ("2 nos onions, chopped", 2, None, None, "onions", "chopped"),
    ("3 Nos. tomatoes", 3, None, None, "tomatoes", None),
    ("4 pcs eggs", 4, None, None, "eggs", None),
    ("1 pc. bay leaf", 1, None, None, "bay leaf", None),
    ("2 pieces chicken", 2, None, "piece", "chicken", None),
    ("1 inch ginger, grated", 1, None, "inch", "ginger", "grated"),
    ("a pinch of hing", 1, None, "pinch", "hing", None),
    ("pinch of salt", None, None, "pinch", "salt", None),
    ("Salt to taste", None, None, None, "Salt", "to taste"),
    ("salt and pepper, to taste", None, None, None, "salt and pepper", "to taste"),
    ("Coriander leaves for garnish", None, None, None, "Coriander leaves", "for garnish"),
    (
        "1/2 tsp red chilli powder (or as per taste)",
        0.5,
        None,
        "tsp",
        "red chilli powder",
        "as per taste",
    ),
    ("one onion, finely chopped", 1, None, None, "onion", "finely chopped"),
    ("3 tomatoes", 3, None, None, "tomatoes", None),
    ("2 large eggs", 2, None, None, "eggs", "large"),
    ("1 small garlic clove", 1, None, "clove", "garlic", "small"),
    ("1 medium onion, finely chopped", 1, None, None, "onion", "medium; finely chopped"),
    ("2 celery stalks, diced", 2, None, "stalk", "celery", "diced"),
    ("a large onion", 1, None, None, "onion", "large"),
    ("1 large can chickpeas", 1, None, "can", "chickpeas", "large"),
    ("1 heaped tsp garam masala", 1, None, "tsp", "garam masala", "heaped"),
    (
        "Dash ground paprika, sumac, or Za'atar for serving",
        None,
        None,
        "dash",
        "ground paprika, sumac, or Za'atar",
        "for serving",
    ),
    ("salt, pepper and cumin", None, None, None, "salt, pepper and cumin", None),
    (
        "1 tsp cumin, coriander, and fennel seeds",
        1,
        None,
        "tsp",
        "cumin, coriander, and fennel seeds",
        None,
    ),
    ("2 cloves garlic, peeled, and minced", 2, None, "clove", "garlic", "peeled, and minced"),
    ("1 onion, peeled and chopped", 1, None, None, "onion", "peeled and chopped"),
    ("1 chicken, skin and bones removed", 1, None, None, "chicken", "skin and bones removed"),
    (
        "1 tsp salt, smoked paprika and cumin",
        1,
        None,
        "tsp",
        "salt, smoked paprika and cumin",
        None,
    ),
    (
        "1 tsp dried oregano, basil and thyme",
        1,
        None,
        "tsp",
        "dried oregano, basil and thyme",
        None,
    ),
    ("1 tsp salt, dried oregano and thyme", 1, None, "tsp", "salt, dried oregano and thyme", None),
    ("1 onion, finely chopped", 1, None, None, "onion", "finely chopped"),
    ("1 sprig curry leaves", 1, None, "sprig", "curry leaves", None),
    ("2 cups rice (washed, soaked 30 min)", 2, None, "cup", "rice", "washed, soaked 30 min"),
    ("- 1 cup yogurt", 1, None, "cup", "yogurt", None),
    ("Juice of 1 lemon", None, None, None, "Juice of 1 lemon", None),
    ("a few curry leaves", None, None, None, "a few curry leaves", None),
    ("1 lemon", 1, None, None, "lemon", None),
]


@pytest.mark.parametrize(("raw", "qty", "qty_max", "unit", "item", "note"), CASES)
def test_parse_ingredient(
    raw: str,
    qty: float | None,
    qty_max: float | None,
    unit: str | None,
    item: str,
    note: str | None,
) -> None:
    ing = parse_ingredient(raw)
    assert ing.raw == raw
    assert (ing.quantity, ing.quantity_max, ing.unit, ing.item, ing.note) == (
        qty,
        qty_max,
        unit,
        item,
        note,
    )


@pytest.mark.parametrize("raw", ["2", "1 cup", "(optional)", "½"])
def test_unparseable_lines_keep_raw_and_empty_fields(raw: str) -> None:
    ing = parse_ingredient(raw)
    assert ing.raw == raw
    assert ing.item == raw
    assert ing.quantity is None and ing.quantity_max is None
    assert ing.unit is None and ing.note is None


def test_descending_range_drops_max() -> None:
    ing = parse_ingredient("3-2 cups flour")
    assert ing.quantity == 3 and ing.quantity_max is None
