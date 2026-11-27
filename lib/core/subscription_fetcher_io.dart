import 'dart:convert';
import 'dart:io';

import 'subscription_fetcher.dart' show validateSubscriptionUrl;
import 'subscription_response.dart';

Future<SubscriptionResponse> fetchSubscription(String url) async {
  var uri = validateSubscriptionUrl(url);
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  client.userAgent = 'Raah/0.2.0';
  try {
    for (var redirect = 0; redirect <= 3; redirect++) {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 15));
      request.followRedirects = false;
      request.headers.set('Accept', 'text/plain, application/json');
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if ([301, 302, 303, 307, 308].contains(response.statusCode)) {
        final location = response.headers.value('location');
        if (location == null || redirect == 3) {
          throw const FormatException('Invalid subscription redirect.');
        }
        uri = validateSubscriptionUrl(uri.resolve(location).toString());
        await response.drain<void>();
        continue;
      }
      if (response.statusCode != 200) {
        throw const FormatException(
          'The subscription server did not return a successful response.',
        );
      }
      if (response.contentLength > 2 * 1024 * 1024) {
        throw const FormatException('The subscription exceeds the 2 MB limit.');
      }
      final bytes = <int>[];
      await for (final chunk in response.timeout(const Duration(seconds: 20))) {
        if (bytes.length + chunk.length > 2 * 1024 * 1024) {
          throw const FormatException(
            'The subscription exceeds the 2 MB limit.',
          );
        }
        bytes.addAll(chunk);
      }
      final metadata = response.headers['subscription-userinfo'];
      return SubscriptionResponse(
        utf8.decode(bytes),
        usage: SubscriptionUsage.parse(
          metadata?.length == 1 ? metadata!.single : null,
        ),
      );
    }
    throw const FormatException(
      'The subscription exceeded the redirect limit.',
    );
  } on FormatException {
    rethrow;
  } catch (_) {
    throw const FormatException(
      'Could not fetch the subscription. Check the URL, TLS certificate, and network connection.',
    );
  } finally {
    client.close(force: true);
  }
}
