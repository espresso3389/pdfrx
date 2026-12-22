import 'pdf_dark_mode_tone_curve.dart';
import 'pdf_page.dart';

/// Controls dark rendering in the viewer and when rendering a page for display.
final class PdfDarkModeSettings {
  /// Enables dark rendering with the given content and color preferences.
  const PdfDarkModeSettings({this.excludeImages = true, this.toneCurve, this.preserveVectorArtwork = false});

  /// Preserve raster images on PDFium. When false, invert the entire page.
  /// CoreGraphics always uses full-page inversion.
  final bool excludeImages;

  /// Maps text and solid path colors when [excludeImages] is true.
  /// Defaults to [PdfDarkModeToneCurve.invertedLightness] outside a scoped tone curve.
  final PdfDarkModeToneCurve? toneCurve;

  /// Preserve vector drawings grouped in PDF Form XObjects, including their
  /// text labels, in PDFium renders. Page-level text and paths are still recolored.
  final bool preserveVectorArtwork;

  /// Flags for rendering a page with these content preferences.
  int get renderFlags {
    if (!excludeImages) return PdfPageRenderFlags.invertColors;
    return PdfPageRenderFlags.darkMode | (preserveVectorArtwork ? PdfPageRenderFlags.preserveVectorArtwork : 0);
  }

  @override
  bool operator ==(Object other) =>
      other is PdfDarkModeSettings &&
      excludeImages == other.excludeImages &&
      toneCurve == other.toneCurve &&
      preserveVectorArtwork == other.preserveVectorArtwork;

  @override
  int get hashCode => Object.hash(excludeImages, toneCurve, preserveVectorArtwork);
}
