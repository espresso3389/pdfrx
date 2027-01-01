import 'dart:async';
import 'dart:math';

import 'pdf_annotation.dart';
import 'pdf_font_query.dart';
import 'pdf_font_resolver.dart';

/// Measures a text run's width in PDF points.
typedef PdfTextMeasureProvider = double Function(String text, double fontSize, String? fontFace);

/// Resolves or registers a font face name for a given [PdfFontCharset].
///
/// The returned face name should match a font registered via
/// `Pdfrx.entries.addFontData` or `Pdfrx.entries.addFontFile` (or `null` to
/// fall back to the backend's default font).
typedef PdfFreeTextFontResolver = FutureOr<String?> Function(PdfFontCharset charset);

/// Rasterizes one complete emoji or symbol grapheme cluster into an RGBA image
/// for embedding in a [PdfFreeTextAnnotation] appearance.
typedef PdfEmojiRenderer = FutureOr<PdfFreeTextRunImage?> Function(String grapheme, double fontSize);

/// Options for [prepareFreeTextAppearance].
class PdfFreeTextAppearanceOptions {
  /// Creates options controlling FreeText layout, script font selection, and emoji rasterization.
  const PdfFreeTextAppearanceOptions({
    this.languages = const [],
    this.measureText,
    this.resolveFont,
    this.renderEmoji,
    this.padding = 3.0,
  });

  /// BCP-47 language hint(s) (for example, `['ja-JP']`, `['zh-Hant-TW']`, or `['ko']`),
  /// used primarily to disambiguate Han-only text.
  ///
  /// Kana and Hangul in the text already identify Japanese and Korean
  /// respectively and influence adjacent Han characters. When no Kana, Hangul,
  /// or matching hint is present, Han text falls back to Simplified Chinese
  /// ([PdfFontCharset.gb2312]).
  final List<String> languages;

  /// Optional text width measurer. Defaults to a deterministic width
  /// approximation suitable for headless and non-UI runtimes.
  final PdfTextMeasureProvider? measureText;

  /// Optional script-specific font resolver.
  ///
  /// For non-Latin scripts (CJK, Arabic, Hebrew, Thai, Cyrillic, Greek, etc.),
  /// this callback is invoked once per needed [PdfFontCharset] to obtain a
  /// registered font face name.
  final PdfFreeTextFontResolver? resolveFont;

  /// Optional emoji rasterizer.
  ///
  /// When provided, emoji grapheme clusters (including ZWJ sequences, skin-tone
  /// modifiers, variation selectors, and regional-indicator flags) are passed
  /// atomically to this callback and embedded as RGBA images. When `null`,
  /// emoji remain text runs.
  final PdfEmojiRenderer? renderEmoji;

  /// Inner horizontal and vertical padding in PDF points. Defaults to `3.0`.
  final double padding;
}

/// Creates a [PdfFreeTextFontResolver] backed by a [PdfFontManager].
///
/// For each requested [PdfFontCharset], this resolver asks [fontManager] to
/// resolve and register a matching font (with `preferFontCollections: false` by
/// default so single-font TTF/OTF payloads suitable for `FPDFText_LoadFont` are
/// selected) and memoizes the resulting face name.
PdfFreeTextFontResolver createFreeTextFontResolverFromManager(
  PdfFontManager fontManager, {
  bool preferFontCollections = false,
  String facePrefix = 'pdfrx-freetext-',
  int weight = 400,
  bool isItalic = false,
  int pitchFamily = 0,
}) {
  final cache = <PdfFontCharset, Future<String?>>{};
  return (PdfFontCharset charset) {
    return cache.putIfAbsent(charset, () async {
      final query = PdfFontQuery(
        face: '$facePrefix${charset.name}',
        weight: weight,
        isItalic: isItalic,
        charset: charset,
        pitchFamily: pitchFamily,
      );
      final result = await fontManager.loadMissingFonts(
        [query],
        context: PdfFontResolveContext(preferFontCollections: preferFontCollections),
        reloadFonts: false,
      );
      if (result.loaded.isNotEmpty) {
        return result.loaded.first.targetFace;
      }
      if (result.unresolved.isEmpty && result.failed.isEmpty) {
        // The font was already resolved and registered in a prior loadMissingFonts call.
        return query.face;
      }
      return null;
    });
  };
}

/// Prepares wrapped, script-aware, multi-font and emoji [PdfFreeTextRun] lines
/// for [annotation] and returns an updated [PdfFreeTextAnnotation].
///
/// Call this before `page.addAnnotation` or `page.updateAnnotation` when
/// authoring multilingual, wrapped, or emoji-containing FreeText annotations.
Future<PdfFreeTextAnnotation> prepareFreeTextAppearance(
  PdfFreeTextAnnotation annotation, {
  PdfFreeTextAppearanceOptions options = const PdfFreeTextAppearanceOptions(),
}) async {
  final content = annotation.content;
  if (content == null) return annotation;

  final fontSize = annotation.fontSize > 0 ? annotation.fontSize : 12.0;
  final measure = options.measureText ?? _approximateTextWidth;
  final padding = max(0.0, options.padding);
  final borderWidth = max(0.0, annotation.borderWidth);
  final innerWidth = max(0.0, annotation.rect.width.abs() - borderWidth * 2 - padding * 2);

  final lines = _wrapFreeText(content, innerWidth, fontSize, measure);
  final resolvedFonts = <PdfFontCharset, String?>{};

  Future<String?> resolveCharsetFont(PdfFontCharset charset) async {
    if (resolvedFonts.containsKey(charset)) return resolvedFonts[charset];
    final face = options.resolveFont != null ? await options.resolveFont!(charset) : null;
    resolvedFonts[charset] = face;
    return face;
  }

  final allRuns = <List<PdfFreeTextRun>>[];
  String? firstResolvedFontFace;

  for (final line in lines) {
    if (line.isEmpty) {
      allRuns.add(const []);
      continue;
    }
    final graphemes = _segmentGraphemes(line);
    final kinds = graphemes.map(_classifyGrapheme).toList();
    _resolveCjkAndNeutralKinds(kinds, options.languages);

    final grouped = <({String text, _RunKind kind})>[];
    for (var i = 0; i < graphemes.length; i++) {
      final text = graphemes[i];
      final kind = kinds[i];
      if (kind != _RunKind.symbols && grouped.isNotEmpty && grouped.last.kind == kind) {
        grouped[grouped.length - 1] = (text: grouped.last.text + text, kind: kind);
      } else {
        grouped.add((text: text, kind: kind));
      }
    }

    var x = 0.0;
    final lineRuns = <PdfFreeTextRun>[];
    for (final group in grouped) {
      final charset = group.kind.charset;
      final fontFace = charset != null
          ? (await resolveCharsetFont(charset)) ?? annotation.fontFace
          : annotation.fontFace;
      if (firstResolvedFontFace == null && fontFace != null) {
        firstResolvedFontFace = fontFace;
      }
      final image = group.kind == _RunKind.symbols && options.renderEmoji != null
          ? await options.renderEmoji!(group.text, fontSize)
          : null;
      lineRuns.add(PdfFreeTextRun(text: group.text, x: x, fontFace: fontFace, image: image));
      x += image?.effectiveAdvance ?? measure(group.text, fontSize, fontFace);
    }

    final offset = switch (annotation.textAlign) {
      PdfTextAlignment.left => 0.0,
      PdfTextAlignment.center => max(0.0, (innerWidth - x) / 2),
      PdfTextAlignment.right => max(0.0, innerWidth - x),
    };
    if (offset > 0) {
      allRuns.add([
        for (final run in lineRuns)
          PdfFreeTextRun(text: run.text, x: run.x + offset, fontFace: run.fontFace, image: run.image),
      ]);
    } else {
      allRuns.add(lineRuns);
    }
  }

  return annotation.copyWith(appearanceRuns: allRuns, fontFace: annotation.fontFace ?? firstResolvedFontFace);
}

enum _RunKind {
  latin(null),
  neutral(null),
  symbols(null),
  shiftJis(PdfFontCharset.shiftJis),
  hangul(PdfFontCharset.hangul),
  gb2312(PdfFontCharset.gb2312),
  chineseBig5(PdfFontCharset.chineseBig5),
  arabic(PdfFontCharset.arabic),
  hebrew(PdfFontCharset.hebrew),
  thai(PdfFontCharset.thai),
  cyrillic(PdfFontCharset.cyrillic),
  greek(PdfFontCharset.greek),
  other(PdfFontCharset.default_);

  const _RunKind(this.charset);
  final PdfFontCharset? charset;
}

double _approximateTextWidth(String text, double fontSize, String? fontFace) {
  var width = 0.0;
  for (final cp in text.runes) {
    width += _isFullWidthCodePoint(cp) ? fontSize : fontSize * 0.6;
  }
  return width;
}

bool _isFullWidthCodePoint(int cp) =>
    (cp >= 0x1100 && cp <= 0x115F) ||
    (cp >= 0x2E80 && cp <= 0x303E) ||
    (cp >= 0x3040 && cp <= 0x30FF) ||
    (cp >= 0x3130 && cp <= 0x318F) ||
    (cp >= 0x3400 && cp <= 0x4DBF) ||
    (cp >= 0x4E00 && cp <= 0x9FFF) ||
    (cp >= 0xAC00 && cp <= 0xD7AF) ||
    (cp >= 0xF900 && cp <= 0xFAFF) ||
    (cp >= 0xFF01 && cp <= 0xFF60) ||
    (cp >= 0x20000 && cp <= 0x2FFFF);

/// Segments [text] into user-perceived grapheme clusters, keeping emoji ZWJ
/// sequences, skin-tone modifiers, variation selectors, combining marks, and
/// regional-indicator flag pairs atomic.
List<String> _segmentGraphemes(String text) {
  final codePoints = text.runes.toList();
  if (codePoints.isEmpty) return const [];
  final result = <String>[];
  var i = 0;
  while (i < codePoints.length) {
    final buf = StringBuffer();
    final first = codePoints[i];
    buf.writeCharCode(first);
    i++;

    // Regional indicator pair (flag emoji, e.g. U+1F1EF U+1F1F5).
    if (_isRegionalIndicator(first) && i < codePoints.length && _isRegionalIndicator(codePoints[i])) {
      buf.writeCharCode(codePoints[i]);
      i++;
    }

    while (i < codePoints.length) {
      final next = codePoints[i];
      if (next == 0x200D) {
        // ZWJ: attach ZWJ and the following code point if present.
        buf.writeCharCode(next);
        i++;
        if (i < codePoints.length) {
          buf.writeCharCode(codePoints[i]);
          i++;
        }
      } else if (_isGraphemeExtender(next)) {
        buf.writeCharCode(next);
        i++;
      } else {
        break;
      }
    }
    result.add(buf.toString());
  }
  return result;
}

bool _isRegionalIndicator(int cp) => cp >= 0x1F1E6 && cp <= 0x1F1FF;

bool _isGraphemeExtender(int cp) =>
    (cp >= 0x0300 && cp <= 0x036F) || // Combining Diacritical Marks
    (cp >= 0x1AB0 && cp <= 0x1AFF) ||
    (cp >= 0x1DC0 && cp <= 0x1DFF) ||
    (cp >= 0x20D0 && cp <= 0x20FF) || // Combining Marks for Symbols (e.g. keycap U+20E3)
    (cp >= 0xFE00 && cp <= 0xFE0F) || // Variation Selectors
    (cp >= 0xFE20 && cp <= 0xFE2F) ||
    (cp >= 0x1F3FB && cp <= 0x1F3FF) || // Emoji skin-tone modifiers
    (cp >= 0xE0020 && cp <= 0xE007F); // Tag characters (subdivision flags)

bool _isEmojiOrSymbolCodePoint(int cp) =>
    cp == 0x200D || cp == 0xFE0F || (cp >= 0x2190 && cp <= 0x2BFF) || (cp >= 0x1F000 && cp <= 0x1FAFF);

_RunKind _classifyGrapheme(String grapheme) {
  final cps = grapheme.runes.toList();
  for (final cp in cps) {
    if (_isEmojiOrSymbolCodePoint(cp)) return _RunKind.symbols;
  }
  final cp = cps.first;
  if ((cp >= 0x3040 && cp <= 0x309F) || // Hiragana
      (cp >= 0x30A0 && cp <= 0x30FF) || // Katakana
      (cp >= 0x31F0 && cp <= 0x31FF) || // Katakana Phonetic Extensions
      (cp >= 0xFF65 && cp <= 0xFF9F)) {
    return _RunKind.shiftJis;
  }
  if ((cp >= 0x1100 && cp <= 0x11FF) || // Hangul Jamo
      (cp >= 0x3130 && cp <= 0x318F) || // Hangul Compatibility Jamo
      (cp >= 0xAC00 && cp <= 0xD7AF)) {
    return _RunKind.hangul;
  }
  if ((cp >= 0x3400 && cp <= 0x4DBF) || // CJK Unified Ideographs Extension A
      (cp >= 0x4E00 && cp <= 0x9FFF) || // CJK Unified Ideographs
      (cp >= 0xF900 && cp <= 0xFAFF) || // CJK Compatibility Ideographs
      (cp >= 0x20000 && cp <= 0x2FFFF)) {
    return _RunKind.gb2312;
  }
  if ((cp >= 0x0600 && cp <= 0x06FF) ||
      (cp >= 0x0750 && cp <= 0x077F) ||
      (cp >= 0x08A0 && cp <= 0x08FF) ||
      (cp >= 0xFB50 && cp <= 0xFDFF) ||
      (cp >= 0xFE70 && cp <= 0xFEFF)) {
    return _RunKind.arabic;
  }
  if ((cp >= 0x0590 && cp <= 0x05FF) || (cp >= 0xFB1D && cp <= 0xFB4F)) {
    return _RunKind.hebrew;
  }
  if (cp >= 0x0E00 && cp <= 0x0E7F) {
    return _RunKind.thai;
  }
  if ((cp >= 0x0400 && cp <= 0x052F) || (cp >= 0x2DE0 && cp <= 0x2DFF) || (cp >= 0xA640 && cp <= 0xA69F)) {
    return _RunKind.cyrillic;
  }
  if ((cp >= 0x0370 && cp <= 0x03FF) || (cp >= 0x1F00 && cp <= 0x1FFF)) {
    return _RunKind.greek;
  }
  if ((cp >= 0x0041 && cp <= 0x005A) ||
      (cp >= 0x0061 && cp <= 0x007A) ||
      (cp >= 0x00C0 && cp <= 0x024F) ||
      (cp >= 0x1E00 && cp <= 0x1EFF)) {
    return _RunKind.latin;
  }
  if (cp <= 0x007F || (cp >= 0x3000 && cp <= 0x303F) || (cp >= 0xFF00 && cp <= 0xFF64)) {
    return _RunKind.neutral;
  }
  return _RunKind.other;
}

void _resolveCjkAndNeutralKinds(List<_RunKind> kinds, List<String> languages) {
  if (kinds.contains(_RunKind.shiftJis)) {
    for (var i = 0; i < kinds.length; i++) {
      if (kinds[i] == _RunKind.gb2312) kinds[i] = _RunKind.shiftJis;
    }
  } else if (kinds.contains(_RunKind.hangul)) {
    for (var i = 0; i < kinds.length; i++) {
      if (kinds[i] == _RunKind.gb2312) kinds[i] = _RunKind.hangul;
    }
  } else if (kinds.contains(_RunKind.gb2312)) {
    final target = _cjkKindFromLanguages(languages);
    if (target != _RunKind.gb2312) {
      for (var i = 0; i < kinds.length; i++) {
        if (kinds[i] == _RunKind.gb2312) kinds[i] = target;
      }
    }
  }

  for (var i = 0; i < kinds.length; i++) {
    if (kinds[i] != _RunKind.neutral) continue;
    _RunKind? resolved;
    for (var prev = i - 1; prev >= 0; prev--) {
      if (kinds[prev] != _RunKind.neutral && kinds[prev] != _RunKind.symbols) {
        resolved = kinds[prev];
        break;
      }
    }
    if (resolved == null) {
      for (var next = i + 1; next < kinds.length; next++) {
        if (kinds[next] != _RunKind.neutral && kinds[next] != _RunKind.symbols) {
          resolved = kinds[next];
          break;
        }
      }
    }
    kinds[i] = resolved ?? _RunKind.latin;
  }
}

_RunKind _cjkKindFromLanguages(List<String> languages) {
  for (final raw in languages) {
    final tag = raw.trim().toLowerCase().replaceAll('_', '-');
    if (tag == 'ja' || tag.startsWith('ja-')) return _RunKind.shiftJis;
    if (tag == 'ko' || tag.startsWith('ko-')) return _RunKind.hangul;
    if (tag == 'zh' || tag.startsWith('zh-')) {
      final parts = tag.split('-');
      if (parts.contains('hant') || parts.contains('tw') || parts.contains('hk') || parts.contains('mo')) {
        return _RunKind.chineseBig5;
      }
      return _RunKind.gb2312;
    }
  }
  return _RunKind.gb2312;
}

List<String> _wrapFreeText(String text, double maxWidth, double fontSize, PdfTextMeasureProvider measure) {
  final limit = max(1.0, maxWidth);
  final result = <String>[];
  bool fits(String value) => measure(value, fontSize, null) <= limit;

  String pushBrokenToken(String prefix, String token) {
    var line = prefix;
    for (final grapheme in _segmentGraphemes(token)) {
      if (line.isNotEmpty && !fits(line + grapheme)) {
        result.add(line.trimRight());
        line = grapheme;
      } else {
        line += grapheme;
      }
    }
    return line;
  }

  final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  for (final paragraph in normalized.split('\n')) {
    if (paragraph.isEmpty) {
      result.add('');
      continue;
    }
    final tokens = _tokenizeForWrapping(paragraph);
    var line = '';
    for (final token in tokens) {
      if (fits(line + token)) {
        line += token;
      } else if (line.isNotEmpty) {
        result.add(line.trimRight());
        final trimmed = token.trimLeft();
        line = fits(trimmed) ? trimmed : pushBrokenToken('', trimmed);
      } else {
        line = pushBrokenToken('', token);
      }
    }
    result.add(line.trimRight());
  }
  return result.isEmpty ? const [''] : result;
}

/// Splits [paragraph] into whitespace-delimited tokens, also breaking CJK/emoji
/// runs into individual graphemes so CJK lines wrap naturally without spaces.
List<String> _tokenizeForWrapping(String paragraph) {
  final tokens = <String>[];
  final graphemes = _segmentGraphemes(paragraph);
  final buf = StringBuffer();
  var inSpace = false;

  void flush() {
    if (buf.isNotEmpty) {
      tokens.add(buf.toString());
      buf.clear();
    }
  }

  for (final g in graphemes) {
    final cp = g.runes.first;
    final isSpace = cp == 0x20 || cp == 0x09;
    final isBreakableCjkOrEmoji = _isFullWidthCodePoint(cp) || _isEmojiOrSymbolCodePoint(cp);
    if (isBreakableCjkOrEmoji) {
      flush();
      tokens.add(g);
      inSpace = false;
    } else if (isSpace) {
      if (!inSpace) flush();
      buf.write(g);
      inSpace = true;
    } else {
      if (inSpace) flush();
      buf.write(g);
      inSpace = false;
    }
  }
  flush();
  return tokens;
}
