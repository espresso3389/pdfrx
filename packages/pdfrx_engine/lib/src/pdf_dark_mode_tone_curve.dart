import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

/// Maps HSL lightness in PDF text and solid vector colors while retaining hue, saturation and alpha.
final class PdfDarkModeToneCurve {
  /// Samples the supplied function at each lightness representable by an 8-bit RGB color.
  /// Both input and output range from 0 (black) to 1 (white).
  factory PdfDarkModeToneCurve(double Function(double lightness) transform) {
    final samples = Uint16List(511);
    for (var i = 0; i < samples.length; i++) {
      final value = transform(i / 510);
      if (!value.isFinite || value < 0 || value > 1) {
        throw ArgumentError.value(value, 'transform(${i / 510})', 'Expected a finite lightness from 0 to 1');
      }
      samples[i] = (value * 510).round();
    }
    return PdfDarkModeToneCurve._(samples.asUnmodifiableView());
  }

  PdfDarkModeToneCurve._(this.samples);

  /// Default lightness mapping, L -> 1 - L.
  static final invertedLightness = PdfDarkModeToneCurve((l) => 1 - l);

  /// Read-only output lightness values (0..510), indexed by min(R,G,B) + max(R,G,B).
  final Uint16List samples;

  @override
  late final int hashCode = Object.hashAll(samples);

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! PdfDarkModeToneCurve || hashCode != other.hashCode) return false;
    for (var i = 0; i < samples.length; i++) {
      if (samples[i] != other.samples[i]) return false;
    }
    return true;
  }

  /// The opaque background corresponding to unpainted white paper.
  int get paperColor => 0xff000000 | transformRgb(255, 255, 255);

  /// The curve for PDFium dark-mode renders started in the current asynchronous scope.
  static PdfDarkModeToneCurve get current => Zone.current[PdfDarkModeToneCurve] ?? invertedLightness;

  /// Use this curve for dark-mode renders started by [action], including through page proxies.
  T run<T>(T Function() action) => runZoned(action, zoneValues: {PdfDarkModeToneCurve: this});

  /// Return the transformed RGB color (0xRRGGBB) for three 8-bit channels.
  int transformRgb(int r, int g, int b) {
    final low = min(r, min(g, b));
    final high = max(r, max(g, b));
    final sum = low + high;
    final target = samples[sum];
    final span = min(sum, 510 - sum);
    final scale = span == 0 ? 0.0 : min(target, 510 - target) / span;
    int channel(int c) => ((target + (2 * c - sum) * scale) / 2).round().clamp(0, 255);
    return (channel(r) << 16) | (channel(g) << 8) | channel(b);
  }
}
