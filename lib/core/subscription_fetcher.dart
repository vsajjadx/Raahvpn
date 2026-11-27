import 'subscription_response.dart';
import 'subscription_fetcher_web.dart'
    if (dart.library.io) 'subscription_fetcher_io.dart'
    as platform;

export 'subscription_response.dart';

Future<SubscriptionResponse> fetchSubscription(String url) =>
    platform.fetchSubscription(url);
Uri validateSubscriptionUrl(String url) {
  final uri = Uri.tryParse(url.trim());
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
    throw const FormatException(
      'Enter a valid HTTPS subscription URL without a username or password.',
    );
  }
  return uri.removeFragment();
}

/// Provider links commonly use a fragment as their display name.
String subscriptionDisplayName(Uri uri) {
  try {
    final label = Uri.decodeComponent(uri.fragment).trim();
    if (label.isNotEmpty && label.length <= 80) return label;
  } on FormatException {
    // A malformed display name must not prevent fetching the original URL.
  }
  return uri.host;
}
