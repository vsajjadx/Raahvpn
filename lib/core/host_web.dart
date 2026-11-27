import 'dart:convert';
import 'dart:js_interop';

@JS('globalThis.__RAAH_DESKTOP__')
external JSBoolean? get _desktopFlag;
@JS('globalThis.raahHostCall')
external JSPromise<JSString> _nativeCall(JSString request);
bool get isDesktopHost => _desktopFlag?.toDart ?? false;
Future<dynamic> callDesktopHost(
  String method, [
  Map<String, dynamic> args = const {},
]) async {
  if (!isDesktopHost) {
    throw UnsupportedError('Native desktop bridge is unavailable.');
  }
  final text = await _nativeCall(
    jsonEncode({'method': method, 'args': args}).toJS,
  ).toDart;
  final response = jsonDecode(text.toDart);
  if (response is! Map) {
    throw const FormatException('Invalid response from the Windows app.');
  }
  if (response['error'] != null) {
    // The authenticated local host returns curated diagnostic messages, never
    // raw core output. Preserve them so connection failures remain actionable.
    final error = response['error'];
    final message = error is Map ? error['message'] : null;
    throw FormatException(
      message is String && message.trim().isNotEmpty && message.length <= 1024
          ? message.trim()
          : 'The Windows operation failed. The runtime returned no diagnostic.',
    );
  }
  return response['result'];
}
