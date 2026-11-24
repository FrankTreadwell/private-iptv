import 'dart:math';

import 'm3u.dart';

/// Admin profiles see every channel and may change settings (on the PC).
/// Restricted (managed) profiles see only the channels assigned to them.
enum ProfileKind { admin, restricted }

/// A viewer. Every profile has its own favorites. Channel keys are
/// Channel.favKey (name + tvg-id), like favorites, so they survive a
/// password change and are carried over to a new playlist by name.
class Profile {
  Profile({
    required this.id,
    required this.name,
    this.kind = ProfileKind.admin,
    this.pin = '',
    List<String>? favorites,
    List<String>? allowedChannels,
    List<String>? allowedGroups,
  })  : favorites = favorites ?? [],
        allowedChannels = allowedChannels ?? [],
        allowedGroups = allowedGroups ?? [];

  /// Created for settings that predate profiles (keeps their favorites).
  factory Profile.main({List<String>? favorites}) => Profile(id: mainId, name: 'Main', favorites: favorites);

  static const mainId = 'main';

  final String id;
  String name;
  ProfileKind kind;

  /// Optional PIN asked for when switching to this profile ('' = none).
  /// Stored like every other setting: OS-encrypted at rest, sealed in sync.
  String pin;

  /// Favorite channels, in the order they were added.
  List<String> favorites;

  /// Restricted profiles: individually assigned channels and whole groups.
  List<String> allowedChannels;
  List<String> allowedGroups;

  bool get restricted => kind == ProfileKind.restricted;
  bool get hasPin => pin.isNotEmpty;

  /// The three keys of the grouped PIN pad (Google TV style): a key stands
  /// for any digit in its group, so 2020 is entered as 0, 2, 0, 2.
  static const pinGroups = ['123', '456', '7890'];

  /// Which [pinGroups] key a digit belongs to (-1 for a non-digit).
  static int pinGroupOf(String digit) => pinGroups.indexWhere((g) => g.contains(digit));

  /// True when [groups] (one [pinGroups] index per key press) spells this
  /// profile's PIN.
  bool pinMatchesGroups(List<int> groups) {
    if (!hasPin || groups.length != pin.length) return false;
    for (var i = 0; i < pin.length; i++) {
      if (pinGroupOf(pin[i]) != groups[i]) return false;
    }
    return true;
  }

  static String newId() {
    final r = Random.secure();
    return List.generate(8, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
  }

  /// A filter for the channels this profile may see (null = all of them).
  ChannelAccess? get access => restricted ? ChannelAccess(allowedChannels.toSet(), allowedGroups.toSet()) : null;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'kind': kind.name,
        if (pin.isNotEmpty) 'pin': pin,
        'favorites': favorites,
        if (restricted) 'allowed_channels': allowedChannels,
        if (restricted) 'allowed_groups': allowedGroups,
      };

  static Profile? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || (raw['id'] as String).isEmpty) return null;
    List<String> strs(Object? v) => (v as List?)?.whereType<String>().toList() ?? [];
    return Profile(
      id: raw['id'] as String,
      name: (raw['name'] as String?)?.trim().isNotEmpty == true ? raw['name'] as String : 'Profile',
      kind: raw['kind'] == 'restricted' ? ProfileKind.restricted : ProfileKind.admin,
      pin: raw['pin'] as String? ?? '',
      favorites: strs(raw['favorites']),
      allowedChannels: strs(raw['allowed_channels']),
      allowedGroups: strs(raw['allowed_groups']),
    );
  }

  /// Decodes a profile list and enforces the invariants: at least one
  /// profile, unique ids, and at least one admin (so settings are never
  /// locked away for good).
  static List<Profile> decodeAll(Object? raw, {List<String>? legacyFavorites}) {
    final out = <Profile>[];
    final ids = <String>{};
    if (raw is List) {
      for (final r in raw) {
        final p = fromJson(r);
        if (p != null && ids.add(p.id)) out.add(p);
      }
    }
    if (out.isEmpty) return [Profile.main(favorites: legacyFavorites)];
    if (!out.any((p) => !p.restricted)) out.first.kind = ProfileKind.admin;
    return out;
  }

  Profile copy() => fromJson(toJson())!;
}

/// Which channels a restricted profile may see.
class ChannelAccess {
  ChannelAccess(this.channels, this.groups);
  final Set<String> channels, groups;

  bool allows(Channel c) => groups.contains(c.group) || channels.contains(c.favKey);
}

/// A favorite change made on a phone/TV for its current profile. Sent to the
/// PC (which owns the settings) inside the sealed device snapshot; the PC
/// applies it once and acknowledges its id in the payload.
class FavOp {
  FavOp({required this.id, required this.profile, required this.key, required this.add});
  final String id, profile, key;
  final bool add;

  Map<String, Object?> toJson() => {'id': id, 'profile': profile, 'key': key, 'add': add};

  static FavOp? fromJson(Object? raw) {
    if (raw is! Map || raw['id'] is! String || raw['profile'] is! String || raw['key'] is! String) return null;
    return FavOp(id: raw['id'] as String, profile: raw['profile'] as String, key: raw['key'] as String, add: raw['add'] == true);
  }

  static List<FavOp> decodeAll(Object? raw) =>
      raw is List ? [for (final r in raw) if (fromJson(r) case final op?) op] : <FavOp>[];

  /// Applies the op to [profiles]. Returns true if anything changed.
  bool applyTo(List<Profile> profiles) {
    final p = profiles.where((p) => p.id == profile).firstOrNull;
    if (p == null) return false;
    if (add) {
      if (p.favorites.contains(key)) return false;
      p.favorites.add(key);
      return true;
    }
    return p.favorites.remove(key);
  }
}
