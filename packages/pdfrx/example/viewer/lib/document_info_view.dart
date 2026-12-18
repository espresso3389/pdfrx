import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Displays document metadata, [PdfPermissions], and the Tagged PDF logical
/// structure tree ([PdfPageStructure.loadStructTree]) for the current page.
class DocumentInfoView extends StatefulWidget {
  const DocumentInfoView({
    required this.documentRef,
    required this.controller,
    required this.currentPageNumber,
    required this.isModified,
    super.key,
  });

  final PdfDocumentRef? documentRef;
  final PdfViewerController controller;
  final int currentPageNumber;
  final bool isModified;

  @override
  State<DocumentInfoView> createState() => _DocumentInfoViewState();
}

class _DocumentInfoViewState extends State<DocumentInfoView> {
  Future<PdfPageStructTree?>? _structFuture;
  Object? _loadedPageIdentity;

  void _ensureStructTreeLoaded(PdfPage? page) {
    if (page == null) {
      _loadedPageIdentity = null;
      _structFuture = null;
      return;
    }
    if (identical(_loadedPageIdentity, page)) return;
    _loadedPageIdentity = page;
    _structFuture = _loadStructTreeSafely(page);
  }

  Future<PdfPageStructTree?> _loadStructTreeSafely(PdfPage page) async {
    try {
      final loaded = await page.ensureLoaded();
      return await loaded.loadStructTree(detail: PdfStructDetail.text);
    } catch (_) {
      return null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final docRef = widget.documentRef;
    if (docRef == null) {
      return _emptyState(context, Icons.info_outline, 'No document loaded');
    }

    return PdfDocumentViewBuilder(
      documentRef: docRef,
      builder: (context, document) {
        if (document == null) {
          return const Center(child: CircularProgressIndicator());
        }
        final pageCount = document.pages.length;
        final safePageIndex = pageCount > 0 ? (widget.currentPageNumber - 1).clamp(0, pageCount - 1) : -1;
        final currentPage = safePageIndex >= 0 ? document.pages[safePageIndex] : null;
        _ensureStructTreeLoaded(currentPage);

        final theme = Theme.of(context);
        final colorScheme = theme.colorScheme;
        final permissions = document.permissions;

        return ListView(
          padding: const EdgeInsets.all(12),
          children: [
            _SectionCard(
              title: 'Document',
              icon: Icons.description_outlined,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _InfoRow(label: 'Source', value: _shortName(document.sourceName)),
                  _InfoRow(label: 'Pages', value: '$pageCount'),
                  _InfoRow(label: 'Encrypted', value: document.isEncrypted ? 'Yes' : 'No'),
                  _InfoRow(label: 'State', value: widget.isModified ? 'Modified (unsaved)' : 'Clean'),
                  if (currentPage != null) ...[
                    const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider()),
                    _InfoRow(
                      label: 'Page ${currentPage.pageNumber} size',
                      value:
                          '${currentPage.width.toStringAsFixed(0)} × ${currentPage.height.toStringAsFixed(0)} pt '
                          '(${(currentPage.width * 25.4 / 72).toStringAsFixed(0)} × '
                          '${(currentPage.height * 25.4 / 72).toStringAsFixed(0)} mm)',
                    ),
                    _InfoRow(label: 'Rotation', value: '${currentPage.rotation.index * 90}°'),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 10),
            _SectionCard(
              title: 'Permissions',
              icon: Icons.verified_user_outlined,
              child: permissions == null
                  ? Text(
                      'Unrestricted (no security handler)',
                      style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    )
                  : Wrap(
                      spacing: 6,
                      runSpacing: 6,
                      children: [
                        _PermissionChip(label: 'Copy', allowed: permissions.allowsCopying),
                        _PermissionChip(label: 'Print', allowed: permissions.allowsPrinting),
                        _PermissionChip(label: 'Assemble', allowed: permissions.allowsDocumentAssembly),
                        _PermissionChip(label: 'Annotate', allowed: permissions.allowsModifyAnnotations),
                      ],
                    ),
            ),
            const SizedBox(height: 10),
            _SectionCard(
              title: 'Tagged Structure (Page ${currentPage?.pageNumber ?? '-'})',
              icon: Icons.account_tree_outlined,
              child: FutureBuilder<PdfPageStructTree?>(
                future: _structFuture,
                builder: (context, snapshot) {
                  if (snapshot.connectionState == ConnectionState.waiting) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Center(
                        child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                      ),
                    );
                  }
                  final tree = snapshot.data;
                  if (tree == null || tree.roots.isEmpty) {
                    return Text(
                      'No tagged PDF structure tree on this page.',
                      style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                    );
                  }
                  final headings = tree.headings.toList();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (headings.isNotEmpty) ...[
                        Text(
                          'Headings (${headings.length})',
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(height: 4),
                        for (final h in headings.take(12))
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                _TagBadge(tag: h.standardType ?? h.type),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    _extractElementPreview(h),
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.bodySmall,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Divider()),
                      ],
                      Text(
                        'Logical Tree',
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: colorScheme.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 4),
                      for (final root in tree.roots.take(24)) _StructElementTile(element: root, depth: 0),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  static String _shortName(String sourceName) {
    final cleaned = sourceName.replaceFirst('web-open-file%', '');
    final parts = cleaned.split(RegExp(r'[\\/]'));
    return parts.isEmpty ? cleaned : parts.last;
  }

  static String _extractElementPreview(PdfStructElement element) {
    if (element.actualText != null && element.actualText!.trim().isNotEmpty) {
      return element.actualText!.trim();
    }
    if (element.altText != null && element.altText!.trim().isNotEmpty) {
      return element.altText!.trim();
    }
    final text = element.displayText ?? '';
    return text.isEmpty ? '(empty)' : text;
  }

  Widget _emptyState(BuildContext context, IconData icon, String message) {
    final colorScheme = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 36, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.5)),
          const SizedBox(height: 8),
          Text(message, style: TextStyle(color: colorScheme.onSurfaceVariant)),
        ],
      ),
    );
  }
}

class _SectionCard extends StatelessWidget {
  const _SectionCard({required this.title, required this.icon, required this.child});

  final String title;
  final IconData icon;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: colorScheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(icon, size: 16, color: colorScheme.primary),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelLarge?.copyWith(fontWeight: FontWeight.w600),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          child,
        ],
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 84,
            child: Text(label, style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w500),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );
  }
}

class _PermissionChip extends StatelessWidget {
  const _PermissionChip({required this.label, required this.allowed});
  final String label;
  final bool allowed;

  @override
  Widget build(BuildContext context) {
    final color = allowed ? Colors.green : Colors.redAccent;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(allowed ? Icons.check_circle_outline : Icons.block, size: 13, color: color),
          const SizedBox(width: 4),
          Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(color: color, fontWeight: FontWeight.w600),
          ),
        ],
      ),
    );
  }
}

class _TagBadge extends StatelessWidget {
  const _TagBadge({required this.tag});
  final String tag;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
      decoration: BoxDecoration(color: colorScheme.primaryContainer, borderRadius: BorderRadius.circular(4)),
      child: Text(
        tag,
        style: Theme.of(context).textTheme.labelSmall?.copyWith(
          color: colorScheme.onPrimaryContainer,
          fontFamily: 'monospace',
          fontSize: 10,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }
}

class _StructElementTile extends StatelessWidget {
  const _StructElementTile({required this.element, required this.depth});
  final PdfStructElement element;
  final int depth;

  @override
  Widget build(BuildContext context) {
    if (depth > 4) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final childElements = element.children.whereType<PdfStructElement>().toList();
    final preview = element.actualText ?? element.altText ?? (childElements.isEmpty ? (element.displayText ?? '') : '');

    return Padding(
      padding: EdgeInsets.only(left: depth * 10.0, top: 3, bottom: 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _TagBadge(tag: element.standardType ?? element.type),
              if (preview.isNotEmpty) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    preview,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.onSurfaceVariant),
                  ),
                ),
              ],
            ],
          ),
          for (final child in childElements.take(12)) _StructElementTile(element: child, depth: depth + 1),
        ],
      ),
    );
  }
}
