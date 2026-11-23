import 'm3u.dart';
import 'settings_store.dart';

/// After switching to a new playlist, favorites and guide pins are matched to
/// its channels again. They're stored by name + tvg-id, so a provider that
/// uses the same channel names but different (or no) tvg-ids would otherwise
/// lose them. Matching is by exact name first, then ignoring case, spacing and
/// superscript tags like ᴿᴬᵂ.
///
/// Entries are re-keyed in place (order kept). Ones with no match are left
/// alone, so switching back to the old playlist still finds them.
/// Returns true if anything changed.
bool carryOverFavorites(List<Channel> channels, List<String> favorites, Map<String, GuideMapping> guideMaps) {
  final exact = <String>{for (final c in channels) c.favKey};
  final byName = <String, Channel>{};
  final byLoose = <String, Channel>{};
  for (final c in channels) {
    byName.putIfAbsent(c.name, () => c);
    byLoose.putIfAbsent(looseName(c.name), () => c);
  }

  String? newKey(String k) {
    if (exact.contains(k)) return null;
    final name = k.split('\u0001').first;
    return (byName[name] ?? byLoose[looseName(name)])?.favKey;
  }

  var changed = false;
  for (var i = 0; i < favorites.length; i++) {
    final nk = newKey(favorites[i]);
    if (nk == null || favorites.contains(nk)) continue;
    favorites[i] = nk;
    changed = true;
  }
  for (final k in guideMaps.keys.toList()) {
    final nk = newKey(k);
    if (nk == null || guideMaps.containsKey(nk)) continue;
    guideMaps[nk] = guideMaps.remove(k)!;
    changed = true;
  }
  return changed;
}

final _modifiers = RegExp(r'\p{Lm}+', unicode: true);
final _spaces = RegExp(r'\s+');

String looseName(String n) => n.replaceAll(_modifiers, ' ').replaceAll(_spaces, ' ').trim().toLowerCase();
