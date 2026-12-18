// ignore_for_file: public_member_api_docs, sort_constructors_first
import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

/// Full-text search sidebar panel backed by [PdfTextSearcher].
class TextSearchView extends StatefulWidget {
  const TextSearchView({required this.textSearcher, super.key});

  final PdfTextSearcher textSearcher;

  @override
  State<TextSearchView> createState() => _TextSearchViewState();
}

class _TextSearchViewState extends State<TextSearchView> {
  final focusNode = FocusNode();
  final searchTextController = TextEditingController();
  final scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    widget.textSearcher.addListener(_searchResultUpdated);
    searchTextController.addListener(_searchTextUpdated);
    _updateResultIndexes();
  }

  @override
  void didUpdateWidget(covariant TextSearchView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.textSearcher != widget.textSearcher) {
      oldWidget.textSearcher.removeListener(_searchResultUpdated);
      widget.textSearcher.addListener(_searchResultUpdated);
      _updateResultIndexes();
    }
  }

  @override
  void dispose() {
    scrollController.dispose();
    widget.textSearcher.removeListener(_searchResultUpdated);
    searchTextController.removeListener(_searchTextUpdated);
    searchTextController.dispose();
    focusNode.dispose();
    super.dispose();
  }

  void _searchTextUpdated() {
    widget.textSearcher.startTextSearch(searchTextController.text);
  }

  final _matchIndexToListIndex = <int>[];
  final _listIndexToMatchIndex = <int>[];

  void _searchResultUpdated() {
    _updateResultIndexes();
    if (mounted) setState(() {});
  }

  void _updateResultIndexes() {
    _matchIndexToListIndex.clear();
    _listIndexToMatchIndex.clear();
    for (int i = 0; i < widget.textSearcher.matches.length; i++) {
      if (i == 0 || widget.textSearcher.matches[i - 1].pageNumber != widget.textSearcher.matches[i].pageNumber) {
        _listIndexToMatchIndex.add(
          -widget.textSearcher.matches[i].pageNumber,
        ); // negative index to indicate page header
      }
      _matchIndexToListIndex.add(_listIndexToMatchIndex.length);
      _listIndexToMatchIndex.add(i);
    }
  }

  static const double itemHeight = 52;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final hasMatches = widget.textSearcher.hasMatches;

    return Column(
      children: [
        widget.textSearcher.isSearching
            ? LinearProgressIndicator(value: widget.textSearcher.searchProgress, minHeight: 3)
            : const SizedBox(height: 3),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 8, 10, 6),
          child: Column(
            children: [
              TextField(
                autofocus: true,
                focusNode: focusNode,
                controller: searchTextController,
                textInputAction: TextInputAction.search,
                decoration: InputDecoration(
                  hintText: 'Search in document…',
                  prefixIcon: const Icon(Icons.search, size: 18),
                  suffixIcon: searchTextController.text.isNotEmpty
                      ? IconButton(
                          tooltip: 'Clear search',
                          onPressed: () {
                            searchTextController.text = '';
                            widget.textSearcher.resetTextSearch();
                            focusNode.requestFocus();
                          },
                          icon: const Icon(Icons.close, size: 18),
                        )
                      : null,
                  filled: true,
                  fillColor: colorScheme.surfaceContainerLow,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colorScheme.outlineVariant),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(10),
                    borderSide: BorderSide(color: colorScheme.outlineVariant.withValues(alpha: 0.6)),
                  ),
                ),
              ),
              if (hasMatches || searchTextController.text.isNotEmpty) ...[
                const SizedBox(height: 6),
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                      decoration: BoxDecoration(
                        color: colorScheme.surfaceContainer,
                        borderRadius: BorderRadius.circular(6),
                      ),
                      child: Text(
                        hasMatches
                            ? '${widget.textSearcher.currentIndex! + 1} / ${widget.textSearcher.matches.length}'
                            : widget.textSearcher.isSearching
                            ? 'Searching…'
                            : '0 matches',
                        style: theme.textTheme.labelSmall?.copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ),
                    const Spacer(),
                    IconButton(
                      tooltip: 'Previous match',
                      visualDensity: VisualDensity.compact,
                      onPressed: (widget.textSearcher.currentIndex ?? 0) > 0
                          ? () async {
                              await widget.textSearcher.goToPrevMatch();
                              _conditionScrollPosition();
                            }
                          : null,
                      icon: const Icon(Icons.keyboard_arrow_up, size: 20),
                    ),
                    IconButton(
                      tooltip: 'Next match',
                      visualDensity: VisualDensity.compact,
                      onPressed: (widget.textSearcher.currentIndex ?? 0) < widget.textSearcher.matches.length
                          ? () async {
                              await widget.textSearcher.goToNextMatch();
                              _conditionScrollPosition();
                            }
                          : null,
                      icon: const Icon(Icons.keyboard_arrow_down, size: 20),
                    ),
                  ],
                ),
              ],
            ],
          ),
        ),
        const Divider(),
        Expanded(
          child: _listIndexToMatchIndex.isEmpty
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.manage_search, size: 36, color: colorScheme.onSurfaceVariant.withValues(alpha: 0.45)),
                      const SizedBox(height: 8),
                      Text(
                        searchTextController.text.isEmpty ? 'Type to search text' : 'No matching text found',
                        style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurfaceVariant),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  key: Key(searchTextController.text),
                  controller: scrollController,
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  itemCount: _listIndexToMatchIndex.length,
                  itemBuilder: (context, index) {
                    final matchIndex = _listIndexToMatchIndex[index];
                    if (matchIndex >= 0 && matchIndex < widget.textSearcher.matches.length) {
                      final match = widget.textSearcher.matches[matchIndex];
                      return SearchResultTile(
                        key: ObjectKey(match),
                        match: match,
                        onTap: () async {
                          await widget.textSearcher.goToMatchOfIndex(matchIndex);
                          if (mounted) setState(() {});
                        },
                        height: itemHeight,
                        isCurrent: matchIndex == widget.textSearcher.currentIndex,
                      );
                    } else {
                      return Container(
                        height: 36,
                        alignment: Alignment.bottomLeft,
                        padding: const EdgeInsets.fromLTRB(6, 0, 6, 6),
                        child: Text(
                          'Page ${-matchIndex}',
                          style: theme.textTheme.labelMedium?.copyWith(
                            color: colorScheme.primary,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      );
                    }
                  },
                ),
        ),
      ],
    );
  }

  void _conditionScrollPosition() {
    if (!scrollController.hasClients || widget.textSearcher.currentIndex == null) return;
    final pos = scrollController.position;
    final newPos = itemHeight * _matchIndexToListIndex[widget.textSearcher.currentIndex!];
    if (newPos + itemHeight > pos.pixels + pos.viewportDimension) {
      scrollController.animateTo(
        newPos + itemHeight - pos.viewportDimension,
        duration: const Duration(milliseconds: 250),
        curve: Curves.decelerate,
      );
    } else if (newPos < pos.pixels) {
      scrollController.animateTo(newPos, duration: const Duration(milliseconds: 250), curve: Curves.decelerate);
    }

    if (mounted) setState(() {});
  }
}

class SearchResultTile extends StatelessWidget {
  const SearchResultTile({
    required this.match,
    required this.onTap,
    required this.height,
    required this.isCurrent,
    super.key,
  });

  final PdfPageTextRange match;
  final void Function() onTap;
  final double height;
  final bool isCurrent;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final text = Text.rich(
      createTextSpanForMatch(
        match,
        style: theme.textTheme.bodySmall?.copyWith(color: colorScheme.onSurface),
        highlightColor: colorScheme.tertiaryContainer,
        highlightTextColor: colorScheme.onTertiaryContainer,
      ),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
    );

    return SizedBox(
      height: height,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Material(
          color: isCurrent ? colorScheme.primaryContainer.withValues(alpha: 0.65) : colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(8),
          child: InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: onTap,
            child: Container(
              alignment: Alignment.centerLeft,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: isCurrent ? colorScheme.primary : colorScheme.outlineVariant.withValues(alpha: 0.4),
                ),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              child: text,
            ),
          ),
        ),
      ),
    );
  }

  TextSpan createTextSpanForMatch(
    PdfPageTextRange match, {
    TextStyle? style,
    Color highlightColor = const Color(0xFFFFF176),
    Color? highlightTextColor,
  }) {
    style ??= const TextStyle(fontSize: 13);
    final fullText = match.pageText.fullText;
    int first = 0;
    for (int i = match.start - 1; i >= 0;) {
      if (fullText[i] == '\n') {
        first = i + 1;
        break;
      }
      i--;
    }
    int last = fullText.length;
    for (int i = match.end; i < fullText.length; i++) {
      if (fullText[i] == '\n') {
        last = i;
        break;
      }
    }

    final header = fullText.substring(first, match.start);
    final body = fullText.substring(match.start, match.end);
    final footer = fullText.substring(match.end, last);

    return TextSpan(
      children: [
        TextSpan(text: header),
        TextSpan(
          text: body,
          style: TextStyle(backgroundColor: highlightColor, color: highlightTextColor, fontWeight: FontWeight.w600),
        ),
        TextSpan(text: footer),
      ],
      style: style,
    );
  }
}
