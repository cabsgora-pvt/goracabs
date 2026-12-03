import 'package:flutter/material.dart';
import '../../../widgets/captain_ui/captain_ui.dart';
import 'reg_ui.dart';
import '../../../l10n/l10n.dart';

// A long list (36 states, every service zone) in a plain dropdown meant
// scrolling through all of it. These pickers open a sheet with a search box
// instead: type a few letters, tap the match.

/// One choice of a [showSearchPicker].
class SearchOption<T> {
  final T value;
  /// What is shown (already in the app's language).
  final String label;
  /// A second line (a zone's city), or null.
  final String? subtitle;
  /// More text the search matches (the English name behind a Hindi label …).
  final List<String> keywords;
  const SearchOption({required this.value, required this.label, this.subtitle, this.keywords = const []});
}

/// The options matching [query], case-insensitively, in label, subtitle or
/// keywords. Names that START with the query come first; otherwise the list
/// keeps its order. An empty query is everything.
List<SearchOption<T>> filterSearchOptions<T>(List<SearchOption<T>> options, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return options;
  final starts = <SearchOption<T>>[];
  final contains = <SearchOption<T>>[];
  for (final o in options) {
    final texts = [o.label, if (o.subtitle != null) o.subtitle!, ...o.keywords].map((t) => t.toLowerCase());
    if (texts.any((t) => t.startsWith(q) || t.split(RegExp(r'[\s,/()-]+')).any((w) => w.startsWith(q)))) {
      starts.add(o);
    } else if (texts.any((t) => t.contains(q))) {
      contains.add(o);
    }
  }
  return [...starts, ...contains];
}

/// Opens the search sheet; the value tapped, or null when dismissed.
Future<T?> showSearchPicker<T>(
  BuildContext context, {
  required String title,
  required String searchHint,
  required List<SearchOption<T>> options,
  T? selected,
  String? notListedHint,
}) =>
    showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Cap.surface,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (_) => SearchPickerSheet<T>(
        title: title,
        searchHint: searchHint,
        options: options,
        selected: selected,
        notListedHint: notListedHint,
      ),
    );

/// The sheet of [showSearchPicker]: a title, a search box (focused, so the
/// keyboard is up at once) and the matching options, the chosen one ticked.
class SearchPickerSheet<T> extends StatefulWidget {
  final String title;
  final String searchHint;
  final List<SearchOption<T>> options;
  final T? selected;
  final String? notListedHint;
  const SearchPickerSheet({
    super.key,
    required this.title,
    required this.searchHint,
    required this.options,
    this.selected,
    this.notListedHint,
  });

  @override
  State<SearchPickerSheet<T>> createState() => _SearchPickerSheetState<T>();
}

class _SearchPickerSheetState<T> extends State<SearchPickerSheet<T>> {
  final _query = TextEditingController();

  @override
  void dispose() {
    _query.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final shown = filterSearchOptions(widget.options, _query.text);
    final media = MediaQuery.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: media.viewInsets.bottom),
      child: SizedBox(
        height: (media.size.height * 0.82).clamp(260.0, 720.0),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 10),
          const CapSheetHandle(),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 12, 8),
            child: Row(children: [
              Expanded(child: Text(widget.title, style: Cap.title(size: 19))),
              IconButton(
                tooltip: 'Close'.tr,
                onPressed: () => Navigator.pop(context),
                icon: Icon(Icons.close_rounded, color: Cap.muted),
              ),
            ]),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: TextField(
              key: const ValueKey('search_picker_query'),
              controller: _query,
              autofocus: true,
              textInputAction: TextInputAction.search,
              onChanged: (_) => setState(() {}),
              decoration: regInput(hint: widget.searchHint, icon: Icons.search_rounded).copyWith(
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: 'Clear'.tr,
                        onPressed: () => setState(_query.clear),
                        icon: Icon(Icons.cancel_rounded, size: 20, color: Cap.muted),
                      ),
              ),
            ),
          ),
          Expanded(
            child: shown.isEmpty
                ? ListView(padding: const EdgeInsets.fromLTRB(20, 18, 20, 20), children: [
                    Icon(Icons.search_off_rounded, size: 34, color: Cap.muted),
                    const SizedBox(height: 8),
                    Text('No match for "{q}"'.trf({'q': _query.text.trim()}),
                        key: const ValueKey('search_picker_empty'),
                        textAlign: TextAlign.center,
                        style: Cap.body(size: 14.5, weight: FontWeight.w800)),
                    if (widget.notListedHint != null) ...[
                      const SizedBox(height: 6),
                      Text(widget.notListedHint!, textAlign: TextAlign.center, style: Cap.caption(size: 13)),
                    ],
                  ])
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
                    itemCount: shown.length + (widget.notListedHint != null ? 1 : 0),
                    itemBuilder: (context, i) {
                      if (i == shown.length) {
                        return Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
                          child: Text(widget.notListedHint!, style: Cap.caption(size: 12.5)),
                        );
                      }
                      final o = shown[i];
                      final on = o.value == widget.selected;
                      return ListTile(
                        key: ValueKey('search_option_${o.value}'),
                        dense: false,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                        selected: on,
                        selectedTileColor: Cap.accent.withValues(alpha: 0.08),
                        title: Text(o.label,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: Cap.body(size: 15, weight: on ? FontWeight.w800 : FontWeight.w600, color: on ? Cap.accent : null)),
                        subtitle: o.subtitle == null || o.subtitle!.isEmpty
                            ? null
                            : Text(o.subtitle!, maxLines: 1, overflow: TextOverflow.ellipsis, style: Cap.caption(size: 12.5)),
                        trailing: on ? Icon(Icons.check_circle_rounded, color: Cap.accent) : null,
                        onTap: () => Navigator.pop(context, o.value),
                      );
                    },
                  ),
          ),
        ]),
      ),
    );
  }
}

/// A registration field that opens a [showSearchPicker]: it looks like the
/// other fields (tinted fill, icon badge), shows the chosen label or [hint],
/// and a search icon on the right.
class RegSearchField extends StatelessWidget {
  final String? value;
  final String hint;
  final IconData icon;
  final Color iconColor;
  final VoidCallback? onTap;
  final bool loading;
  const RegSearchField({
    super.key,
    required this.value,
    required this.hint,
    required this.icon,
    this.iconColor = RegPalette.blue,
    this.onTap,
    this.loading = false,
  });

  @override
  Widget build(BuildContext context) {
    final has = value != null && value!.isNotEmpty;
    return Semantics(
      button: true,
      label: has ? value : hint,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: loading ? null : onTap,
        child: InputDecorator(
          decoration: regInput(icon: icon, iconColor: iconColor).copyWith(
            suffixIcon: Padding(
              padding: const EdgeInsets.only(right: 10),
              child: loading
                  ? SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Cap.accent))
                  : Icon(Icons.search_rounded, size: 20, color: Cap.muted),
            ),
            suffixIconConstraints: const BoxConstraints(minWidth: 28, minHeight: 20),
          ),
          child: Text(
            has ? value! : hint,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: has
                ? Cap.body(size: 15, weight: FontWeight.w600)
                : TextStyle(color: Cap.muted, fontWeight: FontWeight.w500, fontSize: 14.5),
          ),
        ),
      ),
    );
  }
}
