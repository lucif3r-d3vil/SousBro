/// Web importer: fetch a recipe page on the phone and map its schema.org data to a Recipe.
///
/// Port of the Python server's sousbro/importers/web.py. Pipeline: validate URL (https only) ->
/// fetch like a mobile browser (timeout, 5 MB cap, redirects) -> schema.org JSON-LD, then
/// microdata -> Recipe. No recipe data -> bot-wall check -> LLM fallback on the main text
/// (needs the user's key). The fetch is user-initiated, one page, like a browser: no
/// robots.txt check, no crawling, and never any attempt to get around a block.
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:html/dom.dart';
import 'package:html/parser.dart' as html_parser;
import 'package:uuid/uuid.dart';

import '../data/recipe.dart';
import 'import_result.dart';
import 'ingredients.dart';
import 'llm/client.dart';
import 'llm/extract.dart';
import 'main_text.dart';

const mobileUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) '
    'Chrome/131.0.0.0 Mobile Safari/537.36';
const maxPageBytes = 5 * 1024 * 1024;
const maxRedirects = 5;
const _htmlTypes = {'text/html', 'application/xhtml+xml'};
const _blockedStatuses = {
  401: 'login required',
  402: 'paywall',
  403: 'access denied (likely bot protection)',
  429: 'rate limited by the site',
};

/// Distinctive markers of bot-wall / challenge pages (checked only when no recipe was found).
const _botWallMarkers = [
  '<title>just a moment...</title>', // Cloudflare challenge
  'window._cf_chl_opt', // Cloudflare challenge
  'attention required! | cloudflare', // Cloudflare block
  'captcha-delivery.com', // DataDome
  '_incapsula_resource', // Imperva
  'px-captcha', // HUMAN / PerimeterX
];

bool looksLikeBotWall(String html) {
  final head = (html.length > 200000 ? html.substring(0, 200000) : html).toLowerCase();
  return _botWallMarkers.any(head.contains);
}

/// An absolute https URL, or null. http:// is upgraded: SousBro only talks HTTPS.
Uri? validateUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null || !(uri.scheme == 'http' || uri.scheme == 'https') || uri.host.isEmpty) return null;
  return uri.replace(scheme: 'https', port: uri.hasPort && uri.port != 80 ? uri.port : null);
}

String? hostOf(String url) {
  final host = Uri.tryParse(url)?.host;
  if (host == null || host.isEmpty) return null;
  return host.startsWith('www.') ? host.substring(4) : host;
}

/// A fetched page, or the [ImportResult] that ended the fetch.
class _Page {
  const _Page(this.url, this.html);
  final String url;
  final String html;
}

class WebImporter {
  WebImporter({Dio? dio, this.maxBytes = maxPageBytes})
    : _dio =
          dio ??
          Dio(BaseOptions(connectTimeout: const Duration(seconds: 10), receiveTimeout: const Duration(seconds: 20)));

  final Dio _dio;
  final int maxBytes;

  /// Fetch [url] and map it. Throws [DioException] (type cancel) only when [cancelToken] fires.
  Future<ImportResult> importUrl(
    String url, {
    LlmClient? llm,
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) async {
    final uri = validateUrl(url);
    if (uri == null) return ResultFailed(FailReason.invalidUrl, 'not an absolute http(s) URL: $url');
    onStage?.call('fetching page');
    final fetched = await _fetch(uri, cancelToken);
    if (fetched is ImportResult) return fetched;
    final page = fetched as _Page;
    return importHtml(page.url, page.html, llm: llm, httpStatus: 200, cancelToken: cancelToken, onStage: onStage);
  }

  /// Map HTML already in hand: schema.org first; bot walls are blocked; otherwise the LLM.
  Future<ImportResult> importHtml(
    String url,
    String html, {
    LlmClient? llm,
    int? httpStatus,
    CancelToken? cancelToken,
    void Function(String stage)? onStage,
  }) async {
    onStage?.call('reading recipe');
    final parsed = parseHtml(html, url);
    if (parsed is Recipe) return ResultOk(parsed);
    final reason = (parsed as NoRecipeData).reason;
    if (looksLikeBotWall(html)) return ResultBlocked(url, httpStatus, 'bot-wall page');
    if (llm == null) return ResultNeedsAiKey(url, reason);
    final doc = html_parser.parse(html);
    final image = ogImage(doc, url);
    final text = mainText(doc);
    if (text.isEmpty) return ResultFailed(FailReason.noRecipe, 'page has no readable text');
    onStage?.call('reading the page with AI');
    final result = await extractRecipe(
      llm,
      text,
      url,
      sourcePlatform: hostOf(url),
      imageUrl: image,
      cancelToken: cancelToken,
    );
    if (result is LlmFallback) {
      final kind = result.kind == LlmFallbackKind.aiError ? failReasonForAi(result.errorKind) : FailReason.noRecipe;
      return ResultFailed(kind, result.reason, httpStatus: result.statusCode);
    }
    return ResultOk(result as Recipe);
  }

  /// Returns a [_Page] or the [ImportResult] (blocked / failed) that ended the fetch.
  Future<Object> _fetch(Uri start, CancelToken? cancelToken) async {
    var uri = start;
    for (var hop = 0; hop <= maxRedirects; hop++) {
      final Response<ResponseBody> resp;
      try {
        resp = await _dio.getUri<ResponseBody>(
          uri,
          cancelToken: cancelToken,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            validateStatus: (_) => true,
            headers: {
              'User-Agent': mobileUserAgent,
              'Accept': 'text/html,application/xhtml+xml;q=0.9,*/*;q=0.8',
              'Accept-Language': 'en-US,en;q=0.9',
            },
          ),
        );
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        return ResultFailed(FailReason.unreachable, 'could not fetch $uri: ${_dioReason(e)}');
      }
      final status = resp.statusCode ?? 0;
      final location = resp.headers.value('location');
      if (status >= 300 && status < 400 && location != null) {
        await _discard(resp);
        final next = validateUrl(uri.resolve(location).toString());
        if (next == null) return ResultFailed(FailReason.invalidUrl, 'redirect to a non-web URL: $location');
        uri = next;
        continue;
      }
      final url = uri.toString();
      if (status != 200) {
        await _discard(resp);
        if ((resp.headers.value('cf-mitigated') ?? '').toLowerCase() == 'challenge') {
          return ResultBlocked(url, status, 'bot protection challenge (HTTP $status)');
        }
        if (_blockedStatuses[status] case final reason?) return ResultBlocked(url, status, '$reason (HTTP $status)');
        return ResultFailed(FailReason.httpError, 'HTTP $status from $url', httpStatus: status);
      }
      final contentType = resp.headers.value('content-type') ?? '';
      final mime = contentType.split(';').first.trim().toLowerCase();
      if (mime.isNotEmpty && !_htmlTypes.contains(mime)) {
        await _discard(resp);
        return ResultFailed(FailReason.notHtml, 'not an HTML page ($mime)');
      }
      final declared = int.tryParse(resp.headers.value('content-length') ?? '');
      if (declared != null && declared > maxBytes) {
        await _discard(resp);
        return ResultFailed(FailReason.tooLarge, 'page too large ($declared bytes > $maxBytes)');
      }
      final Uint8List body;
      try {
        final bytes = await _readCapped(resp.data!, maxBytes);
        if (bytes == null) return ResultFailed(FailReason.tooLarge, 'page too large (> $maxBytes bytes)');
        body = bytes;
      } on DioException catch (e) {
        if (e.type == DioExceptionType.cancel) rethrow;
        return ResultFailed(FailReason.unreachable, 'could not fetch $uri: ${_dioReason(e)}');
      }
      return _Page(url, _decode(body, contentType));
    }
    return const ResultFailed(FailReason.httpError, 'too many redirects (> $maxRedirects)');
  }

  static Future<Uint8List?> _readCapped(ResponseBody body, int limit) async {
    final buf = BytesBuilder(copy: false);
    await for (final chunk in body.stream) {
      buf.add(chunk);
      if (buf.length > limit) return null; // leaving the loop cancels the download
    }
    return buf.takeBytes();
  }

  static Future<void> _discard(Response<ResponseBody> resp) async {
    try {
      await resp.data?.stream.listen(null).cancel();
    } on Object {
      // nothing to clean up
    }
  }

  static String _dioReason(DioException e) => switch (e.type) {
    DioExceptionType.connectionTimeout || DioExceptionType.receiveTimeout || DioExceptionType.sendTimeout => 'timed out',
    DioExceptionType.badCertificate => 'invalid HTTPS certificate',
    DioExceptionType.connectionError => 'connection failed (SousBro only uses HTTPS)',
    _ => e.message ?? e.type.name,
  };

  static String _decode(Uint8List body, String contentType) {
    final charset = RegExp(r'charset="?([\w-]+)', caseSensitive: false).firstMatch(contentType)?[1]?.toLowerCase();
    return switch (charset) {
      'iso-8859-1' || 'latin1' || 'latin-1' || 'windows-1252' || 'cp1252' || 'us-ascii' || 'ascii' => latin1.decode(
        body,
        allowInvalid: true,
      ),
      _ => utf8.decode(body, allowMalformed: true),
    };
  }
}

// -- mapping --------------------------------------------------------------------------------

/// The page has no usable structured recipe data.
class NoRecipeData {
  const NoRecipeData(this.reason);
  final String reason;
}

/// Map schema.org recipe data in [html] to a [Recipe] (extractionMethod "schema"), or [NoRecipeData].
Object parseHtml(String html, String url) {
  final doc = html_parser.parse(html);
  final node = findJsonLdRecipe(doc) ?? findMicrodataRecipe(doc);
  if (node == null) return const NoRecipeData('no recipe schema found');

  final title = _text(node['name']);
  final groups = htmlIngredientGroups(doc) ?? _flatGroups(node['recipeIngredient'] ?? node['ingredients']);
  if (title == null || groups.isEmpty) {
    return NoRecipeData('structured data has no ${title == null ? 'title' : 'ingredients'}');
  }

  final (servings, yieldNote) = parseYield(_yieldText(node['recipeYield'] ?? node['yield']));
  final prep = parseMinutes(node['prepTime']);
  final cook = parseMinutes(node['cookTime']);
  var total = parseMinutes(node['totalTime']);
  if ((total == null || total == 0) && (prep != null || cook != null)) total = (prep ?? 0) + (cook ?? 0);
  final now = DateTime.now().toUtc();
  return Recipe(
    id: const Uuid().v4(),
    title: title,
    description: _text(node['description']),
    servings: servings,
    prepMin: prep,
    cookMin: cook,
    totalMin: total,
    ingredientGroups: groups,
    steps: [for (final s in instructionLines(node['recipeInstructions'])) RecipeStep(text: s)],
    tags: _dedupe(_csv(node['keywords'])),
    cuisine: _joined(node['recipeCuisine']),
    mealType: _joined(node['recipeCategory']),
    diet: _dedupe([for (final d in _csv(node['suitableForDiet'])) _diet(d)]),
    nutrition: _nutrition(node['nutrition']),
    imageUrl: ogImage(doc, url) ?? _schemaImage(node['image'], url),
    sourceUrl: url,
    sourceAuthor: _author(node['author']),
    sourcePlatform: hostOf(url),
    language: _language(doc, node),
    notes: yieldNote,
    extractionMethod: 'schema',
    createdAt: now,
    updatedAt: now,
  );
}

// -- JSON-LD --------------------------------------------------------------------------------

final _controlChars = RegExp(r'[\x00-\x1f]');

/// First schema.org Recipe node in the page's JSON-LD (@graph, arrays and mainEntity included).
Map<String, dynamic>? findJsonLdRecipe(Document doc) {
  for (final script in doc.getElementsByTagName('script')) {
    if ((script.attributes['type'] ?? '').trim().toLowerCase() != 'application/ld+json') continue;
    Object? data;
    try {
      // Raw control characters inside strings are common (and invalid JSON): treat them as spaces.
      data = jsonDecode(script.text.replaceAll(_controlChars, ' '));
    } on FormatException {
      continue;
    }
    for (final node in _walk(data)) {
      if (_isType(node['@type'], 'Recipe')) return node;
    }
  }
  return null;
}

Iterable<Map<String, dynamic>> _walk(Object? data) sync* {
  if (data is List) {
    for (final item in data) {
      yield* _walk(item);
    }
  } else if (data is Map<String, dynamic>) {
    yield data;
    yield* _walk(data['@graph']);
    if (data['mainEntity'] is Map) yield* _walk(data['mainEntity']);
  }
}

bool _isType(Object? type, String name) {
  bool one(Object? t) => t is String && t.split('/').last.split(':').last.trim().toLowerCase() == name.toLowerCase();
  return type is List ? type.any(one) : one(type);
}

// -- microdata (basic) ------------------------------------------------------------------------

/// A schema.org/Recipe microdata item, converted to the same shape as a JSON-LD node.
Map<String, dynamic>? findMicrodataRecipe(Document doc) {
  for (final el in doc.querySelectorAll('[itemscope][itemtype]')) {
    if (_isType(el.attributes['itemtype'], 'Recipe')) return _microdataItem(el);
  }
  return null;
}

Map<String, dynamic> _microdataItem(Element scope) {
  final item = <String, dynamic>{'@type': (scope.attributes['itemtype'] ?? '').split('/').last};
  void visit(Element el) {
    for (final child in el.children) {
      final props = (child.attributes['itemprop'] ?? '').split(RegExp(r'\s+')).where((p) => p.isNotEmpty);
      final isScope = child.attributes.containsKey('itemscope');
      if (props.isNotEmpty) {
        final Object? value = isScope ? _microdataItem(child) : _microdataValue(child);
        for (final p in props) {
          final existing = item[p];
          item[p] = existing == null ? value : [if (existing is List) ...existing else existing, value];
        }
      }
      if (!isScope) visit(child); // nested items own their properties
    }
  }

  visit(scope);
  return item;
}

Object? _microdataValue(Element el) {
  final a = el.attributes;
  if (a['content'] != null) return a['content'];
  return switch (el.localName) {
    'img' || 'audio' || 'video' || 'source' => a['src'],
    'a' || 'link' || 'area' => a['href'],
    'time' => a['datetime'] ?? el.text,
    'meta' => a['content'],
    _ => el.text,
  };
}

// -- ingredient groups from recipe-card HTML ----------------------------------------------------

/// Named ingredient groups from WP Recipe Maker or Tasty Recipes cards (as recipe-scrapers does).
/// Null when the card has no named groups: then the flat schema.org list is used.
List<IngredientGroup>? htmlIngredientGroups(Document doc) {
  final groups = <(String?, List<String>)>[];
  final wprm = doc.querySelector('.wprm-recipe-container') ?? doc.documentElement;
  for (final g in wprm?.querySelectorAll('.wprm-recipe-ingredient-group') ?? const <Element>[]) {
    final nameEl = g.querySelector('.wprm-recipe-group-name');
    groups.add((
      nameEl == null ? null : _cleanText(nameEl.text),
      [for (final li in g.querySelectorAll('.wprm-recipe-ingredient')) _ingredientText(li)],
    ));
  }
  if (groups.isEmpty) {
    final tasty = doc.querySelector('.tasty-recipes-ingredients');
    if (tasty != null) {
      for (final el in tasty.querySelectorAll('h3, h4, li')) {
        if (el.localName == 'li') {
          if (groups.isEmpty) groups.add((null, []));
          groups.last.$2.add(_ingredientText(el));
        } else {
          groups.add((_cleanText(el.text), []));
        }
      }
    }
  }
  if (!groups.any((g) => (g.$1 ?? '').isNotEmpty)) return null;
  final out = [
    for (final (name, items) in groups)
      if (items.any((i) => i.isNotEmpty))
        IngredientGroup(
          name: (name ?? '').isEmpty ? null : name,
          items: [
            for (final i in items)
              if (i.isNotEmpty) parseIngredient(i),
          ],
        ),
  ];
  return out.isEmpty ? null : out;
}

/// Card text of one ingredient, without the checkbox glyph some cards render.
String _ingredientText(Element li) => _cleanText(textNodes(li).join()).replaceFirst(RegExp(r'^[▢☐□]\s*'), '');

List<IngredientGroup> _flatGroups(Object? value) {
  final lines = value is String ? value.split('\n') : _list(value);
  final items = [
    for (final l in lines)
      if (_text(l) case final t?) parseIngredient(t),
  ];
  return items.isEmpty ? const [] : [IngredientGroup(items: items)];
}

// -- instructions --------------------------------------------------------------------------------

final _blockEnd = RegExp(r'<br\s*/?>|</p>|</li>|</div>|</h\d>', caseSensitive: false);

/// Steps from recipeInstructions: text, lists, HowToStep, HowToSection (its name becomes a line,
/// like recipe-scrapers) and ItemList.
List<String> instructionLines(Object? value) {
  final out = <String>[];
  void add(Object? v) {
    if (v is String) {
      out.addAll(_lines(v));
    } else if (v is List) {
      v.forEach(add);
    } else if (v is Map) {
      final items = v['itemListElement'];
      if (_isType(v['@type'], 'HowToSection') || (items != null && !_isType(v['@type'], 'HowToStep'))) {
        final name = _isType(v['@type'], 'HowToSection') ? _text(v['name']) : null;
        if (name != null) out.add(name);
        add(items);
        return;
      }
      final text = v['text'] is String ? v['text'] as String : null;
      final name = v['name'] is String ? v['name'] as String : null;
      if (name != null && text != null) {
        // Some sites repeat the text as the name (or a truncated copy): keep the name only if it differs.
        final bare = name.trim().replaceAll(RegExp(r'\.+$'), '');
        if (!text.trim().startsWith(bare)) out.addAll(_lines(name));
      }
      add(text ?? name);
    }
  }

  add(value);
  return out;
}

List<String> _lines(String s) => [
  for (final line in s.replaceAll(_blockEnd, '\n').split('\n'))
    ?_text(line),
];

// -- field helpers --------------------------------------------------------------------------------

final _ws = RegExp(r'\s+');

/// Collapse whitespace and trim (after any HTML decoding).
String _cleanText(String s) => s.replaceAll('\u00a0', ' ').replaceAll(_ws, ' ').trim();

/// Decode entities, drop tags, collapse whitespace. Null when empty.
String? _text(Object? value) {
  if (value is num) return '$value';
  if (value is List) return value.isEmpty ? null : _text(value.first);
  if (value is! String) return null;
  final decoded = value.contains('<') || value.contains('&') ? html_parser.parseFragment(value).text ?? '' : value;
  final t = _cleanText(decoded);
  return t.isEmpty ? null : t;
}

List<Object?> _list(Object? v) => v is List ? v : (v == null ? const [] : [v]);

/// "a, b" or ["a", "b, c"] -> ["a", "b", "c"].
List<String> _csv(Object? value) => [
  for (final v in _list(value))
    if (v is String)
      for (final part in v.split(','))
        ?_text(part),
];

/// Lists are joined with "," (as recipe-scrapers returns them).
String? _joined(Object? value) {
  final parts = [
    for (final v in _list(value))
      ?_text(v),
  ];
  return parts.isEmpty ? null : parts.join(',');
}

List<String> _dedupe(List<String> items) {
  final seen = <String>{};
  return [
    for (final i in items)
      if (seen.add(i.toLowerCase())) i,
  ];
}

String? _author(Object? value) {
  final first = value is List ? (value.isEmpty ? null : value.first) : value;
  if (first is Map) return _text(first['name']);
  return _text(first);
}

String? _yieldText(Object? value) {
  for (final v in _list(value)) {
    if (_text(v) case final t?) return t;
  }
  return null;
}

final _servingsRe = RegExp(
  r'^(?:serves|makes|yields?:?|servings?:?)?\s*(\d+(?:\.\d+)?)\s*(servings?|serves|people|persons?|portions?)?\b\s*(.*)$',
  caseSensitive: false,
);

/// "4 servings" -> (4, null). Other yields ("6 cups") are kept as a note.
(double?, String?) parseYield(String? text) {
  if (text == null) return (null, null);
  final m = _servingsRe.firstMatch(text);
  if (m == null) return (null, 'Yield: $text');
  final rest = m[3]!.trim();
  if (rest.isEmpty) return (double.parse(m[1]!), null);
  if (m[2] != null) return (double.parse(m[1]!), 'Yield: $text'); // "6 servings (makes 1 ½ cups)"
  return (null, 'Yield: $text');
}

final _isoDuration = RegExp(
  r'^P(?:(\d+(?:\.\d+)?)D)?(?:T(?:(\d+(?:\.\d+)?)H)?(?:(\d+(?:\.\d+)?)M)?(?:(\d+(?:\.\d+)?)S)?)?$',
  caseSensitive: false,
);
final _hoursRe = RegExp(r'(\d+(?:\.\d+)?)\s*(?:h|hrs?|hours?)\b', caseSensitive: false);
final _minsRe = RegExp(r'(\d+(?:\.\d+)?)\s*(?:m|mins?|minutes?)\b', caseSensitive: false);

/// ISO 8601 duration ("PT1H30M"), a number of minutes, or text ("1 hour 30 mins") -> minutes.
int? parseMinutes(Object? value) {
  if (value is List) return value.isEmpty ? null : parseMinutes(value.first);
  if (value is num) return value >= 0 ? value.round() : null;
  if (value is! String) return null;
  final s = value.trim();
  if (s.isEmpty) return null;
  final iso = _isoDuration.firstMatch(s);
  if (iso != null && s.length > 1) {
    double g(int i) => double.tryParse(iso[i] ?? '') ?? 0;
    return (g(1) * 1440 + g(2) * 60 + g(3) + g(4) / 60).round();
  }
  final plain = num.tryParse(s);
  if (plain != null) return plain >= 0 ? plain.round() : null;
  final h = _hoursRe.firstMatch(s);
  final m = _minsRe.firstMatch(s);
  if (h == null && m == null) return null;
  return ((double.tryParse(h?[1] ?? '') ?? 0) * 60 + (double.tryParse(m?[1] ?? '') ?? 0)).round();
}

final _numberRe = RegExp(r'\d+(?:\.\d+)?');

double? _number(Object? value) {
  if (value is num) return value >= 0 ? value.toDouble() : null;
  if (value is String) {
    final m = _numberRe.firstMatch(value.replaceAll(',', ''));
    return m == null ? null : double.parse(m[0]!);
  }
  return null;
}

Nutrition? _nutrition(Object? value) {
  if (value is! Map) return null;
  final n = Nutrition(
    kcal: _number(value['calories']),
    proteinG: _number(value['proteinContent']),
    carbsG: _number(value['carbohydrateContent']),
    fatG: _number(value['fatContent']),
  );
  return (n.kcal ?? n.proteinG ?? n.carbsG ?? n.fatG) == null ? null : n;
}

/// "https://schema.org/VeganDiet" -> "Vegan".
String _diet(String value) {
  final name = value.replaceAll(RegExp(r'/+$'), '').split('/').last;
  final bare = name.endsWith('Diet') ? name.substring(0, name.length - 4) : name;
  return bare.isEmpty ? name : bare;
}

/// Absolute http(s) URL resolved against [base], or null.
String? httpUrl(Object? value, String base) {
  final text = _text(value);
  if (text == null) return null;
  final resolved = Uri.tryParse(base)?.resolve(text);
  return (resolved != null && (resolved.scheme == 'http' || resolved.scheme == 'https') && resolved.host.isNotEmpty)
      ? resolved.toString()
      : null;
}

String? ogImage(Document doc, String base) =>
    httpUrl(doc.querySelector('meta[property="og:image"]')?.attributes['content'], base);

String? _schemaImage(Object? value, String base) {
  for (final v in _list(value)) {
    final url = httpUrl(v is Map ? (v['url'] ?? v['contentUrl']) : v, base);
    if (url != null) return url;
  }
  return null;
}

String? _language(Document doc, Map<String, dynamic> node) =>
    _text(doc.documentElement?.attributes['lang']) ??
    _text(
      doc
          .getElementsByTagName('meta')
          .where((m) => (m.attributes['http-equiv'] ?? '').toLowerCase() == 'content-language')
          .firstOrNull
          ?.attributes['content'],
    ) ??
    _text(node['inLanguage']);
