import 'dart:math' as math;

import 'package:pdfrx/pdfrx.dart';

/// Safe, declarative evaluator for common AcroForm `/AA` scripts without
/// executing arbitrary JavaScript.
///
/// Supports standard Adobe Acrobat helpers:
/// - Calculation: `AFSimple_Calculate("SUM"|"AVG"|"PRD"|"MIN"|"MAX", ...)`
/// - Formatting: `AFNumber_Format`, `AFPercent_Format`, `AFSpecial_Format`
/// - Validation: `AFNumber_Keystroke`, `AFPercent_Keystroke`, `AFRange_Validate`,
///   and simple regex-based validation scripts (e.g. email format checks).
abstract final class FormScriptEvaluator {
  static final _afSimpleCalcRe = RegExp(
    r'''AFSimple_Calculate\s*\(\s*["'](\w+)["']\s*,\s*(?:new\s+Array\s*\(([^)]*)\)|\[([^\]]*)\])\s*\)''',
    caseSensitive: false,
  );

  static final _afNumberFormatRe = RegExp(
    r'''AFNumber_Format\s*\(\s*(-?\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(\d+)\s*,\s*(?:"([^"]*)"|'([^']*)')\s*,\s*(true|false)\s*\)''',
    caseSensitive: false,
  );

  static final _afPercentFormatRe = RegExp(
    r'''AFPercent_Format\s*\(\s*(-?\d+)\s*,\s*(\d+)\s*\)''',
    caseSensitive: false,
  );

  static final _afSpecialFormatRe = RegExp(r'''AFSpecial_Format\s*\(\s*(\d+)\s*\)''', caseSensitive: false);

  static final _afRangeValidateRe = RegExp(
    r'''AFRange_Validate\s*\(\s*(true|false)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*,\s*(true|false)\s*,\s*([-+]?\d+(?:\.\d+)?)\s*\)''',
    caseSensitive: false,
  );

  static final _afNumberKeystrokeRe = RegExp(r'''AF(?:Number|Percent)_Keystroke\s*\(''', caseSensitive: false);

  static final _quotedStringRe = RegExp(r'''"([^"]*)"|'([^']*)' '''.trim());

  /// Parses a number string that may contain commas, currency symbols, `%`, or parentheses for negatives.
  static double? parseNumber(String raw) {
    var s = raw.trim();
    if (s.isEmpty) return null;
    var negative = false;
    if (s.startsWith('(') && s.endsWith(')')) {
      negative = true;
      s = s.substring(1, s.length - 1).trim();
    }
    // Strip common currency symbols, spaces, and percent signs.
    s = s.replaceAll(RegExp(r'[\s$€£¥%]+'), '');
    if (s.isEmpty) return null;

    // Handle European vs US thousands/decimal separators heuristically.
    final lastComma = s.lastIndexOf(',');
    final lastDot = s.lastIndexOf('.');
    if (lastComma > lastDot && lastComma != -1) {
      // Comma is the decimal separator (e.g. 1.234,56)
      s = s.replaceAll('.', '').replaceAll(',', '.');
    } else {
      // Dot is the decimal separator (e.g. 1,234.56)
      s = s.replaceAll(',', '');
    }
    final parsed = double.tryParse(s);
    if (parsed == null || parsed.isNaN || parsed.isInfinite) return null;
    return negative ? -parsed.abs() : parsed;
  }

  /// Validates [value] against [field]'s `/AA` Keystroke and Validate scripts.
  ///
  /// Returns `null` if valid, or a human-readable error message if invalid.
  static String? validate(PdfFormField field, String value) {
    final actions = field.actions;
    if (actions == null || actions.isEmpty) return null;
    final trimmed = value.trim();
    if (trimmed.isEmpty) return null;

    final keystroke = actions.keystrokeScript ?? '';
    final format = actions.formatScript ?? '';
    final validateScript = actions.validateScript ?? '';

    // 1. Numeric keystroke / format validation
    if (_afNumberKeystrokeRe.hasMatch(keystroke) ||
        _afNumberFormatRe.hasMatch(format) ||
        _afPercentFormatRe.hasMatch(format)) {
      if (parseNumber(trimmed) == null) {
        return '"$trimmed" is not a valid number.';
      }
    }

    // 2. AFRange_Validate
    final rangeMatch = _afRangeValidateRe.firstMatch(validateScript);
    if (rangeMatch != null) {
      final numVal = parseNumber(trimmed);
      if (numVal == null) {
        return '"$trimmed" is not a valid number.';
      }
      final checkGt = rangeMatch.group(1)!.toLowerCase() == 'true';
      final gtVal = double.tryParse(rangeMatch.group(2)!) ?? 0;
      final checkLt = rangeMatch.group(3)!.toLowerCase() == 'true';
      final ltVal = double.tryParse(rangeMatch.group(4)!) ?? 0;
      if (checkGt && numVal < gtVal) {
        return 'Value must be at least $gtVal.';
      }
      if (checkLt && numVal > ltVal) {
        return 'Value must be at most $ltVal.';
      }
    }

    // 3. Safe regex-based validation script (e.g. email format validation)
    if (validateScript.isNotEmpty && _looksLikeRegexValidation(validateScript)) {
      final regexError = _evaluateRegexValidation(field, validateScript, value);
      if (regexError != null) return regexError;
    }

    return null;
  }

  /// Formats [value] according to [field]'s `/AA /F` Format script, if recognized.
  static String format(PdfFormField field, String value) {
    final formatScript = field.actions?.formatScript;
    if (formatScript == null || formatScript.isEmpty) return value;
    if (value.trim().isEmpty) return '';

    final numMatch = _afNumberFormatRe.firstMatch(formatScript);
    if (numMatch != null) {
      final parsed = parseNumber(value);
      if (parsed == null) return value;
      final nDec = (int.tryParse(numMatch.group(1)!) ?? 2).clamp(0, 10);
      final sepStyle = int.tryParse(numMatch.group(2)!) ?? 0;
      final negStyle = int.tryParse(numMatch.group(3)!) ?? 0;
      final currency = numMatch.group(5) ?? numMatch.group(6) ?? '';
      final prepend = numMatch.group(7)!.toLowerCase() == 'true';
      return _formatNumber(
        parsed,
        decimals: nDec,
        sepStyle: sepStyle,
        negStyle: negStyle,
        currency: currency,
        prependCurrency: prepend,
      );
    }

    final pctMatch = _afPercentFormatRe.firstMatch(formatScript);
    if (pctMatch != null) {
      final parsed = parseNumber(value);
      if (parsed == null) return value;
      final nDec = (int.tryParse(pctMatch.group(1)!) ?? 2).clamp(0, 10);
      final sepStyle = int.tryParse(pctMatch.group(2)!) ?? 0;
      final formatted = _formatNumber(
        parsed,
        decimals: nDec,
        sepStyle: sepStyle,
        negStyle: 0,
        currency: '',
        prependCurrency: false,
      );
      return '$formatted%';
    }

    final specialMatch = _afSpecialFormatRe.firstMatch(formatScript);
    if (specialMatch != null) {
      final kind = int.tryParse(specialMatch.group(1)!) ?? -1;
      final digits = value.replaceAll(RegExp(r'\D'), '');
      return switch (kind) {
        0 when digits.length == 5 => digits,
        1 when digits.length == 9 => '${digits.substring(0, 5)}-${digits.substring(5)}',
        2 when digits.length == 10 => '(${digits.substring(0, 3)}) ${digits.substring(3, 6)}-${digits.substring(6)}',
        3 when digits.length == 9 => '${digits.substring(0, 3)}-${digits.substring(3, 5)}-${digits.substring(5)}',
        _ => value,
      };
    }

    return value;
  }

  /// Evaluates [target]'s `/AA /C` Calculate script using [valuesByName].
  ///
  /// Returns the formatted calculated string, or `null` if [target] has no
  /// supported calculation script.
  static String? evaluateCalculation(PdfFormField target, Map<String, String> valuesByName) {
    final calcScript = target.actions?.calculateScript;
    if (calcScript == null || calcScript.isEmpty) return null;

    final match = _afSimpleCalcRe.firstMatch(calcScript);
    if (match == null) return null;

    final op = match.group(1)!.toUpperCase();
    final argBody = match.group(2) ?? match.group(3) ?? '';
    final fieldNames = <String>[];
    for (final m in _quotedStringRe.allMatches(argBody)) {
      final name = m.group(1) ?? m.group(2);
      if (name != null && name.isNotEmpty) fieldNames.add(name);
    }
    if (fieldNames.isEmpty) return null;

    final numbers = <double>[];
    for (final name in fieldNames) {
      final raw = valuesByName[name];
      if (raw == null || raw.trim().isEmpty) continue;
      final parsed = parseNumber(raw);
      if (parsed != null) numbers.add(parsed);
    }

    double result;
    switch (op) {
      case 'SUM':
        result = numbers.fold<double>(0.0, (a, b) => a + b);
      case 'AVG':
        result = numbers.isEmpty ? 0.0 : numbers.fold<double>(0.0, (a, b) => a + b) / numbers.length;
      case 'PRD':
        result = numbers.isEmpty ? 0.0 : numbers.fold<double>(1.0, (a, b) => a * b);
      case 'MIN':
        result = numbers.isEmpty ? 0.0 : numbers.reduce(math.min);
      case 'MAX':
        result = numbers.isEmpty ? 0.0 : numbers.reduce(math.max);
      default:
        return null;
    }

    // Format with target's own /F script if present, otherwise clean numeric string.
    final rawString = _cleanDouble(result);
    final formatScript = target.actions?.formatScript;
    if (formatScript != null && formatScript.isNotEmpty) {
      return format(target, rawString);
    }
    return rawString;
  }

  static String _cleanDouble(double v) {
    if (v == 0.0) return '0';
    final rounded = v.roundToDouble();
    if ((v - rounded).abs() < 1e-9) {
      return rounded.toInt().toString();
    }
    // Strip trailing zeros after decimal point (up to 6 digits to avoid float noise).
    var s = v.toStringAsFixed(6);
    if (s.contains('.')) {
      s = s.replaceFirst(RegExp(r'0+$'), '').replaceFirst(RegExp(r'\.$'), '');
    }
    return s;
  }

  static String _formatNumber(
    double value, {
    required int decimals,
    required int sepStyle,
    required int negStyle,
    required String currency,
    required bool prependCurrency,
  }) {
    final isNeg = value < 0;
    final absVal = value.abs();
    final fixed = absVal.toStringAsFixed(decimals);
    final parts = fixed.split('.');
    var intPart = parts[0];
    final fracPart = parts.length > 1 ? parts[1] : '';

    final useThousands = sepStyle == 0 || sepStyle == 2;
    final thousandsSep = sepStyle == 2 ? '.' : ',';
    final decimalSep = (sepStyle == 2 || sepStyle == 3) ? ',' : '.';

    if (useThousands && intPart.length > 3) {
      final buf = StringBuffer();
      final rem = intPart.length % 3;
      if (rem > 0) buf.write(intPart.substring(0, rem));
      for (var i = rem; i < intPart.length; i += 3) {
        if (buf.isNotEmpty) buf.write(thousandsSep);
        buf.write(intPart.substring(i, i + 3));
      }
      intPart = buf.toString();
    }

    var body = fracPart.isNotEmpty ? '$intPart$decimalSep$fracPart' : intPart;
    if (currency.isNotEmpty) {
      body = prependCurrency ? '$currency$body' : '$body$currency';
    }
    if (isNeg) {
      if (negStyle == 2 || negStyle == 3) {
        return '($body)';
      }
      return '-$body';
    }
    return body;
  }

  static bool _looksLikeRegexValidation(String script) {
    return script.contains('.test(') && script.contains('event.value');
  }

  static String? _evaluateRegexValidation(PdfFormField field, String script, String value) {
    // Match `if (re.test(event.value) == false)` or `if (!re.test(event.value))`
    // or inline `if (!/.../.test(event.value))`.
    String? pattern;
    var flags = '';

    final inlineTest = RegExp(r'''!\s*/((?:\\/|[^/\r\n])+)/([gimsuy]*)\s*\.test\s*\(\s*event\.value\s*\)''')
        .firstMatch(script);
    if (inlineTest != null) {
      pattern = inlineTest.group(1);
      flags = inlineTest.group(2) ?? '';
    } else {
      final varTest = RegExp(
        r'''(?:!\s*(\w+)\.test\s*\(\s*event\.value\s*\)|(\w+)\.test\s*\(\s*event\.value\s*\)\s*===?\s*false)''',
      ).firstMatch(script);
      final varName = varTest?.group(1) ?? varTest?.group(2);
      if (varName != null) {
        final decl = RegExp(
          '(?:var|let|const)\\s+${RegExp.escape(varName)}\\s*=\\s*/((?:\\\\/|[^/\\r\\n])+)/([gimsuy]*)',
        ).firstMatch(script);
        if (decl != null) {
          pattern = decl.group(1);
          flags = decl.group(2) ?? '';
        }
      }
    }

    if (pattern == null || pattern.isEmpty || pattern.length > 256) return null;

    try {
      final re = RegExp(pattern, caseSensitive: !flags.contains('i'), multiLine: flags.contains('m'));
      if (re.hasMatch(value)) return null;
    } on FormatException {
      return null;
    }

    // Try to extract a friendly message from app.alert(...)
    final alertMatch = RegExp(r'''app\.alert\s*\(([^)\r\n]+)\)''').firstMatch(script);
    if (alertMatch != null) {
      final expr = alertMatch.group(1)!;
      final parts = expr.split('+');
      final buf = StringBuffer();
      var understood = true;
      for (final rawPart in parts) {
        final p = rawPart.trim();
        if (p == 'event.value') {
          buf.write(value);
        } else if ((p.startsWith('"') && p.endsWith('"')) || (p.startsWith("'") && p.endsWith("'"))) {
          buf.write(p.substring(1, p.length - 1).replaceAll(r'\"', '"').replaceAll(r"\'", "'"));
        } else {
          understood = false;
          break;
        }
      }
      if (understood && buf.isNotEmpty) {
        return buf.toString();
      }
    }

    final label = field.alternateName ?? (field.name.isNotEmpty ? field.name : 'Field');
    return '"$value" is not a valid value for $label.';
  }
}
