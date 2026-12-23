import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/device.dart';

/// A search field a TV remote can leave again.
///
/// A text field normally keeps the arrow keys (to move the cursor), which
/// traps TV remotes in it. Here Down goes to the results and Up leaves the
/// field; on TV, Left/Right leave it too. `ignoreTextFields: false` matters:
/// by default a text field ignores directional focus requests.
class SearchBox extends StatelessWidget {
  const SearchBox({super.key, required this.controller, required this.focusNode, required this.hint, required this.onChanged, required this.onDone});
  final TextEditingController controller;
  final FocusNode focusNode;
  final String hint;
  final ValueChanged<String> onChanged;

  /// Move the focus to the results.
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Shortcuts(
        shortcuts: {
          const SingleActivator(LogicalKeyboardKey.arrowDown): const DismissIntent(),
          const SingleActivator(LogicalKeyboardKey.arrowUp):
              const DirectionalFocusIntent(TraversalDirection.up, ignoreTextFields: false),
          if (Device.isTv) ...{
            const SingleActivator(LogicalKeyboardKey.arrowLeft):
                const DirectionalFocusIntent(TraversalDirection.left, ignoreTextFields: false),
            const SingleActivator(LogicalKeyboardKey.arrowRight):
                const DirectionalFocusIntent(TraversalDirection.right, ignoreTextFields: false),
          },
          const SingleActivator(LogicalKeyboardKey.escape): const DismissIntent(),
        },
        child: Actions(
          actions: {DismissIntent: CallbackAction<DismissIntent>(onInvoke: (_) => onDone())},
          child: TextField(
            controller: controller,
            focusNode: focusNode,
            onChanged: onChanged,
            textInputAction: TextInputAction.search,
            onSubmitted: (_) => onDone(),
            decoration: InputDecoration(hintText: hint, prefixIcon: const Icon(Icons.search), border: InputBorder.none),
          ),
        ),
      );
}
