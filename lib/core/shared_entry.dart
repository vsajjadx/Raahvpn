import 'dart:convert';

import 'models.dart';
import 'profile_importer.dart';
import 'subscription_fetcher.dart';
import 'subscriptions.dart';

/// A portable entry contains only the name and the data needed to import it.
class SharedEntry {
  const SharedEntry._(
    this.name, {
    this.profileConfig,
    this.subscriptionUrl,
    this.originalLink,
  });

  factory SharedEntry.profile(VpnProfile profile) => SharedEntry._(
    profile.name,
    profileConfig: profile.config,
    originalLink: ProfileImporter.originalLinkFor(profile),
  );

  factory SharedEntry.subscription(VpnSubscription subscription) {
    var url = subscription.url;
    final original = subscription.sourceUrl;
    if (original != null) {
      try {
        if (validateSubscriptionUrl(original) == validateSubscriptionUrl(url)) {
          url = original;
        }
      } on FormatException {
        // Use the stored subscription URL if the source metadata is invalid.
      }
    }
    return SharedEntry._(subscription.name, subscriptionUrl: url);
  }

  static const maxFileBytes = 1024 * 1024;
  static const _maxLinkPayload = ((maxFileBytes + 2) ~/ 3) * 4;
  static const _prefix = 'raah://share/v1/';
  static const _invalid = FormatException('Invalid Raah share file or link.');

  final String name;
  final Map<String, dynamic>? profileConfig;
  final String? subscriptionUrl;
  final String? originalLink;
  String? get directLink => subscriptionUrl ?? originalLink;
  String get shareText => directLink ?? jsonEncode(profileConfig);

  String get fileName =>
      subscriptionUrl == null ? 'raah-profile.json' : 'raah-subscription.json';

  Map<String, dynamic> get _data => {
    'raah_share': 1,
    'name': name,
    if (profileConfig != null) 'profile': profileConfig,
    if (originalLink != null) 'sourceLink': originalLink,
    if (subscriptionUrl != null) 'subscription': subscriptionUrl,
  };

  String get fileContents => jsonEncode(_data);

  String get link {
    final payload = base64Url.encode(utf8.encode(fileContents));
    return '$_prefix${payload.replaceAll('=', '')}';
  }

  static bool _hasMarker(String text) =>
      text.startsWith('{') && text.contains('"raah_share"');

  static SharedEntry? tryParse(String input) {
    var text = input.replaceFirst(RegExp(r'^\uFEFF'), '').trim();
    final isLink = text.toLowerCase().startsWith('raah://share/');
    if (isLink) {
      if (!text.toLowerCase().startsWith(_prefix) ||
          text.length > _prefix.length + _maxLinkPayload) {
        throw _invalid;
      }
      final payload = text.substring(_prefix.length);
      if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(payload)) throw _invalid;
      try {
        text = utf8.decode(base64Url.decode(base64Url.normalize(payload)));
      } on FormatException {
        throw _invalid;
      }
    } else if (!_hasMarker(text)) {
      return null;
    }
    if (text.length > maxFileBytes || utf8.encode(text).length > maxFileBytes) {
      throw const FormatException('Raah share files must be 1 MB or smaller.');
    }
    final Object? value;
    try {
      value = jsonDecode(text);
    } on FormatException {
      throw _invalid;
    }
    if (value is! Map<String, dynamic> || !value.containsKey('raah_share')) {
      if (isLink) throw _invalid;
      return null;
    }
    if (value['raah_share'] != 1) {
      throw const FormatException('This Raah share version is unsupported.');
    }
    final name = value['name'];
    if (name is! String || name.trim().isEmpty) throw _invalid;
    final profile = value['profile'];
    final subscription = value['subscription'];
    if (profile is Map<String, dynamic> && subscription == null) {
      return SharedEntry._(
        name,
        profileConfig: profile,
        originalLink: value['sourceLink'] is String
            ? value['sourceLink'] as String
            : null,
      );
    }
    if (profile == null && subscription is String && subscription.isNotEmpty) {
      return SharedEntry._(name, subscriptionUrl: subscription);
    }
    throw _invalid;
  }
}
