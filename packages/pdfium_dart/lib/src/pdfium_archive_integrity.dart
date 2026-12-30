import 'package:crypto/crypto.dart';

/// bblanchon/pdfium-binaries release downloaded by the build hook.
///
/// When bumping it, replace [pdfiumArchiveSha256] with the new release's
/// asset digests:
/// `gh api repos/bblanchon/pdfium-binaries/releases/tags/<release> --jq '.assets[] | "\(.name) \(.digest)"'`
const pdfiumRelease = 'chromium%2F8244';

/// SHA-256 of the `.tgz` assets of [pdfiumRelease] that the build hook can
/// download.
const pdfiumArchiveSha256 = <String, String>{
  'pdfium-android-arm.tgz':
      'a0ba14cf7fdd7281006c5fcd1f527e209b9dea22a8b0779f802798c8cb3a4172',
  'pdfium-android-arm64.tgz':
      '96d482a85ab289643cc9ca611ac29087f0148857928ac3642d22d00bd70d0446',
  'pdfium-android-x64.tgz':
      '5f7b94c4f74868dcf87242053fc7b40afc4c8bf7f3d1426ee27700902ac3360d',
  'pdfium-android-x86.tgz':
      '662eacca8e4d00f1bfdca04c0b313ecc666adb1bd4e9323fa93a44f828178eba',
  'pdfium-linux-arm.tgz':
      'bab9f0c8ff566a5fdd02f65c1defb4212f1f57340fe446a62184f982e353e87c',
  'pdfium-linux-arm64.tgz':
      'b9337879acbcac2d0369d7ff4b8d55a8bb6a32bfa1a77736743bcb5c2c64bfda',
  'pdfium-linux-x64.tgz':
      'ad5d71bf468039425f6022ddcb1e4e30059dba4f5b72c65a22cd1f9b4d9aff44',
  'pdfium-linux-x86.tgz':
      '0ae9c4ed1c3d986835efb433869c60914806fd325c9a89ea288bc8145f3499df',
  'pdfium-mac-arm64.tgz':
      '507d694c4da611fd9209459644ec85742db0f134baed0fd547f349fa55b334e7',
  'pdfium-mac-x64.tgz':
      '82611dfa1f07fb0115910d42c44c6a160736a05fdfa335dff521f50d2844c071',
  'pdfium-win-arm64.tgz':
      '37347f9f655fcf70ffcd2c90c1c09a929d6749c46fb6d371363f1aa82eca0a42',
  'pdfium-win-x64.tgz':
      '10b05c6add7e0cdc5d675321b794215356c3ec48bff410c673d62a83538b798b',
  'pdfium-win-x86.tgz':
      '79725545255cf445ba4d9f163e85e3124cada2797a1de1a355bc313371f3c12e',
};

/// Throws unless [bytes] match the pinned digest of [archiveName].
void verifyPdfiumArchive(String archiveName, List<int> bytes) {
  final expected = pdfiumArchiveSha256[archiveName];
  if (expected == null) {
    throw StateError(
      'No pinned SHA-256 for PDFium $pdfiumRelease archive $archiveName.',
    );
  }
  final actual = sha256.convert(bytes).toString();
  if (actual != expected) {
    throw StateError(
      'SHA-256 mismatch for PDFium $pdfiumRelease archive $archiveName: expected $expected, got $actual.',
    );
  }
}
