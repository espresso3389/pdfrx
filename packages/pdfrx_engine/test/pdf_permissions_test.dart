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

    test('uses the assembly bit independently of the modify bit from revision 3 onward', () {
      for (final revision in [3, 4, 5, 6]) {
        expect(PdfPermissions(1 << 10, revision).allowsDocumentAssembly, isTrue);
        expect(PdfPermissions(1 << 3, revision).allowsDocumentAssembly, isFalse);
      }
    });

    test('uses the modify bit for assembly in revision 2', () {
      // Bits 7 through 32 are reserved and set in revision 2.
      expect(const PdfPermissions(-4, 2).allowsDocumentAssembly, isTrue);
      expect(const PdfPermissions(-12, 2).allowsDocumentAssembly, isFalse);
    });
  });
}
