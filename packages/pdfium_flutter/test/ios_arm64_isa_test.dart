import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import '../tool/verify_ios_arm64_isa.dart';

/// Builds a minimal 64-bit little-endian Mach-O `arm64` binary with a single
/// `__TEXT,__text` section containing [instructions] and an optional
/// `LC_BUILD_VERSION` command.
Uint8List _buildSyntheticMachOArm64(
  List<int> instructions, {
  int vmAddress = 0x4000,
  int minosPacked = (17 << 16), // 17.0.0
  int sdkPacked = (26 << 16), // 26.0.0
}) {
  const headerSize = 32;
  const segCmdSize = 72 + 80; // segment_command_64 + 1 section_64
  const buildVerCmdSize = 24;
  const sizeofcmds = segCmdSize + buildVerCmdSize;
  const textOffset = headerSize + sizeofcmds;
  final textSize = instructions.length * 4;

  final bytes = Uint8List(textOffset + textSize);
  final data = ByteData.sublistView(bytes);

  // mach_header_64
  data.setUint32(0, 0xFEEDFACF, Endian.little); // MH_MAGIC_64
  data.setUint32(4, 0x0100000C, Endian.little); // CPU_TYPE_ARM64
  data.setUint32(8, 0, Endian.little); // CPU_SUBTYPE_ARM64_ALL
  data.setUint32(12, 6, Endian.little); // MH_DYLIB
  data.setUint32(16, 2, Endian.little); // ncmds
  data.setUint32(20, sizeofcmds, Endian.little);

  // LC_SEGMENT_64 (__TEXT)
  var off = headerSize;
  data.setUint32(off, 0x19, Endian.little); // LC_SEGMENT_64
  data.setUint32(off + 4, segCmdSize, Endian.little);
  _writeFixedString(bytes, off + 8, '__TEXT', 16);
  data.setUint64(off + 24, vmAddress, Endian.little); // vmaddr
  data.setUint64(off + 32, textSize, Endian.little); // vmsize
  data.setUint64(off + 40, textOffset, Endian.little); // fileoff
  data.setUint64(off + 48, textSize, Endian.little); // filesize
  data.setUint32(off + 64, 1, Endian.little); // nsects

  // section_64 (__text)
  final sectOff = off + 72;
  _writeFixedString(bytes, sectOff, '__text', 16);
  _writeFixedString(bytes, sectOff + 16, '__TEXT', 16);
  data.setUint64(sectOff + 32, vmAddress, Endian.little); // addr
  data.setUint64(sectOff + 40, textSize, Endian.little); // size
  data.setUint32(sectOff + 48, textOffset, Endian.little); // offset
  data.setUint32(
    sectOff + 64,
    0x80000400,
    Endian.little,
  ); // PURE|SOME_INSTRUCTIONS

  // LC_BUILD_VERSION
  off += segCmdSize;
  data.setUint32(off, 0x32, Endian.little); // LC_BUILD_VERSION
  data.setUint32(off + 4, buildVerCmdSize, Endian.little);
  data.setUint32(off + 8, 2, Endian.little); // PLATFORM_IOS
  data.setUint32(off + 12, minosPacked, Endian.little);
  data.setUint32(off + 16, sdkPacked, Endian.little);

  // __TEXT,__text instructions
  for (var i = 0; i < instructions.length; i++) {
    data.setUint32(textOffset + i * 4, instructions[i], Endian.little);
  }

  return bytes;
}

/// Wraps [arm64Slice] in a universal (fat) Mach-O header alongside a dummy
/// `x86_64` entry so we verify slice selection.
Uint8List _wrapInFatMachO(Uint8List arm64Slice) {
  const fatHeaderSize = 8 + 20 * 2;
  const dummyX64Offset = fatHeaderSize;
  const dummyX64Size = 16;
  const arm64Offset = dummyX64Offset + dummyX64Size;

  final bytes = Uint8List(arm64Offset + arm64Slice.length);
  final data = ByteData.sublistView(bytes);

  data.setUint32(0, 0xCAFEBABE, Endian.big); // FAT_MAGIC
  data.setUint32(4, 2, Endian.big); // nfat_arch

  // Entry 0: x86_64
  data.setUint32(8, 0x01000007, Endian.big); // CPU_TYPE_X86_64
  data.setUint32(16, dummyX64Offset, Endian.big);
  data.setUint32(20, dummyX64Size, Endian.big);

  // Entry 1: arm64
  data.setUint32(28, 0x0100000C, Endian.big); // CPU_TYPE_ARM64
  data.setUint32(36, arm64Offset, Endian.big);
  data.setUint32(40, arm64Slice.length, Endian.big);

  bytes.setRange(arm64Offset, arm64Offset + arm64Slice.length, arm64Slice);
  return bytes;
}

void _writeFixedString(
  Uint8List bytes,
  int offset,
  String value,
  int maxLength,
) {
  final units = value.codeUnits;
  for (var i = 0; i < units.length && i < maxLength; i++) {
    bytes[offset + i] = units[i];
  }
}

void main() {
  group('verifyMachOArm64Isa', () {
    test(
      'accepts ARMv8.0-A instructions from chromium/8125 locale::locale()',
      () {
        // Exact ARMv8.0-A sequence from chromium/8125 std::__Cr::locale::locale():
        // ldarb w8, [x8]; ldxr x9, [x8]; add x9, x9, #1; stxr w10, x9, [x8]; cbnz w10, -12; ret
        final binary = _buildSyntheticMachOArm64(const [
          0x08DFFD08, // ldarb w8, [x8]
          0xC85F7D09, // ldxr x9, [x8]
          0x91000529, // add x9, x9, #1
          0xC80A7D09, // stxr w10, x9, [x8]
          0x35FFFFAA, // cbnz w10, ...
          0xD65F03C0, // ret
        ]);

        final report = verifyMachOArm64Isa(binary);
        expect(report.isCompatibleWithArmv80, isTrue);
        expect(report.violations, isEmpty);
        expect(report.scannedInstructions, 6);
        expect(report.minos, '17.0.0');
        expect(report.sdk, '26.0.0');
      },
    );

    test('detects ldaprb and ldadd from chromium/7811 locale::locale() (#591, #651)', () {
      final binary = _buildSyntheticMachOArm64(
        const [
          0xAA0003F3, // mov x19, x0 (ARMv8.0-A)
          0x38BFC108, // ldaprb w8, [x8] (ARMv8.3-A FEAT_LRCPC)
          0xF8290108, // ldadd x9, x8, [x8] (ARMv8.1-A FEAT_LSE)
          0xD65F03C0, // ret
        ],
        vmAddress: 0x3323DC,
        minosPacked: (26 << 16),
      );

      final report = verifyMachOArm64Isa(binary);
      expect(report.isCompatibleWithArmv80, isFalse);
      expect(report.minos, '26.0.0');
      expect(report.violations, hasLength(2));

      expect(report.violations[0].mnemonic, 'ldaprb');
      expect(report.violations[0].requiredFeature, 'ARMv8.3-A FEAT_LRCPC');
      expect(report.violations[0].vmAddress, 0x3323E0);

      expect(report.violations[1].mnemonic, 'ldadd');
      expect(report.violations[1].requiredFeature, 'ARMv8.1-A FEAT_LSE');
      expect(report.violations[1].vmAddress, 0x3323E4);
    });

    test('detects other post-ARMv8.0-A instructions (cas, casp, swp, ldapur, stlur, fjcvtzs)', () {
      final binary = _buildSyntheticMachOArm64(const [
        0x88A97D08, // cas w9, w8, [x8]
        0x48297D08, // casp x8, x9, x8, x9, [x8]
        0xF8298108, // swp x9, x8, [x8]
        0x19400108, // ldapurb w8, [x8]
        0x19000108, // stlurb w8, [x8]
        0x1E7E0000, // fjcvtzs w0, d0
      ]);

      final report = verifyMachOArm64Isa(binary);
      expect(report.violations.map((v) => v.mnemonic).toList(), [
        'cas',
        'casp',
        'swp',
        'ldapur',
        'stlur',
        'fjcvtzs',
      ]);
    });

    test(
      'extracts and checks arm64 slice inside universal (fat) Mach-O binary',
      () {
        final thin = _buildSyntheticMachOArm64(const [
          0x38BFC108, // ldaprb w8, [x8]
          0xD65F03C0, // ret
        ]);
        final fat = _wrapInFatMachO(thin);

        final report = verifyMachOArm64Isa(fat);
        expect(report.isCompatibleWithArmv80, isFalse);
        expect(report.violations, hasLength(1));
        expect(report.violations.single.mnemonic, 'ldaprb');
      },
    );
  });

  test('podspec and Package.swift pin the same PDFium XCFramework URL and checksum', () {
    final podspec = File('darwin/pdfium_flutter.podspec').readAsStringSync();
    final packageSwift = File('darwin/pdfium_flutter/Package.swift')
        .readAsStringSync();

    final podUrl = RegExp(r'PDFIUM_URL\s*=\s*"([^"]+)"')
        .firstMatch(podspec)
        ?.group(1);
    final podHash = RegExp(r'PDFIUM_HASH\s*=\s*"([0-9a-f]{64})"')
        .firstMatch(podspec)
        ?.group(1);

    final spmUrl = RegExp(r'url:\s*"([^"]+)"')
        .firstMatch(packageSwift)
        ?.group(1);
    final spmHash = RegExp(r'checksum:\s*"([0-9a-f]{64})"')
        .firstMatch(packageSwift)
        ?.group(1);

    expect(podUrl, isNotNull);
    expect(podHash, isNotNull);
    expect(spmUrl, podUrl);
    expect(spmHash, podHash);
  });

  test('installed iOS PDFium binary uses only ARMv8.0-A compatible instructions', () {
    final envPath = Platform.environment['PDFIUM_IOS_ARM64_BINARY'];
    final defaultFile = File(
      'darwin/PDFium.xcframework/ios-arm64/PDFium.framework/PDFium',
    );
    final targetFile = envPath != null && envPath.isNotEmpty
        ? File(envPath)
        : defaultFile;

    if (!targetFile.existsSync()) {
      if (envPath != null && envPath.isNotEmpty) {
        fail('PDFIUM_IOS_ARM64_BINARY points to a missing file: $envPath');
      }
      return;
    }

    final report = verifyMachOArm64Isa(targetFile.readAsBytesSync());
    expect(
      report.violations,
      isEmpty,
      reason:
          'Found post-ARMv8.0-A instructions in ${targetFile.path} '
          '(minos=${report.minos}, sdk=${report.sdk}):\n${report.violations.take(10).join('\n')}',
    );
  });
}
