import 'package:flutter/material.dart';

import '../core/epg.dart';

/// Editable list of extra XMLTV/EPG URLs: one single-line field per URL,
/// a + button to add another and a remove button on each row.
/// Stored as a newline-joined string (see [splitUrls]).
class EpgUrlList extends StatefulWidget {
  const EpgUrlList({super.key, required this.initial, this.helperText});
  final String initial;
  final String? helperText;

  @override
  State<EpgUrlList> createState() => EpgUrlListState();
}

class EpgUrlListState extends State<EpgUrlList> {
  final List<TextEditingController> _ctrls = [];
  final List<FocusNode> _nodes = [];

  @override
  void initState() {
    super.initState();
    final urls = splitUrls(widget.initial);
    for (final u in urls.isEmpty ? [''] : urls) {
      _addRow(u);
    }
  }

  void _addRow([String text = '']) {
    _ctrls.add(TextEditingController(text: text));
    _nodes.add(FocusNode());
  }

  /// Current URLs, newline-joined, empty rows dropped.
  String get value => _ctrls.map((c) => c.text.trim()).where((s) => s.isNotEmpty).join('\n');

  void _add() {
    setState(() => _addRow());
    final node = _nodes.last;
    WidgetsBinding.instance.addPostFrameCallback((_) => node.requestFocus());
  }

  void _remove(int i) {
    setState(() {
      if (_ctrls.length == 1) {
        _ctrls[0].clear();
        return;
      }
      _ctrls.removeAt(i).dispose();
      _nodes.removeAt(i).dispose();
    });
  }

  @override
  void dispose() {
    for (final c in _ctrls) {
      c.dispose();
    }
    for (final n in _nodes) {
      n.dispose();
    }
    super.dispose();
  }

  static String? _validate(String? v) {
    final s = v?.trim() ?? '';
    if (s.isEmpty) return null;
    if (!s.startsWith('http://') && !s.startsWith('https://')) return 'Must start with http:// or https://';
    if (s.contains(RegExp(r'\s'))) return 'URL cannot contain spaces';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < _ctrls.length; i++)
          Padding(
            key: ObjectKey(_ctrls[i]),
            padding: const EdgeInsets.only(bottom: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: TextFormField(
                    controller: _ctrls[i],
                    focusNode: _nodes[i],
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.next,
                    decoration: InputDecoration(
                      labelText: _ctrls.length == 1 ? 'Additional EPG URL (optional)' : 'EPG URL ${i + 1}',
                      hintText: 'https://example.com/guide.xml.gz',
                      border: const OutlineInputBorder(),
                    ),
                    validator: _validate,
                  ),
                ),
                const SizedBox(width: 4),
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: IconButton(
                    tooltip: 'Remove',
                    icon: const Icon(Icons.remove_circle_outline),
                    onPressed: () => _remove(i),
                  ),
                ),
              ],
            ),
          ),
        Row(
          children: [
            OutlinedButton.icon(onPressed: _add, icon: const Icon(Icons.add), label: const Text('Add EPG URL')),
            if (widget.helperText != null) ...[
              const SizedBox(width: 12),
              Expanded(child: Text(widget.helperText!, style: Theme.of(context).textTheme.bodySmall)),
            ],
          ],
        ),
      ],
    );
  }
}
