import 'host_stub.dart' if (dart.library.js_interop) 'host_web.dart' as host;

bool get isDesktopHost => host.isDesktopHost;
Future<dynamic> callDesktopHost(
  String method, [
  Map<String, dynamic> args = const {},
]) => host.callDesktopHost(method, args);
