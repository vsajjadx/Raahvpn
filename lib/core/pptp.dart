Map<String, dynamic> normalizePptpOutbound(Map<String, dynamic> node) {
  const fields = {'type', 'tag', 'server', 'server_port', 'username', 'password'};
  if (node.keys.any((key) => !fields.contains(key))) {
    throw const FormatException('PPTP accepts only the server and credentials.');
  }
  final server = node['server'];
  final username = node['username'];
  final password = node['password'];
  final host = server is String ? server.replaceFirst(RegExp(r'\.$'), '') : '';
  final label = RegExp(r'^[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?$');
  if (host.length > 253 || !host.split('.').every(label.hasMatch)) {
    throw const FormatException('Enter a PPTP server hostname or IPv4 address.');
  }
  bool validCredential(Object? value, int length) =>
      value is String &&
      value.trim().isNotEmpty &&
      value.length <= length &&
      !value.contains('\u0000');
  final account = username is String ? username.split(r'\') : const <String>[];
  if (account.isEmpty ||
      account.length > 2 ||
      (account.length == 2 && !validCredential(account.first, 15)) ||
      !validCredential(account.last, 256) ||
      !validCredential(password, 256)) {
    throw const FormatException('PPTP requires a username and password.');
  }
  final port = node['server_port'] ?? 1723;
  if (port is! int || port != 1723) {
    throw const FormatException('Windows PPTP uses TCP port 1723.');
  }
  return {
    'type': 'pptp',
    'server': server,
    'server_port': port,
    'username': username,
    'password': password,
  };
}
