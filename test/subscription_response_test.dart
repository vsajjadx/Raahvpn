import 'package:flutter_test/flutter_test.dart';
import 'package:raah/core/subscription_response.dart';

void main() {
  test('subscription metadata counts upload and download with expiry', () {
    final usage = SubscriptionUsage.parse(
      'upload=1073741824; download=2662879724; total=53687091200; expire=1796000000',
    )!;
    expect(usage.usedBytes, 3736621548);
    expect(usage.totalBytes, 53687091200);
    expect(
      usage.expiresAt,
      DateTime.fromMillisecondsSinceEpoch(1796000000000, isUtc: true),
    );
    expect(usage.label, '3.48 / 50 GB');
    final restored = SubscriptionUsage.fromJson(usage.toJson())!;
    expect(restored.usedBytes, usage.usedBytes);
    expect(restored.totalBytes, usage.totalBytes);
    expect(restored.expiresAt, usage.expiresAt);
  });

  test('zero total and expiry mean unlimited and no expiration', () {
    final usage = SubscriptionUsage.parse(
      'upload=0; download=1024; total=0; expire=0',
    )!;
    expect(usage.totalBytes, isNull);
    expect(usage.expiresAt, isNull);
    expect(usage.label, '1 KB used');
    expect(
      const SubscriptionUsage(usedBytes: 1536, totalBytes: 2048).label,
      '1.5 / 2 KB',
    );
  });

  test('missing or malformed metadata does not invent quota', () {
    for (final input in [
      null,
      '',
      'total=500',
      'upload=-1; download=5',
      'upload=1; download=2.5',
      'upload=1; upload=2; download=3',
      'upload=9007199254740991; download=1',
    ]) {
      expect(SubscriptionUsage.parse(input), isNull, reason: '$input');
    }
    expect(SubscriptionUsage.fromJson({'usedBytes': -1}), isNull);
    expect(SubscriptionUsage.fromJson({'usedBytes': 1.5}), isNull);
    expect(
      SubscriptionUsage.fromJson({'usedBytes': 2, 'expiresAt': 'bad'}),
      isNull,
    );
  });

  test('metadata is optional and independent of usable response body', () {
    const response = SubscriptionResponse('vless://fixture');
    expect(response.body, 'vless://fixture');
    expect(response.usage, isNull);
    final usage = SubscriptionUsage.parse(
      'download=12; upload=3; future=ignore',
    );
    expect(usage?.usedBytes, 15);
  });
}
