import 'host_environment.dart';
import 'subscription_fetcher.dart' show validateSubscriptionUrl;
import 'subscription_response.dart';

Future<SubscriptionResponse> fetchSubscription(String url) async {
  if (!isDesktopHost) {
    throw const FormatException(
      'Subscription downloads are unavailable in the browser preview.',
    );
  }
  final value = await callDesktopHost('fetchSubscription', {
    'url': validateSubscriptionUrl(url).toString(),
  });
  // Older hosts and browser fixtures returned just the profile text.
  if (value is String) return SubscriptionResponse(value);
  if (value is! Map || value['body'] is! String) {
    throw const FormatException('Invalid subscription response.');
  }
  return SubscriptionResponse(
    value['body'] as String,
    usage: SubscriptionUsage.parse(
      value['userInfo'] is String ? value['userInfo'] as String : null,
    ),
  );
}
