import 'dart:io';
import 'dart:typed_data';

/// Mach-O magic constants.
const _mhMagic64 = 0xFEEDFACF;
const _fatMagic = 0xCAFEBABE;
const _fatCigam = 0xBEBAFECA;

/// Mach-O CPU type constants.
const _cpuTypeArm64 = 0x0100000C;

/// Mach-O load command constants.
const _lcSegment64 = 0x19;
const _lcBuildVersion = 0x32;

/// Mach-O section attribute flags indicating executable instructions.
const _sAttrPureInstructions = 0x80000000;
const _sAttrSomeInstructions = 0x00000400;

/// A single disallowed ARM64 instruction found in an executable section.
class Arm64IsaViolation {
  const Arm64IsaViolation({
    required this.sectionName,
    required this.vmAddress,
    required this.fileOffset,
    required this.instruction,
    required this.mnemonic,
    required this.requiredFeature,
  });

  /// Section name (e.g. `__TEXT,__text`).
  final String sectionName;

  /// Virtual memory address of the instruction within the Mach-O slice.
  final int vmAddress;

  /// File byte offset of the instruction within the Mach-O slice.
  final int fileOffset;

  /// Raw 32-bit little-endian ARM64 instruction word.
  final int instruction;

  /// Human-readable instruction family/mnemonic (e.g. `ldaprb`, `ldadd`).
  final String mnemonic;

  /// ARMv8 architectural feature required by the instruction.
  final String requiredFeature;

  @override
  String toString() {
    final addrHex = vmAddress.toRadixString(16).padLeft(8, '0');
    final insnHex = instruction.toRadixString(16).padLeft(8, '0');
    return '0x$addrHex ($sectionName): 0x$insnHex $mnemonic [$requiredFeature]';
  }
}

/// Summary of an ARM64 Mach-O ISA verification pass.
class MachOArm64IsaReport {
  const MachOArm64IsaReport({
    required this.minos,
    required this.sdk,
    required this.scannedInstructions,
    required this.violations,
  });

  /// Minimum OS version from `LC_BUILD_VERSION`, if present (e.g. `17.0.0`).
  final String? minos;

  /// SDK version from `LC_BUILD_VERSION`, if present (e.g. `26.0.0`).
  final String? sdk;

  /// Total number of 32-bit instructions scanned across executable sections.
  final int scannedInstructions;

  /// Disallowed ARMv8.1+/8.3+ instructions found in executable sections.
  final List<Arm64IsaViolation> violations;

  bool get isCompatibleWithArmv80 => violations.isEmpty;
}

/// Classifies a 32-bit ARM64 instruction word if it requires a post-ARMv8.0-A
/// feature unsupported on Apple A9/A10/A11 devices (such as `FEAT_LSE` or
/// `FEAT_LRCPC`, which caused `EXC_BAD_INSTRUCTION` in pdfrx #591 and #651).
///
/// Returns `null` for ARMv8.0-A compatible instructions.
({String mnemonic, String feature})? classifyDisallowedArm64Instruction(
  int insn,
) {
  // ARMv8.3-A FEAT_LRCPC: LDAPR / LDAPRB / LDAPRH
  // Encoding: size[31:30] 111 0 00 10 1 11111 1100 00 Rn[9:5] Rt[4:0]
  if ((insn & 0x3FFFFC00) == 0x38BFC000) {
    final size = (insn >>> 30) & 0x3;
    final mnemonic = switch (size) {
      0 => 'ldaprb',
      1 => 'ldaprh',
      _ => 'ldapr',
    };
    return (mnemonic: mnemonic, feature: 'ARMv8.3-A FEAT_LRCPC');
  }

  // ARMv8.1-A FEAT_LSE: Atomic memory operations (LDADD/LDCLR/LDEOR/LDSET/
  // LDSMAX/LDSMIN/LDUMAX/LDUMIN/SWP and ST* aliases).
  // Encoding: size[31:30] 111 0 00 A[23] R[22] 1 Rs[20:16] o3[15] opc[14:12] 00 Rn[9:5] Rt[4:0]
  if ((insn & 0x3F200C00) == 0x38200000) {
    final o3 = (insn >>> 15) & 0x1;
    final opc = (insn >>> 12) & 0x7;
    if (o3 == 0) {
      const ops = [
        'ldadd',
        'ldclr',
        'ldeor',
        'ldset',
        'ldsmax',
        'ldsmin',
        'ldumax',
        'ldumin',
      ];
      return (mnemonic: ops[opc], feature: 'ARMv8.1-A FEAT_LSE');
    }
    if (o3 == 1 && opc == 0) {
      return (mnemonic: 'swp', feature: 'ARMv8.1-A FEAT_LSE');
    }
  }

  // ARMv8.1-A FEAT_LSE: CAS / CASB / CASH
  // Encoding: size[31:30] 001000 1 L[22] 1 Rs[20:16] o0[15] 11111 Rn[9:5] Rt[4:0]
  if ((insn & 0x3FA07C00) == 0x08A07C00) {
    return (mnemonic: 'cas', feature: 'ARMv8.1-A FEAT_LSE');
  }

  // ARMv8.1-A FEAT_LSE: CASP
  // Encoding: 0 sz[30] 001000 0 L[22] 1 Rs[20:16] o0[15] 11111 Rn[9:5] Rt[4:0]
  if ((insn & 0xBFA07C00) == 0x08207C00) {
    return (mnemonic: 'casp', feature: 'ARMv8.1-A FEAT_LSE');
  }

  // ARMv8.4-A FEAT_LRCPC2: LDAPUR* / STLUR*
  // Encoding: size[31:30] 011 0 01 0 opc[23:22] 0 imm9[20:12] 00 Rn[9:5] Rt[4:0]
  if ((insn & 0x3F200C00) == 0x19000000) {
    final opc = (insn >>> 22) & 0x3;
    return (
      mnemonic: opc == 0 ? 'stlur' : 'ldapur',
      feature: 'ARMv8.4-A FEAT_LRCPC2',
    );
  }

  // ARMv8.3-A FEAT_JSCVT: FJCVTZS
  // Encoding: 0001 1110 0111 1110 0000 00 Rn[9:5] Rd[4:0]
  if ((insn & 0xFFFFFC00) == 0x1E7E0000) {
    return (mnemonic: 'fjcvtzs', feature: 'ARMv8.3-A FEAT_JSCVT');
  }

  return null;
}

/// Parses a thin or universal (fat) Mach-O binary and verifies that its `arm64`
/// slice contains no post-ARMv8.0-A instructions that crash on Apple A9/A10/A11.
MachOArm64IsaReport verifyMachOArm64Isa(
  Uint8List bytes, {
  int maxViolations = 50,
}) {
  final slice = _extractArm64MachOSlice(bytes);
  final data = ByteData.sublistView(slice);

  if (slice.length < 32) {
    throw const FormatException(
      'Mach-O arm64 slice is truncated (fewer than 32 bytes).',
    );
  }
  final magic = data.getUint32(0, Endian.little);
  if (magic != _mhMagic64) {
    throw FormatException(
      'Expected 64-bit little-endian Mach-O (0xFEEDFACF), got 0x${magic.toRadixString(16)}.',
    );
  }
  final cpuType = data.getUint32(4, Endian.little);
  if (cpuType != _cpuTypeArm64) {
    throw FormatException(
      'Expected ARM64 Mach-O slice (0x0100000C), got 0x${cpuType.toRadixString(16)}.',
    );
  }

  final ncmds = data.getUint32(16, Endian.little);
  final sizeofcmds = data.getUint32(20, Endian.little);
  final commandsEnd = 32 + sizeofcmds;
  if (commandsEnd > slice.length) {
    throw const FormatException(
      'Mach-O load commands extend beyond end of file.',
    );
  }

  String? minos;
  String? sdk;
  var scannedInstructions = 0;
  final violations = <Arm64IsaViolation>[];

  var offset = 32;
  for (var i = 0; i < ncmds; i++) {
    if (offset + 8 > commandsEnd) {
      throw const FormatException('Truncated Mach-O load command header.');
    }
    final cmd = data.getUint32(offset, Endian.little);
    final cmdsize = data.getUint32(offset + 4, Endian.little);
    if (cmdsize < 8 || offset + cmdsize > commandsEnd) {
      throw FormatException(
        'Invalid Mach-O load command size $cmdsize at offset $offset.',
      );
    }

    if (cmd == _lcBuildVersion && cmdsize >= 24) {
      minos = _formatPackedVersion(data.getUint32(offset + 12, Endian.little));
      sdk = _formatPackedVersion(data.getUint32(offset + 16, Endian.little));
    } else if (cmd == _lcSegment64 && cmdsize >= 72) {
      final nsects = data.getUint32(offset + 64, Endian.little);
      var sectOffset = offset + 72;
      for (var s = 0; s < nsects; s++) {
        if (sectOffset + 80 > offset + cmdsize) {
          throw const FormatException('Truncated Mach-O section_64 header.');
        }
        final sectName = _readFixedString(slice, sectOffset, 16);
        final segName = _readFixedString(slice, sectOffset + 16, 16);
        final vmAddr = data.getUint64(sectOffset + 32, Endian.little);
        final size = data.getUint64(sectOffset + 40, Endian.little);
        final fileOff = data.getUint32(sectOffset + 48, Endian.little);
        final flags = data.getUint32(sectOffset + 64, Endian.little);

        final isExecutable =
            (flags & (_sAttrPureInstructions | _sAttrSomeInstructions)) != 0 ||
            (segName == '__TEXT' && sectName == '__text');
        if (isExecutable && size > 0) {
          if (fileOff + size > slice.length) {
            throw FormatException(
              'Section $segName,$sectName extends beyond end of file.',
            );
          }
          final sectionLabel = '$segName,$sectName';
          final insnCount = size ~/ 4;
          scannedInstructions += insnCount;
          for (var j = 0; j < insnCount; j++) {
            final bytePos = fileOff + j * 4;
            final insn = data.getUint32(bytePos, Endian.little);
            final hit = classifyDisallowedArm64Instruction(insn);
            if (hit != null && violations.length < maxViolations) {
              violations.add(
                Arm64IsaViolation(
                  sectionName: sectionLabel,
                  vmAddress: vmAddr + j * 4,
                  fileOffset: bytePos,
                  instruction: insn,
                  mnemonic: hit.mnemonic,
                  requiredFeature: hit.feature,
                ),
              );
            }
          }
        }
        sectOffset += 80;
      }
    }

    offset += cmdsize;
  }

  if (scannedInstructions == 0) {
    throw const FormatException(
      'No executable instructions were found in the Mach-O arm64 slice.',
    );
  }

  return MachOArm64IsaReport(
    minos: minos,
    sdk: sdk,
    scannedInstructions: scannedInstructions,
    violations: violations,
  );
}

Uint8List _extractArm64MachOSlice(Uint8List bytes) {
  if (bytes.length < 8) {
    throw const FormatException('Input is too small to be a Mach-O binary.');
  }
  final data = ByteData.sublistView(bytes);
  final magicBE = data.getUint32(0, Endian.big);
  final magicLE = data.getUint32(0, Endian.little);

  if (magicLE == _mhMagic64) {
    return bytes;
  }
  if (magicBE == _fatMagic || magicBE == _fatCigam) {
    final endian = magicBE == _fatMagic ? Endian.big : Endian.little;
    final nfatArch = data.getUint32(4, endian);
    var offset = 8;
    for (var i = 0; i < nfatArch; i++) {
      if (offset + 20 > bytes.length) {
        throw const FormatException('Truncated Mach-O fat_arch header.');
      }
      final cpuType = data.getUint32(offset, endian);
      final sliceOffset = data.getUint32(offset + 8, endian);
      final sliceSize = data.getUint32(offset + 12, endian);
      if (cpuType == _cpuTypeArm64) {
        if (sliceOffset + sliceSize > bytes.length) {
          throw const FormatException(
            'ARM64 fat slice extends beyond end of file.',
          );
        }
        return Uint8List.sublistView(
          bytes,
          sliceOffset,
          sliceOffset + sliceSize,
        );
      }
      offset += 20;
    }
    throw const FormatException(
      'Universal Mach-O binary does not contain an arm64 slice.',
    );
  }
  throw FormatException(
    'Unsupported Mach-O magic: 0x${magicLE.toRadixString(16)}.',
  );
}

String _formatPackedVersion(int packed) {
  final major = (packed >>> 16) & 0xFFFF;
  final minor = (packed >>> 8) & 0xFF;
  final patch = packed & 0xFF;
  return '$major.$minor.$patch';
}

String _readFixedString(Uint8List bytes, int start, int length) {
  var end = start;
  final limit = start + length;
  while (end < limit && bytes[end] != 0) {
    end++;
  }
  return String.fromCharCodes(bytes, start, end);
}

void main(List<String> args) {
  if (args.isEmpty) {
    stderr.writeln(
      'Usage: dart run tool/verify_ios_arm64_isa.dart <path-to-macho-binary> [...]',
    );
    exitCode = 64;
    return;
  }

  var failed = false;
  for (final path in args) {
    final file = File(path);
    if (!file.existsSync()) {
      stderr.writeln('ERROR: Binary not found: $path');
      failed = true;
      continue;
    }

    final report = verifyMachOArm64Isa(file.readAsBytesSync());
    stdout.writeln(
      'Checked $path: ${report.scannedInstructions} instructions scanned '
      '(minos=${report.minos ?? 'unknown'}, sdk=${report.sdk ?? 'unknown'}), '
      '${report.violations.length} disallowed ARMv8.1+/8.3+ instruction(s).',
    );
    if (!report.isCompatibleWithArmv80) {
      failed = true;
      stderr.writeln(
        'ERROR: $path contains post-ARMv8.0-A instructions that crash with EXC_BAD_INSTRUCTION '
        'on Apple A9/A10/A11 devices (see pdfrx #591 and #651):',
      );
      for (final v in report.violations.take(10)) {
        stderr.writeln('  $v');
      }
      if (report.violations.length > 10) {
        stderr.writeln(
          '  ... and at least ${report.violations.length - 10} more',
        );
      }
    }
  }

  if (failed) {
    exitCode = 1;
  }
}
