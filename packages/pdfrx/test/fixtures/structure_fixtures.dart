import 'dart:convert';
import 'dart:typed_data';

String stream(String attrs, String data) =>
    '<< $attrs /Length ${ascii.encode(data).length} >>\nstream\n$data\nendstream';
Uint8List _pdf(List<String> objects) {
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[];
  for (final (i, o) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n$o\nendobj\n');
  }
  final start = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final pos in offsets) {
    pdf.write('${pos.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\nstartxref\n$start\n%%EOF\n');
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}

Map<String, Uint8List> structureFixtures() {
  final fixtures = <String, Uint8List>{};
  const font = '/Font << /F 5 0 R >>';
  const mcr = '<< /Type /MCR /Pg 3 0 R /Stm 10 0 R /MCID 0 >>';
  String element(String tag, String kids, {int parent = 11}) =>
      '<< /Type /StructElem /S /$tag /P $parent 0 R /Pg 3 0 R /K $kids >>';
  String run(int id, String word, int y) => '/Span <</MCID $id>> BDC BT /F 16 Tf 48 $y Td ($word) Tj ET EMC';
  String form(String data, String resources, [String extra = '']) =>
      stream('/Type /XObject /Subtype /Form /BBox [0 0 600 120] /Resources << $resources >> $extra', data);
  void build(
    String name,
    String content,
    String firstElement,
    String secondElement,
    String parents,
    String formObject,
    List<String> extra, {
    String documentChildren = '[7 0 R 8 0 R]',
    String roleMap = '',
  }) {
    fixtures[name] = _pdf([
      '<< /Type /Catalog /Pages 2 0 R /MarkInfo << /Marked true >> /StructTreeRoot 6 0 R >>',
      '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] /Resources << $font /XObject << /Fm 10 0 R >> >> /Contents 4 0 R /StructParents 0 >>',
      stream('', content),
      '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
      '<< /Type /StructTreeRoot /K 11 0 R /ParentTree 9 0 R $roleMap >>',
      firstElement,
      secondElement,
      '<< /Nums [$parents] >>',
      formObject,
      element('Document', documentChildren, parent: 6),
      ...extra,
    ]);
  }

  final base = run(0, 'PAGE', 700);
  final inner = form(run(0, 'FORM', 10), font, '/StructParents 1');
  build(
    'mixed',
    '$base q 1 0 0 1 20 500 cm /Fm Do Q',
    element('H1', '[0 $mcr]'),
    'null',
    '0 [7 0 R] 1 [7 0 R]',
    inner,
    [],
    documentChildren: '7 0 R',
  );
  build(
    'invoked',
    '$base /Span <</MCID 1>> BDC q 1 0 0 1 20 500 cm /Fm Do Q EMC /Span <</MCID 2>> BDC q 1 0 0 1 20 300 cm /Fm Do Q EMC',
    element('H1', '0'),
    element('H2', '[1 2]'),
    '0 [7 0 R 8 0 R 8 0 R]',
    form('/Inner Do', '/XObject << /Inner 12 0 R >>'),
    [form('BT /F 16 Tf 48 10 Td (FORM) Tj ET', font)],
  );
  build(
    'order',
    [run(0, 'Three', 700), run(1, 'Body', 665), run(2, 'Two', 630), run(3, 'One', 600)].join('\n'),
    element('H1', '[3 12 0 R 0]'),
    element('P', '1'),
    '0 [7 0 R 8 0 R 12 0 R 7 0 R]',
    form('', font),
    [element('Span', '2', parent: 7)],
  );

  build(
    'mixedreverse',
    '$base q 1 0 0 1 20 500 cm /Fm Do Q',
    element('H1', '[$mcr 0]'),
    'null',
    '0 [7 0 R] 1 [7 0 R]',
    inner,
    [],
    documentChildren: '7 0 R',
  );
  build(
    'single',
    '/H1 <</MCID 0>> BDC BT /F 16 Tf 48 700 Td (Three) Tj ET BT /F 16 Tf 48 600 Td (One) Tj ET EMC',
    element('H1', '0'),
    'null',
    '0 [7 0 R]',
    form('', font),
    [],
    documentChildren: '7 0 R',
  );
  build(
    'partial',
    '${run(1, 'Known', 750)} $base q 1 0 0 1 20 500 cm /Fm Do Q',
    '<< /Type /StructElem /S /H1 /P 11 0 R /Pg 3 0 R /K [1 0 $mcr] /ActualText (Accessible label) /Lang (en) /Alt (Summary) >>',
    'null',
    '0 [7 0 R 7 0 R] 1 [7 0 R]',
    inner,
    [],
    documentChildren: '7 0 R',
  );
  build(
    'role',
    run(0, 'Title', 700),
    element('ChapterTitle', '0'),
    'null',
    '0 [7 0 R]',
    form('', font),
    [],
    documentChildren: '7 0 R',
    roleMap: '/RoleMap << /ChapterTitle /H2 >>',
  );
  build(
    'emptyFormReference',
    '$base q 1 0 0 1 20 500 cm /Fm Do Q',
    element('H1', '[0 $mcr]'),
    'null',
    '0 [7 0 R] 1 [7 0 R]',
    form('/Span <</MCID 0>> BDC EMC', font, '/StructParents 1'),
    [],
    documentChildren: '7 0 R',
  );
  build(
    'missingFirst',
    run(0, 'Known', 700),
    element('H1', '[1 0]'),
    'null',
    '0 [7 0 R 7 0 R]',
    form('', font),
    [],
    documentChildren: '7 0 R',
  );
  build(
    'nonText',
    '/Figure <</MCID 0>> BDC 0 0 25 25 re f EMC',
    element('Figure', '0'),
    'null',
    '0 [7 0 R]',
    form('', font),
    [],
    documentChildren: '7 0 R',
  );
  fixtures['untagged'] = _pdf([
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Count 1 /Kids [3 0 R] >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << >> >>',
  ]);
  String page(int contents, int parentKey) =>
      '<< /Type /Page /Parent 2 0 R /MediaBox [20 30 620 830] /Resources << $font >> '
      '/Contents $contents 0 R /StructParents $parentKey >>';
  fixtures['twoPages'] = _pdf([
    '<< /Type /Catalog /Pages 2 0 R /MarkInfo << /Marked true >> /StructTreeRoot 6 0 R >>',
    '<< /Type /Pages /Count 2 /Kids [3 0 R 4 0 R] >>',
    page(7, 0),
    page(8, 1),
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
    '<< /Type /StructTreeRoot /K 9 0 R /ParentTree << /Nums [0 [10 0 R] 1 [11 0 R]] >> >>',
    stream('', run(0, 'First', 700)),
    stream('', run(0, 'Next', 600)),
    '<< /Type /StructElem /S /Document /P 6 0 R /K [10 0 R 11 0 R] >>',
    '<< /Type /StructElem /S /H1 /P 9 0 R /Pg 3 0 R /K 0 >>',
    '<< /Type /StructElem /S /H2 /P 9 0 R /Pg 4 0 R /K 0 >>',
  ]);
  return fixtures;
}
