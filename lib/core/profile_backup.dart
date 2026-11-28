import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart' show compute;

import 'library_limits.dart';
import 'models.dart';
import 'subscription_fetcher.dart';
import 'subscriptions.dart';

const backupFileName = 'raah-backup.zip';
const _maxPayload = (8 << 20) + 1024;
const maxBackupBytes = _maxPayload + 1024;
const maxConfigFileBytes = 2 << 20;
const _memberName = 'raah-backup.json';

bool isBackupFile(String name, Uint8List bytes) =>
    name.toLowerCase().endsWith('.zip') ||
    (bytes.length >= 4 &&
        bytes[0] == 0x50 &&
        bytes[1] == 0x4b &&
        ((bytes[2] == 3 && bytes[3] == 4) || (bytes[2] == 5 && bytes[3] == 6)));

class ProfileBackup {
  const ProfileBackup(this.profiles, this.subscriptions);

  final List<VpnProfile> profiles;
  final List<VpnSubscription> subscriptions;

  Future<Uint8List> encodeAsync() => compute(_encode, this);

  static Uint8List _encode(ProfileBackup backup) => backup.encode();

  static Future<ProfileBackup> decodeAsync(Uint8List bytes) =>
      compute(ProfileBackup.decode, bytes);

  Uint8List encode() {
    final ids = profiles.map((p) => p.id).toSet();
    final payload = utf8.encode(
      jsonEncode({
        'raah_backup': 1,
        'profiles': profiles.map((p) => p.toJson()).toList(),
        'subscriptions': subscriptions
            .map(
              (s) => s
                  .copyWith(
                    profileIds: s.profileIds
                        .where(ids.contains)
                        .toSet()
                        .toList(),
                  )
                  .toJson(),
            )
            .toList(),
      }),
    );
    if (payload.length > _maxPayload) {
      throw const FormatException('The backup exceeds 8 MB.');
    }
    // Store a single bounded entry. A ZIP still opens in standard tools,
    // and restore never inflates untrusted compressed data.
    final archive = Archive()
      ..addFile(ArchiveFile.noCompress(_memberName, payload.length, payload));
    return Uint8List.fromList(ZipEncoder().encode(archive)!);
  }

  ProfileBackup mergeInto(ProfileBackup existing) {
    final profilesById = {for (final p in existing.profiles) p.id: p};
    final profileIds = <String, String>{};
    for (final profile in profiles) {
      final data = profile.toJson();
      var id = profile.id;
      for (var copy = 2; ; copy++) {
        data['id'] = id;
        final saved = profilesById[id];
        if (saved == null) {
          profilesById[id] = VpnProfile.fromJson(data);
          break;
        }
        if (jsonEncode(saved.toJson()) == jsonEncode(data)) break;
        id = '${profile.id}-backup-$copy';
      }
      profileIds[profile.id] = id;
    }
    final subscriptionsById = {for (final s in existing.subscriptions) s.id: s};
    final subscriptionsByUrl = {
      for (final s in existing.subscriptions)
        validateSubscriptionUrl(s.url).toString(): s.id,
    };
    for (final subscription in subscriptions) {
      final url = validateSubscriptionUrl(subscription.url).toString();
      final ids = subscription.profileIds.map((id) => profileIds[id]!).toSet();
      final localId = subscriptionsByUrl[url];
      if (localId != null) {
        final local = subscriptionsById[localId]!;
        subscriptionsById[localId] = local.copyWith(
          profileIds: {...local.profileIds, ...ids}.toList(),
        );
      } else {
        var id = subscription.id;
        for (var copy = 2; subscriptionsById.containsKey(id); copy++) {
          id = '${subscription.id}-backup-$copy';
        }
        subscriptionsById[id] = VpnSubscription.fromJson({
          ...subscription.toJson(),
          'id': id,
          'profileIds': ids.toList(),
        });
        subscriptionsByUrl[url] = id;
      }
    }
    if (profilesById.length > maxLibraryProfiles ||
        subscriptionsById.length > maxLibrarySubscriptions) {
      throw const FormatException(
        'The combined library would exceed $maxLibraryProfiles profiles or $maxLibrarySubscriptions subscriptions.',
      );
    }
    return ProfileBackup(
      profilesById.values.toList(),
      subscriptionsById.values.toList(),
    );
  }

  factory ProfileBackup.decode(Uint8List bytes) {
    const invalid = FormatException('Choose a valid Raah backup ZIP.');
    if (bytes.length < 22 || bytes.length > maxBackupBytes) throw invalid;
    try {
      final eocd = bytes.length - 22;
      final data = ByteData.sublistView(bytes);
      final directorySize = data.getUint32(eocd + 12, Endian.little);
      final directoryStart = data.getUint32(eocd + 16, Endian.little);
      if (directorySize < 46 ||
          directorySize > 1024 ||
          directoryStart < 30 ||
          directoryStart + directorySize != eocd ||
          data.getUint32(eocd, Endian.little) != 0x06054b50 ||
          data.getUint32(eocd + 4, Endian.little) != 0 ||
          data.getUint16(eocd + 8, Endian.little) != 1 ||
          data.getUint16(eocd + 10, Endian.little) != 1 ||
          data.getUint16(eocd + 20, Endian.little) != 0) {
        throw invalid;
      }
      final directory = ZipDirectory.read(InputStream(bytes));
      final header = directory.fileHeaders.single;
      final entry = header.file!;
      final size = entry.uncompressedSize;
      if (directory.filePosition != eocd ||
          header.filename != _memberName ||
          entry.filename != _memberName ||
          entry.flags & 1 != 0 ||
          entry.compressionMethod != ZipFile.zipCompressionStore ||
          size == null ||
          size > _maxPayload ||
          size != entry.compressedSize) {
        throw invalid;
      }
      final content = entry.content;
      if (content.length != size || getCrc32(content) != entry.crc32) {
        throw invalid;
      }
      final value = jsonDecode(utf8.decode(content)) as Map<String, dynamic>;
      if (value['raah_backup'] != 1) throw invalid;
      final rawProfiles = value['profiles'] as List;
      final rawSubscriptions = value['subscriptions'] as List;
      if (rawProfiles.length > maxLibraryProfiles ||
          rawSubscriptions.length > maxLibrarySubscriptions) {
        throw invalid;
      }
      final profileIds = <String>{};
      final profiles = rawProfiles.map((raw) {
        final profile = VpnProfile.fromJson(raw as Map<String, dynamic>);
        if (profile.id.isEmpty ||
            profile.name.trim().isEmpty ||
            profile.config.isEmpty ||
            !profileIds.add(profile.id)) {
          throw invalid;
        }
        return profile;
      }).toList();
      final subscriptionIds = <String>{};
      final urls = <String>{};
      final subscriptions = rawSubscriptions.map((raw) {
        final subscription = VpnSubscription.fromJson(
          raw as Map<String, dynamic>,
        );
        final url = validateSubscriptionUrl(subscription.url).toString();
        if (subscription.id.isEmpty ||
            subscription.name.trim().isEmpty ||
            !subscriptionIds.add(subscription.id) ||
            !urls.add(url) ||
            !subscription.profileIds.every(profileIds.contains)) {
          throw invalid;
        }
        return subscription;
      }).toList();
      return ProfileBackup(profiles, subscriptions);
    } catch (_) {
      // Decoder errors must never include backup contents or access tokens.
      throw invalid;
    }
  }
}
