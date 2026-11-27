bool get isDesktopHost => false;
Future<dynamic> callDesktopHost(
  String method, [
  Map<String, dynamic> args = const {},
]) => Future.error(UnsupportedError('Native desktop bridge is unavailable.'));
