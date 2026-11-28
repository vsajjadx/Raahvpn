import 'subscription_response.dart';

class VpnSubscription {
  const VpnSubscription({
    required this.id,
    required this.name,
    required this.url,
    this.sourceUrl,
    this.lastUpdated,
    this.profileIds = const [],
    this.lastError,
    this.usage,
  });
  final String id, name, url;
  final String? sourceUrl;
  final DateTime? lastUpdated;
  final List<String> profileIds;
  final String? lastError;
  final SubscriptionUsage? usage;
  VpnSubscription copyWith({
    String? name,
    String? url,
    String? sourceUrl,
    DateTime? lastUpdated,
    List<String>? profileIds,
    String? lastError,
    bool clearError = false,
    SubscriptionUsage? usage,
    bool clearUsage = false,
  }) => VpnSubscription(
    id: id,
    name: name ?? this.name,
    url: url ?? this.url,
    sourceUrl: sourceUrl ?? this.sourceUrl,
    lastUpdated: lastUpdated ?? this.lastUpdated,
    profileIds: profileIds ?? this.profileIds,
    lastError: clearError ? null : lastError ?? this.lastError,
    usage: clearUsage ? null : usage ?? this.usage,
  );
  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'url': url,
    if (sourceUrl != null) 'sourceUrl': sourceUrl,
    'lastUpdated': lastUpdated?.toIso8601String(),
    'profileIds': profileIds,
    'lastError': lastError,
    if (usage != null) 'usage': usage!.toJson(),
  };
  factory VpnSubscription.fromJson(Map<String, dynamic> value) =>
      VpnSubscription(
        id: value['id'] as String,
        name: value['name'] as String,
        url: value['url'] as String,
        sourceUrl: value['sourceUrl'] as String?,
        lastUpdated: DateTime.tryParse(value['lastUpdated'] as String? ?? ''),
        profileIds: (value['profileIds'] as List? ?? []).cast<String>(),
        lastError: value['lastError'] as String?,
        usage: SubscriptionUsage.fromJson(value['usage']),
      );
}
