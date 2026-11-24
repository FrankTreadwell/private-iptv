import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:private_iptv/core/app_controller.dart';
import 'package:private_iptv/core/m3u.dart';
import 'package:private_iptv/core/secure_blob.dart';
import 'package:private_iptv/core/settings_store.dart';

void main() {
  // Several tests save settings (switchProfile etc.): never to the real file.
  late Directory dir;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('piptv_profiles');
    debugSecureBlobPath = '${dir.path}\\settings.bin';
  });
  tearDown(() {
    debugSecureBlobPath = null;
    dir.deleteSync(recursive: true);
  });

  Playlist pl() => Playlist([
        Channel(index: 0, name: 'BBC One', url: 'http://p/1.ts', group: 'UK', tvgId: 'bbc1'),
        Channel(index: 1, name: 'CNN', url: 'http://p/2.ts', group: 'News'),
        Channel(index: 2, name: 'Cartoon', url: 'http://p/3.ts', group: 'Kids'),
        Channel(index: 3, name: 'Nick', url: 'http://p/4.ts', group: 'Kids'),
      ]);

  Settings withProfiles() => Settings(profiles: [
        Profile(id: 'dad', name: 'Dad', pin: '1234', favorites: ['CNN\u0001']),
        Profile(id: 'kid', name: 'Kid', kind: ProfileKind.restricted, allowedGroups: ['Kids'], allowedChannels: ['BBC One\u0001bbc1']),
      ]);

  test('settings from before profiles become one admin profile with the old favorites', () {
    final s = Settings()..applySyncPayload({'favorites': ['CNN\u0001'], 'source': 'm3u'});
    expect(s.profiles, hasLength(1));
    expect(s.activeProfile.restricted, isFalse);
    expect(s.favorites, ['CNN\u0001']);
    expect(s.needsProfilePick, isFalse);
  });

  test('profiles round-trip through the sync payload; the active profile stays device-local', () {
    final pc = withProfiles()..activeProfileId = 'dad';
    final phone = Settings()..activeProfileId = 'kid';
    phone.applySyncPayload(jsonDecode(jsonEncode(pc.toSyncPayload())) as Map<String, dynamic>);
    expect(phone.profiles.map((p) => p.name), ['Dad', 'Kid']);
    expect(phone.activeProfile.id, 'kid');
    expect(phone.activeProfile.allowedGroups, ['Kids']);
    expect(phone.profileById('dad')!.pin, '1234');
    expect(phone.needsProfilePick, isTrue);
    expect(jsonEncode(pc.toSyncPayload()), isNot(contains('active_profile')));
  });

  test('a profile list without an admin gets one, so settings are never locked away', () {
    final ps = Profile.decodeAll([
      {'id': 'a', 'name': 'A', 'kind': 'restricted'},
      {'id': 'a', 'name': 'dup'},
    ]);
    expect(ps, hasLength(1));
    expect(ps.first.restricted, isFalse);
  });

  test('a deleted profile never falls back to an admin', () {
    final s = withProfiles()..activeProfileId = 'gone';
    expect(s.activeProfileMissing, isTrue);
    expect(s.activeProfile.id, 'kid');
  });

  test('restricted profiles see only assigned channels and groups; each profile has its own favorites', () {
    final app = AppController.instance;
    app.settings = withProfiles()..activeProfileId = 'dad';
    app.playlist = pl();
    expect(app.visiblePlaylist!.channels, hasLength(4));
    expect(app.favoriteChannels.map((c) => c.name), ['CNN']);
    expect(app.canManage, isTrue);

    app.settings.activeProfileId = 'kid';
    app.settings.profileById('kid')!.favorites = ['Nick\u0001', 'CNN\u0001']; // CNN not allowed
    app.switchProfile('kid'); // bumps the cache
    expect(app.visiblePlaylist!.channels.map((c) => c.name), ['BBC One', 'Cartoon', 'Nick']);
    expect(app.visiblePlaylist!.groups, ['UK', 'Kids']);
    expect(app.favoriteChannels.map((c) => c.name), ['Nick']);
    expect(app.isFavorite(app.playlist!.channels[1]), isTrue); // stored, but hidden above
    expect(app.canManage, isFalse);

    app.playlist = null;
    app.settings = Settings();
  }, testOn: 'windows');

  test('the admin can list the channels of restricted profiles, combined or one by one', () {
    final app = AppController.instance;
    app.settings = withProfiles()
      ..profiles.add(Profile(id: 'gran', name: 'Gran', kind: ProfileKind.restricted, allowedChannels: ['CNN\u0001']))
      ..activeProfileId = 'dad';
    app.playlist = pl();
    expect(app.restrictedProfileChannels().map((c) => c.name), ['BBC One', 'CNN', 'Cartoon', 'Nick']);
    expect(app.restrictedProfileChannels(profileId: 'kid').map((c) => c.name), ['BBC One', 'Cartoon', 'Nick']);
    expect(app.restrictedProfileChannels(profileId: 'gran').map((c) => c.name), ['CNN']);
    expect(app.restrictedProfileChannels(profileId: 'dad'), isEmpty); // admins aren't restricted

    app.switchProfile('kid');
    expect(app.restrictedProfileChannels(), isEmpty); // only for an admin

    app.playlist = null;
    app.settings = Settings();
  }, testOn: 'windows');

  test('favorite changes from a device are applied once and acknowledged', () {
    final pc = withProfiles();
    final op = FavOp(id: 'op1', profile: 'kid', key: 'Nick\u0001', add: true);
    expect(pc.applyFavOps([op]), isTrue);
    expect(pc.profileById('kid')!.favorites, ['Nick\u0001']);
    expect(pc.applyFavOps([op]), isFalse); // already applied
    pc.profileById('kid')!.favorites.clear(); // removed on the PC later
    expect(pc.applyFavOps([op]), isFalse); // the old op must not bring it back
    expect(pc.profileById('kid')!.favorites, isEmpty);
    expect(pc.toSyncPayload()['fav_ops_applied'], ['op1']);
  });

  test('a device keeps unacknowledged favorite changes over PC payloads, then drops them', () {
    final pc = withProfiles();
    final phone = Settings()
      ..activeProfileId = 'kid'
      ..pendingFavOps = [FavOp(id: 'op1', profile: 'kid', key: 'Nick\u0001', add: true)];

    // The PC hasn't seen the change yet.
    phone
      ..applySyncPayload(pc.toSyncPayload().cast<String, dynamic>())
      ..reconcilePendingFavOps();
    expect(phone.favorites, ['Nick\u0001']);
    expect(phone.pendingFavOps, hasLength(1));

    // Now it has.
    pc.applyFavOps(phone.pendingFavOps);
    phone
      ..applySyncPayload(pc.toSyncPayload().cast<String, dynamic>())
      ..reconcilePendingFavOps();
    expect(phone.favorites, ['Nick\u0001']);
    expect(phone.pendingFavOps, isEmpty);
  });

  test('profiles, active profile and pending changes are saved', () async {
    final s = withProfiles()
      ..activeProfileId = 'kid'
      ..pendingFavOps = [FavOp(id: 'x', profile: 'kid', key: 'k', add: false)];
    await SettingsStore.save(s);
    final back = await SettingsStore.load();
    expect(back.profiles.map((p) => p.id), ['dad', 'kid']);
    expect(back.activeProfile.allowedChannels, ['BBC One\u0001bbc1']);
    expect(back.pendingFavOps.single.id, 'x');
  }, testOn: 'windows');

  test('grouped PIN pad: each key stands for its digit group', () {
    final p = Profile(id: 'kid', name: 'Kid', pin: '2020');
    expect(Profile.pinGroupOf('2'), 0);
    expect(Profile.pinGroupOf('5'), 1);
    expect(Profile.pinGroupOf('0'), 2);
    expect(Profile.pinGroupOf('9'), 2);
    expect(p.pinMatchesGroups([0, 2, 0, 2]), isTrue);
    expect(p.pinMatchesGroups([0, 2, 0, 1]), isFalse);
    expect(p.pinMatchesGroups([0, 2, 0]), isFalse);
    expect(p.pinMatchesGroups([0, 2, 0, 2, 0]), isFalse);
    expect(Profile(id: 'x', name: 'X').pinMatchesGroups([]), isFalse);
  });
}
