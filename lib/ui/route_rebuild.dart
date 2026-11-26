import 'package:flutter/widgets.dart';

/// Registered with the app's Navigator so screens know when they're covered.
final appRouteObserver = RouteObserver<ModalRoute<void>>();

/// For screens that rebuild on app changes or timers: while another screen
/// (or a dialog/sheet) is on top, [rebuild] only marks the screen stale, and
/// it rebuilds once when it's back on top. Screens left underneath (the
/// channel list under the guide, say) then cost nothing.
mixin RebuildWhenVisible<T extends StatefulWidget> on State<T> implements RouteAware {
  ModalRoute<void>? _route;
  bool _stale = false;

  bool get isOnTop => _route?.isCurrent ?? true;

  /// setState now if this screen is on top, otherwise once it is again.
  /// [fn] (state changes) always runs now.
  void rebuild([VoidCallback? fn]) {
    if (!mounted) return;
    if (isOnTop) {
      setState(fn ?? () {});
    } else {
      fn?.call();
      _stale = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final r = ModalRoute.of(context);
    if (r != _route) {
      if (_route != null) appRouteObserver.unsubscribe(this);
      _route = r;
      if (r != null) appRouteObserver.subscribe(this, r);
    }
  }

  @override
  void dispose() {
    appRouteObserver.unsubscribe(this);
    super.dispose();
  }

  @override
  void didPopNext() {
    if (_stale && mounted) {
      _stale = false;
      setState(() {});
    }
  }

  @override
  void didPush() {}

  @override
  void didPop() {}

  @override
  void didPushNext() {}
}
