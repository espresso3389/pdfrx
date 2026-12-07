import 'dart:math' as math;

import 'package:file_selector/file_selector.dart' as fs;
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import 'password_dialog.dart';

void main() => runApp(const MaterialApp(title: 'PDF structure explorer', home: StructureExplorer()));

class StructureExplorer extends StatefulWidget {
  const StructureExplorer({super.key});

  @override
  State<StructureExplorer> createState() => _StructureExplorerState();
}

class _StructureExplorerState extends State<StructureExplorer> {
  PdfDocumentRef? source;
  String name = '';
  int pageNumber = 1;
  int openCount = 0;
  bool opening = false;

  Future<void> openFile() async {
    setState(() => opening = true);
    try {
      final file = await fs.openFile(
        acceptedTypeGroups: const [
          fs.XTypeGroup(
            label: 'PDF',
            extensions: ['pdf'],
            mimeTypes: ['application/pdf'],
            uniformTypeIdentifiers: ['com.adobe.pdf'],
          ),
        ],
      );
      if (file == null || !mounted) return;
      Future<String?> password() async => mounted ? passwordDialog(context) : null;
      final next = kIsWeb
          ? PdfDocumentRefData(
              await file.readAsBytes(),
              sourceName: '${++openCount}/${file.name}',
              passwordProvider: password,
              useProgressiveLoading: false,
            )
          : PdfDocumentRefFile(file.path, passwordProvider: password, useProgressiveLoading: false);
      if (!mounted) return;
      setState(() {
        source = next;
        name = file.name;
        pageNumber = 1;
      });
    } catch (error) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not open PDF: $error')));
    } finally {
      if (mounted) setState(() => opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final documentRef = source;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Structure explorer'),
        actions: [
          if (documentRef != null)
            TextButton.icon(
              onPressed: opening ? null : openFile,
              icon: const Icon(Icons.folder_open),
              label: const Text('Open PDF'),
            ),
        ],
      ),
      body: documentRef == null
          ? Center(
              child: FilledButton.icon(
                onPressed: opening ? null : openFile,
                icon: const Icon(Icons.folder_open),
                label: const Text('Open PDF'),
              ),
            )
          : PdfDocumentViewBuilder(
              documentRef: documentRef,
              loadingBuilder: (_) => const Center(child: CircularProgressIndicator()),
              errorBuilder: (_, error, _) => Center(child: Text('Could not load $name: $error')),
              builder: (context, document) {
                if (document == null || document.pages.isEmpty) return const Center(child: Text('No pages'));
                return Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Row(
                        children: [
                          Expanded(child: Text(name, overflow: TextOverflow.ellipsis)),
                          IconButton(
                            tooltip: 'Previous page',
                            onPressed: pageNumber > 1 ? () => setState(() => pageNumber--) : null,
                            icon: const Icon(Icons.chevron_left),
                          ),
                          Text('Page $pageNumber of ${document.pages.length}'),
                          IconButton(
                            tooltip: 'Next page',
                            onPressed: pageNumber < document.pages.length ? () => setState(() => pageNumber++) : null,
                            icon: const Icon(Icons.chevron_right),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: _PageInspector(
                        key: ObjectKey(document.pages[pageNumber - 1]),
                        page: document.pages[pageNumber - 1],
                      ),
                    ),
                  ],
                );
              },
            ),
    );
  }
}

Iterable<PdfStructRun> _runs(PdfStructNode node) sync* {
  switch (node) {
    case PdfStructElement():
      for (final child in node.children) {
        yield* _runs(child);
      }
    case PdfStructContent(result: PdfStructResolved(:final runs)):
      yield* runs;
    case PdfStructContent():
      break;
  }
}

String _label(PdfStructNode node) => switch (node) {
  PdfStructElement(:final type) => type.isEmpty ? 'Unknown tag' : type,
  PdfStructContent(:final markedContentId) => markedContentId == null ? 'Content' : 'MCID $markedContentId',
};

String _description(PdfStructNode node) => switch (node) {
  PdfStructElement() => node.actualText ?? node.displayText ?? node.altText ?? '',
  PdfStructContent(result: PdfStructResolved(:final runs)) =>
    runs.isEmpty ? 'No extractable text' : runs.map((run) => run.text).join(),
  PdfStructContent(result: PdfStructUnresolved(:final reason)) =>
    reason == PdfStructUnresolvedReason.ambiguousScope ? 'Ambiguous stream reference' : 'Content unavailable',
  PdfStructContent() => 'Content not requested',
};

class _PageInspector extends StatefulWidget {
  const _PageInspector({super.key, required this.page});
  final PdfPage page;

  @override
  State<_PageInspector> createState() => _PageInspectorState();
}

class _PageInspectorState extends State<_PageInspector> {
  late final structure = widget.page.loadStructTree().then((tree) {
    if (tree != null) expanded.addAll(tree.roots);
    return tree;
  });
  final expanded = <PdfStructElement>{};
  final scroll = ScrollController();
  PdfStructNode? selection;
  List<PdfRect> highlights = const [];
  static const rowHeight = 44.0;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  Iterable<(PdfStructNode, int)> visible(Iterable<PdfStructNode> nodes, [int depth = 0]) sync* {
    for (final node in nodes) {
      yield (node, depth);
      if (node is PdfStructElement && expanded.contains(node)) yield* visible(node.children, depth + 1);
    }
  }

  void select(PdfStructNode node) {
    selection = node;
    highlights = [for (final run in _runs(node)) ...?run.rects];
  }

  // Find the content slot under the pointer and expand its ancestor chain.
  void pick(PdfPageStructTree tree, Offset point, Size size) {
    final path = <PdfStructElement>[];
    PdfStructContent? hit(PdfStructNode node) {
      if (node is PdfStructElement) {
        path.add(node);
        for (final child in node.children) {
          final match = hit(child);
          if (match != null) return match;
        }
        path.removeLast();
      } else if (node is PdfStructContent) {
        for (final run in _runs(node)) {
          for (final rect in run.rects ?? const <PdfRect>[]) {
            if (rect.toRect(page: widget.page, scaledPageSize: size).contains(point)) return node;
          }
        }
      }
      return null;
    }

    for (final root in tree.roots) {
      final match = hit(root);
      if (match == null) continue;
      setState(() {
        expanded.addAll(path);
        select(match);
      });
      final index = visible(tree.roots).toList().indexWhere((row) => row.$1 == match);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scroll.hasClients) scroll.jumpTo(math.min(index * rowHeight, scroll.position.maxScrollExtent));
      });
      break;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<PdfPageStructTree?>(
    future: structure,
    builder: (context, snapshot) {
      final tree = snapshot.data;
      final preview = ColoredBox(
        color: Theme.of(context).colorScheme.surfaceContainerHigh,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: PdfPageView(
            document: widget.page.document,
            pageNumber: widget.page.pageNumber,
            decorationBuilder: (_, pageSize, page, image) => Center(
              child: AspectRatio(
                aspectRatio: pageSize.aspectRatio,
                child: LayoutBuilder(
                  builder: (_, constraints) => GestureDetector(
                    // This gesture needs a pointer position. The tree exposes the same slots to accessibility tools.
                    excludeFromSemantics: true,
                    onTapUp: tree == null ? null : (event) => pick(tree, event.localPosition, constraints.biggest),
                    child: ColoredBox(
                      color: Colors.white,
                      child: CustomPaint(
                        foregroundPainter: _Highlights(page, highlights),
                        child: SizedBox.expand(child: image),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      Widget panel;
      if (snapshot.hasError) {
        panel = Center(child: Text('Could not read page structure: ${snapshot.error}'));
      } else if (snapshot.connectionState != ConnectionState.done) {
        panel = const Center(child: CircularProgressIndicator());
      } else if (tree == null || tree.roots.isEmpty) {
        panel = const Center(child: Text('No tagged structure on this page.'));
      } else {
        final rows = visible(tree.roots).toList();
        panel = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text('Structure tree', style: Theme.of(context).textTheme.titleMedium),
            ),
            Expanded(
              child: ListView.builder(
                controller: scroll,
                itemCount: rows.length,
                itemExtent: rowHeight,
                itemBuilder: (context, index) {
                  final (node, depth) = rows[index];
                  final canExpand = node is PdfStructElement && node.children.isNotEmpty;
                  return ColoredBox(
                    color: selection == node ? Theme.of(context).colorScheme.secondaryContainer : Colors.transparent,
                    child: Padding(
                      padding: EdgeInsets.only(left: math.min(depth, 8) * 12.0),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 40,
                            child: canExpand
                                ? IconButton(
                                    tooltip: '${expanded.contains(node) ? 'Collapse' : 'Expand'} ${_label(node)}',
                                    icon: Icon(expanded.contains(node) ? Icons.expand_more : Icons.chevron_right),
                                    onPressed: () => setState(() {
                                      if (!expanded.remove(node)) expanded.add(node);
                                    }),
                                  )
                                : null,
                          ),
                          Expanded(
                            child: InkWell(
                              onTap: () => setState(() => select(node)),
                              child: Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      _label(node),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: const TextStyle(fontWeight: FontWeight.bold),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(_description(node), maxLines: 1, overflow: TextOverflow.ellipsis),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            if (selection case final node?) ...[
              const Divider(height: 1),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 104),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(12),
                  child: SelectableText(
                    [
                      _label(node),
                      if (node is PdfStructElement) ...[
                        if (node.displayText case final text? when text.isNotEmpty) text,
                        if (node.actualText case final text?) 'ActualText: $text',
                        if (node.altText case final alt?) 'Alt: $alt',
                        if (node.language case final lang?) 'Language: $lang',
                        if (node.displayText == null) 'Contains unresolved content',
                      ] else
                        _description(node),
                      if (highlights.isEmpty) 'No resolved text bounds',
                    ].join('\n'),
                  ),
                ),
              ),
            ],
          ],
        );
      }
      return LayoutBuilder(
        builder: (_, constraints) => Flex(
          direction: constraints.maxWidth >= 720 ? Axis.horizontal : Axis.vertical,
          children: [
            Expanded(flex: 3, child: preview),
            Expanded(flex: 2, child: panel),
          ],
        ),
      );
    },
  );
}

class _Highlights extends CustomPainter {
  const _Highlights(this.page, this.rects);
  final PdfPage page;
  final List<PdfRect> rects;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x6654A4F3);
    for (final rect in rects) {
      canvas.drawRect(rect.toRect(page: page, scaledPageSize: size), paint);
    }
  }

  @override
  bool shouldRepaint(_Highlights oldDelegate) => page != oldDelegate.page || rects != oldDelegate.rects;
}
