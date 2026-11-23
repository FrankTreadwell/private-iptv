import 'package:flutter/material.dart';

import '../core/app_controller.dart';
import '../core/m3u.dart';

/// Star toggle for a channel; used in the channel list and the player.
/// Rebuilds itself when favorites change.
class FavoriteButton extends StatelessWidget {
  const FavoriteButton({super.key, required this.channel, this.color});
  final Channel channel;

  /// Colour of the empty star (the filled star is always amber).
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final app = AppController.instance;
    return ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final fav = app.isFavorite(channel);
        if (app.managedByPc) {
          // Phone: favorites are managed on the PC; just show the star.
          return fav ? const Padding(padding: EdgeInsets.all(8), child: Icon(Icons.star, color: Colors.amber)) : const SizedBox.shrink();
        }
        return IconButton(
          tooltip: fav ? 'Remove from favorites' : 'Add to favorites',
          icon: Icon(fav ? Icons.star : Icons.star_border, color: fav ? Colors.amber : color),
          onPressed: () => app.toggleFavorite(channel),
        );
      },
    );
  }
}
