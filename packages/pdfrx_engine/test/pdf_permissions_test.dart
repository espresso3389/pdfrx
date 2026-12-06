import 'package:pdfrx_engine/pdfrx_engine.dart';
import 'package:test/test.dart';

void main() {
  group('PdfPermissions', () {
    test('allows printing but not copying when only the print bit is set', () {
      const permissions = PdfPermissions(1 << 2, 3);

      expect(permissions.allowsPrinting, isTrue);
      expect(permissions.allowsCopying, isFalse);
    });

    test('allows copying but not printing when only the copy bit is set', () {
      const permissions = PdfPermissions(1 << 4, 3);

      expect(permissions.allowsPrinting, isFalse);
      expect(permissions.allowsCopying, isTrue);
    });
  });
}
