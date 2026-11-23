import 'package:flutter/material.dart';

import '../core/app_controller.dart';

class VpnBadge extends StatelessWidget {
  const VpnBadge({super.key, this.compact = false});

  /// Icon-only (lock + colour) for narrow screens.
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final app = AppController.instance;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final v = app.vpn;
        final up = app.vpnUp;
        final color = up ? Colors.green : (v.state == 'reconnecting' || v.state == 'connecting' ? Colors.orange : Colors.red);
        final label = up ? 'VPN · ${v.regionName ?? v.region ?? ''}' : 'VPN ${v.state}';
        return Tooltip(
          message: [
            if (v.server != null) 'Server: ${v.server}',
            if (v.peerIp != null) 'Tunnel IP: ${v.peerIp}',
            if (v.error != null && v.error!.isNotEmpty) v.error!,
            if (!up) 'Playback is blocked until the tunnel is up.',
            if (compact) label,
          ].join('\n'),
          triggerMode: compact ? TooltipTriggerMode.tap : null,
          child: compact
              ? Padding(padding: const EdgeInsets.all(8), child: Icon(up ? Icons.lock : Icons.lock_open, color: color))
              : Chip(
                  avatar: Icon(up ? Icons.lock : Icons.lock_open, size: 16, color: color),
                  label: Text(label, overflow: TextOverflow.ellipsis),
                  side: BorderSide(color: color),
                  visualDensity: VisualDensity.compact,
                ),
        );
      },
    );
  }
}
