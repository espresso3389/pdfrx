part of 'pdf_structure.dart';

// Standard structure types in ISO 32000-1, tables 333-340.
const _standardRoles = {
  'Document',
  'Part',
  'Art',
  'Sect',
  'Div',
  'BlockQuote',
  'Caption',
  'TOC',
  'TOCI',
  'Index',
  'NonStruct',
  'Private',
  'P',
  'H',
  'H1',
  'H2',
  'H3',
  'H4',
  'H5',
  'H6',
  'L',
  'LI',
  'Lbl',
  'LBody',
  'Table',
  'TR',
  'TH',
  'TD',
  'THead',
  'TBody',
  'TFoot',
  'Span',
  'Quote',
  'Note',
  'Reference',
  'BibEntry',
  'Code',
  'Link',
  'Annot',
  'Ruby',
  'RB',
  'RT',
  'RP',
  'Warichu',
  'WT',
  'WP',
  'Figure',
  'Formula',
  'Form',
};

/// Internal snapshot decoder shared by native PDFium and its Web worker.
PdfPageStructTree? resolvePdfiumStructure(
  Map<Object?, dynamic> snapshot,
  PdfStructDetail detail,
  int pageNumber,
  double left,
  double bottom,
) {
  final roots = snapshot['roots'] as List?;
  if (roots == null) return null;
  // Each object records its enclosing Form's index (-1 for the page) and local MCID.
  final objects = snapshot['objects'] as List;
  final scopes = <int, int>{};
  final ambiguous = <int>{};
  if (detail != PdfStructDetail.hierarchy) {
    // PDFium omits the stream identity of each reference. An empty marked
    // sequence leaves no page object, so object-side collisions alone miss it.
    final referenced = <int>{};
    void visit(dynamic child) {
      if (child is int) {
        if (child >= 0 && !referenced.add(child)) ambiguous.add(child);
      } else {
        (child['children'] as List).forEach(visit);
      }
    }

    roots.forEach(visit);
  }
  final effective = <int>[];
  final unavailable = <int>{};
  for (final object in objects.cast<List>()) {
    final parent = object[0] as int;
    final id = object[1] as int;
    final inherited = parent < 0 ? -1 : effective[parent];
    if (id >= 0) {
      if (scopes.putIfAbsent(id, () => parent) != parent) ambiguous.add(id);
      // Do not publish a partial label for an outer mark with separately marked descendants.
      if (inherited >= 0 && id != inherited) unavailable.add(inherited);
    }
    effective.add(id < 0 ? inherited : id);
  }
  final chars = snapshot['chars'] as List;
  final runs = <int, List<PdfStructRun>>{};
  int? currentId;
  var start = 0, end = 0;
  final gap = StringBuffer();
  var text = StringBuffer();
  var boxes = <PdfRect>[];
  var hasGeometry = false;

  void finish() {
    if (currentId == null) return;
    (runs[currentId!] ??= []).add(PdfStructRun._(text.toString(), hasGeometry ? boxes : null, start, end));
    currentId = null;
  }

  for (var i = 0; i < chars.length; i++) {
    final c = chars[i] as List;
    final index = c[0] as int;
    final id = index < 0 ? -1 : effective[index];
    final character = String.fromCharCode(c[1] as int);
    if (id < 0 && c[2] == true && character.trim().isEmpty) {
      gap.write(character);
      continue;
    }
    final rect = c[3] as List?;
    final knownBox = rect != null;
    final sameSlot = id >= 0 && id == currentId;
    // A later unavailable box must not discard an earlier, known navigation target.
    if (sameSlot) {
      text.write(gap);
      end = i;
    }
    if (!sameSlot || knownBox != hasGeometry) {
      finish();
      if (id >= 0) {
        currentId = id;
        start = i;
        text = StringBuffer();
        boxes = [];
        hasGeometry = knownBox;
      }
    }
    gap.clear();
    if (currentId == null) continue;
    text.write(character);
    end = i + 1;
    if (rect != null) {
      final box = PdfRect(
        (rect[0] as num).toDouble() - left,
        (rect[1] as num).toDouble() - bottom,
        (rect[2] as num).toDouble() - left,
        (rect[3] as num).toDouble() - bottom,
      );
      if (box.isNotEmpty) boxes.add(box);
    }
  }
  finish();

  PdfStructNode node(dynamic raw) {
    if (raw is int) {
      final PdfStructContentResult result;
      if (detail == PdfStructDetail.hierarchy) {
        result = const PdfStructNotRequested();
      } else if (ambiguous.contains(raw)) {
        result = const PdfStructUnresolved(PdfStructUnresolvedReason.ambiguousScope);
      } else if (!scopes.containsKey(raw) || unavailable.contains(raw)) {
        result = const PdfStructUnresolved(PdfStructUnresolvedReason.unavailable);
      } else {
        result = PdfStructResolved(runs[raw] ?? const []);
      }
      return PdfStructContent(result, markedContentId: raw < 0 ? null : raw);
    }
    final m = raw as Map;
    final type = m['type'] as String;
    return PdfStructElement(
      type,
      (m['children'] as List).map(node),
      standardType: _standardRoles.contains(type) ? type : null,
      actualText: m['actualText'] as String?,
      altText: m['altText'] as String?,
      language: m['language'] as String?,
    );
  }

  return PdfPageStructTree(pageNumber, roots.map(node).cast<PdfStructElement>());
}
