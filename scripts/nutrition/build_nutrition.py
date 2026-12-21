#!/usr/bin/env python3
"""Builds app/assets/nutrition/foods.json from USDA FoodData Central.

Reproducible: the three official CSV downloads are pinned by file name and SHA-256, fetched
from fdc.nal.usda.gov into ~/.cache/sousbro-fdc (never into the repo) and read straight from
the zips. The foods are the curated list in foods.txt (next to this script). The output is
sorted and rounded the same way every run, so the same inputs give a byte-identical asset.

This host is for this developer script only. The app never contacts USDA.

Usage: python3 scripts/nutrition/build_nutrition.py [--out PATH] [--cache DIR]
Standard library only.
"""

import argparse
import csv
import hashlib
import io
import json
import os
import re
import sys
import urllib.request
import zipfile
from fractions import Fraction

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(os.path.dirname(HERE))
BASE_URL = 'https://fdc.nal.usda.gov/fdc-datasets/'

# tag -> (zip name, sha256, data_type in food.csv, release label)
DATASETS = {
    'fd': ('FoodData_Central_foundation_food_csv_2026-04-30.zip',
           '70457ee9d9342f43bda2010318c85f04210c689fdeb9cd2da4c513b0e8dbc655',
           'foundation_food', 'Foundation Foods 2026-04-30'),
    'sr': ('FoodData_Central_sr_legacy_food_csv_2018-04.zip',
           'b80817294b8850530aaedf2e515c02593b1824f763a0ff356e5c2081643e6fd0',
           'sr_legacy_food', 'SR Legacy 2018-04'),
    'fn': ('FoodData_Central_survey_food_csv_2024-10-31.zip',
           '5ccc25ec2777a8982fbb61378a42f415316173eb11e48c9a8ba4cb19f5a4f29c',
           'survey_fndds_food', 'FNDDS 2021-2023 (2024-10-31)'),
}

# Nutrient ids: energy (kcal), then Atwater specific / general for foods without 1008.
KCAL = ('1008', '2048', '2047')
PROTEIN = ('1003',)
CARBS = ('1005', '1050')
FAT = ('1004',)
FIBRE = ('1079',)
WANTED = set(KCAL + PROTEIN + CARBS + FAT + FIBRE)

ML = {'cup': 236.588, 'tbsp': 14.7868, 'tablespoon': 14.7868, 'tsp': 4.92892, 'teaspoon': 4.92892,
      'fl oz': 29.5735, 'ml': 1.0, 'milliliter': 1.0, 'liter': 1000.0}
VOLUME_ORDER = ('cup', 'tbsp', 'tablespoon', 'tsp', 'teaspoon', 'fl oz', 'ml', 'milliliter', 'liter')
# Piece words found in USDA portion text, in the order they are looked for.
PIECE_WORDS = ('extra large', 'large', 'medium', 'small', 'clove', 'slice', 'leaf', 'sprig', 'stalk',
               'stick', 'pod', 'head', 'bunch', 'can', 'whole', 'each', 'fruit', 'piece', 'pepper')
PIECE_ALIAS = {'extra large': 'large', 'whole': 'piece', 'each': 'piece', 'fruit': 'piece',
               'pepper': 'piece'}


def fetch(tag, cache):
    name, sha, _, _ = DATASETS[tag]
    path = os.path.join(cache, name)
    if not os.path.exists(path):
        os.makedirs(cache, exist_ok=True)
        print(f'downloading {name} ...', file=sys.stderr)
        tmp = path + '.part'
        with urllib.request.urlopen(BASE_URL + name, timeout=120) as r, open(tmp, 'wb') as f:
            while chunk := r.read(1 << 20):
                f.write(chunk)
        os.replace(tmp, path)
    h = hashlib.sha256()
    with open(path, 'rb') as f:
        while chunk := f.read(1 << 20):
            h.update(chunk)
    if h.hexdigest() != sha:
        sys.exit(f'{name}: SHA-256 mismatch (got {h.hexdigest()}). Delete it and run again.')
    return zipfile.ZipFile(path)


def rows(zf, table):
    member = next(n for n in zf.namelist() if n.endswith('/' + table))
    with zf.open(member) as raw:
        yield from csv.DictReader(io.TextIOWrapper(raw, encoding='utf-8', newline=''))


def read_foods_txt(path):
    foods = []
    for n, line in enumerate(open(path, encoding='utf-8'), 1):
        line = line.rstrip('\n')
        if not line.strip() or line.startswith('#'):
            continue
        parts = line.split('|') + ['', '']
        name, src, desc, syn, over = (p.strip() for p in parts[:5])
        proxy = src.startswith('~')
        tag, fdc = src.lstrip('~').split(':')
        overrides = {}
        for o in filter(None, (x.strip() for x in over.split(','))):
            k, v = (x.strip() for x in o.split('=', 1))
            overrides[k] = v if k in ('label', 'removed') else float(v)
        foods.append({'name': name, 'tag': tag, 'fdc': fdc, 'desc': desc, 'proxy': proxy,
                      'syn': [s.strip() for s in syn.split(',') if s.strip()], 'over': overrides,
                      'line': n})
    names = [f['name'] for f in foods]
    dupes = {x for x in names if names.count(x) > 1}
    if dupes:
        sys.exit(f'duplicate names in foods.txt: {sorted(dupes)}')
    return foods


def parse_amount(text):
    m = re.match(r'\s*(\d+\s+\d+/\d+|\d+/\d+|\d+(?:\.\d+)?)\s*(.*)', text)
    if not m:
        return None, text
    num = m.group(1).split()
    value = sum(Fraction(x) for x in num)
    return float(value), m.group(2)


def portion_text(tag, r, units):
    """(amount, text) of a food_portion row, text lowercase."""
    if tag == 'fn':
        amount, rest = parse_amount(r['portion_description'])
        return amount, rest.lower()
    amount = float(r['amount']) if r['amount'] else 1.0
    unit = units.get(r['measure_unit_id'], '')
    text = r['modifier'] if unit in ('', 'undetermined') else f"{unit} {r['modifier']}"
    return amount, text.strip().lower()


def classify(foods_portions):
    """[(amount, text, grams)] -> (g per ml or None, {piece: grams})."""
    density, dens_rank, pieces = None, 99, {}
    for amount, text, grams in foods_portions:
        if not amount or grams <= 0:
            continue
        per_one = grams / amount
        for i, unit in enumerate(VOLUME_ORDER):
            if re.match(rf'{re.escape(unit)}s?\b', text):
                if i < dens_rank:
                    density, dens_rank = per_one / ML[unit], i
                break
        else:
            hits = [(m.start(), -len(w), w) for w in PIECE_WORDS
                    if (m := re.search(rf'\b{w}\b', text))]
            if hits:
                word = min(hits)[2]  # the earliest word: "slice, large" is a slice
                pieces.setdefault(PIECE_ALIAS.get(word, word), per_one)
    return density, pieces


def first(nutrients, ids):
    for i in ids:
        if i in nutrients:
            return nutrients[i]
    return None


def build(cache):
    foods = read_foods_txt(os.path.join(HERE, 'foods.txt'))
    need = {tag: {f['fdc'] for f in foods if f['tag'] == tag} for tag in DATASETS}
    data = {}  # (tag, fdc) -> {'desc', 'nut', 'portions'}
    for tag, ids in need.items():
        if not ids:
            continue
        zf = fetch(tag, cache)
        dtype = DATASETS[tag][2]
        for r in rows(zf, 'food.csv'):
            if r['fdc_id'] in ids and r['data_type'] == dtype:
                data[(tag, r['fdc_id'])] = {'desc': r['description'], 'nut': {}, 'portions': []}
        # FNDDS files put the legacy nutrient number (208, 203 ...) in nutrient_id.
        by_nbr = {r['nutrient_nbr']: r['id'] for r in rows(zf, 'nutrient.csv')} if tag == 'fn' else {}
        for r in rows(zf, 'food_nutrient.csv'):
            d = data.get((tag, r['fdc_id']))
            nid = by_nbr.get(r['nutrient_id'], r['nutrient_id'])
            if d is not None and nid in WANTED and r['amount'] != '':
                d['nut'][nid] = float(r['amount'])
        units = {r['id']: r['name'] for r in rows(zf, 'measure_unit.csv')}
        for r in rows(zf, 'food_portion.csv'):
            d = data.get((tag, r['fdc_id']))
            if d is not None and r['gram_weight']:
                amount, text = portion_text(tag, r, units)
                d['portions'].append((int(r['seq_num'] or 0), amount, text, float(r['gram_weight'])))

    out, errors = [], []
    for f in foods:
        d = data.get((f['tag'], f['fdc']))
        if d is None:
            errors.append(f"line {f['line']}: {f['tag']}:{f['fdc']} not found")
            continue
        if d['desc'] != f['desc']:
            errors.append(f"line {f['line']}: description is {d['desc']!r}")
            continue
        n = d['nut']
        values = [first(n, KCAL), first(n, PROTEIN), first(n, CARBS), first(n, FAT), first(n, FIBRE)]
        if values[4] is None and values[2] is not None and values[2] < 1:
            values[4] = 0.0  # no carbohydrate, so no fibre (oils, meat, water)
        # Fibre is not measured for a few foods: stored as null, which the app sums as 0.
        if any(v is None for v in values[:4]):
            errors.append(f"line {f['line']} {f['name']}: missing nutrients {values}")
            continue
        portions = [(a, t, g) for _, a, t, g in sorted(d['portions'], key=lambda p: p[0])]
        density, pieces = classify(portions)
        over = dict(f['over'])
        label = over.pop('label', None)
        removed = over.pop('removed', None)
        if removed not in (None, 'always', 'whole'):
            errors.append(f"line {f['line']}: removed must be always or whole")
        density = over.pop('ml', density)
        pieces.update(over)
        food = {
            'id': f['name'].replace(' ', '-'),
            'name': f['name'],
            'syn': f['syn'],
            'src': f['tag'],
            'fdc': int(f['fdc']),
            'desc': f['desc'],
            'per100': [round(values[0]), *(None if v is None else round(v, 1) for v in values[1:])],
        }
        if f['proxy']:
            food['proxy'] = True
        if label:
            food['label'] = label
        if removed:
            food['removed'] = removed
        if density:
            food['ml'] = round(density, 3)
        if pieces:
            food['pc'] = {k: round(v, 1) for k, v in sorted(pieces.items())}
        out.append(food)
    if errors:
        sys.exit('\n'.join(errors))
    out.sort(key=lambda x: x['id'])
    meta = {
        'format': 1,
        'source': 'USDA FoodData Central (public domain, CC0 1.0)',
        'fdc': {DATASETS[t][3]: DATASETS[t][0] for t in sorted(DATASETS)},
        'nutrients': ['kcal', 'protein_g', 'carbs_g', 'fat_g', 'fibre_g'],
    }
    return meta, out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    ap.add_argument('--out', default=os.path.join(REPO, 'app', 'assets', 'nutrition', 'foods.json'))
    ap.add_argument('--cache', default=os.path.expanduser('~/.cache/sousbro-fdc'))
    args = ap.parse_args()
    meta, foods = build(args.cache)
    os.makedirs(os.path.dirname(args.out), exist_ok=True)
    lines = [json.dumps(f, ensure_ascii=False, separators=(',', ':'), sort_keys=True) for f in foods]
    head = json.dumps(meta, ensure_ascii=False, separators=(',', ':'), sort_keys=True)[:-1]
    with open(args.out, 'w', encoding='utf-8', newline='\n') as fh:
        fh.write(head + ',"foods":[\n' + ',\n'.join(lines) + '\n]}\n')
    print(f'{len(foods)} foods -> {os.path.relpath(args.out, REPO)} ({os.path.getsize(args.out)} bytes)',
          file=sys.stderr)


if __name__ == '__main__':
    main()
