/// Readable main text of a page, for the LLM fallback. Port of `main_text` in
/// the Python server's sousbro/importers/web.py (same tags, selectors and limits).
library;

import 'package:html/dom.dart';

const maxLlmTextChars = 12000;
const _noiseTags = ['script', 'style', 'noscript', 'svg', 'nav', 'aside', 'form', 'iframe', 'button'];
const _noiseSelectors = 'body > header, body > footer, [role=banner], [role=navigation], [role=contentinfo]';
const _mainSelectors = [
  '[itemtype*="schema.org/Recipe"]',
  '.wprm-recipe-container',
  '.tasty-recipes',
  'article',
  'main',
  '[role="main"]',
];

/// Text nodes under [node], in document order (comments excluded, like BeautifulSoup's get_text).
Iterable<String> textNodes(Node node) sync* {
  for (final child in node.nodes) {
    if (child is Text) {
      yield child.data;
    } else if (child is Element) {
      yield* textNodes(child);
    }
  }
}

/// BeautifulSoup's get_text(" ", strip=True) / get_text(strip=True).
String strippedText(Node node, [String sep = '']) =>
    textNodes(node).map((t) => t.trim()).where((t) => t.isNotEmpty).join(sep);

final _ws = RegExp(r'\s+');
final _lineBreak = RegExp(r'\r\n|[\n\r\x0b\x0c\x1c\x1d\x1e\x85\u2028\u2029]');

/// Strip a page to its readable main text for the LLM. Mutates [doc].
String mainText(Document doc, {int maxChars = maxLlmTextChars}) {
  for (final tag in _noiseTags) {
    for (final el in doc.getElementsByTagName(tag).toList()) {
      el.remove();
    }
  }
  for (final el in doc.querySelectorAll(_noiseSelectors)) {
    el.remove();
  }
  final titleEl = doc.querySelector('title');
  final title = titleEl == null ? '' : strippedText(titleEl, ' ');
  Node root = doc.body ?? doc;
  for (final selector in _mainSelectors) {
    final candidate = doc.querySelector(selector);
    if (candidate != null && strippedText(candidate).length >= 200) {
      root = candidate;
      break;
    }
  }
  final lines = textNodes(root)
      .join('\n')
      .split(_lineBreak)
      .map((l) => l.trim().split(_ws).where((w) => w.isNotEmpty).join(' '))
      .where((l) => l.isNotEmpty);
  var text = lines.join('\n');
  if (title.isNotEmpty && !_head(text, 500).contains(title)) text = '$title\n$text';
  return _head(text, maxChars);
}

String _head(String s, int n) => s.length <= n ? s : s.substring(0, n);
