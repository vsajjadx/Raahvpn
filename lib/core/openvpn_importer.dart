/// Strict OpenVPN configuration importer for sing-box 1.14.4.
///
/// The application owns the outer device TUN. The imported OpenVPN endpoint
/// uses sing-box's internal IP stack. Unrepresentable directives, external
/// material paths, interactive challenges and executable hooks are rejected.
/// `persist-key`/`persist-tun` are absorbed by the core's persistent session and
/// the application's outer TUN; `resolv-retry infinite` matches the supervisor's
/// unlimited network retries. `verb`, `mute` and `mute-replay-warnings` belong
/// to application-owned diagnostics and do not change tunnel behavior. These
/// presentation flags are consumed intentionally; routing, authentication and
/// cryptographic directives are never discarded as compatibility no-ops.
class OpenVpnImporter {
  static Map<String, dynamic> parse(
    String text, {
    String? username,
    String? password,
  }) => _OpenVpnParser(text, username, password).parse();
}

class OpenVpnCredentialsRequired extends FormatException {
  const OpenVpnCredentialsRequired()
    : super('This OpenVPN configuration requires a username and password.');
}

class _Directive {
  const _Directive(this.name, this.args, this.line);
  final String name;
  final List<String> args;
  final int line;
}

class _OpenVpnParser {
  _OpenVpnParser(this.text, this.username, this.password);
  final String text;
  final String? username;
  final String? password;
  final directives = <_Directive>[];
  final blocks = <String, String>{};
  final blockLines = <String, int>{};
  final endpoint = <String, dynamic>{
    'type': 'openvpn-client',
    'tag': 'proxy',
    'system': false,
  };
  final tls = <String, dynamic>{};
  final assigned = <String>{};
  final remotes = <_Directive>[];
  final routes = <String>[];
  final filters = <Map<String, dynamic>>[];
  String protocol = 'udp';
  int port = 1194;
  String? topology;
  String? direction;
  String? legacyCipher;
  _Directive? ipv4;
  _Directive? ipv6;
  bool tlsClient = false;
  bool needsAuth = false;
  bool explicitPull = false;
  bool noBind = false;

  Map<String, dynamic> parse() {
    if (text.trim().isEmpty || text.length > 1024 * 1024) {
      throw const FormatException(
        'Enter an OpenVPN configuration no larger than 1 MB.',
      );
    }
    _read();
    for (final directive in directives) {
      _apply(directive);
    }
    if (!noBind && directives.any((directive) => directive.name == 'port')) {
      throw const FormatException(
        'port sets both local and remote ports. Use rport or combine port with nobind to preserve the behavior.',
      );
    }
    for (final directive in directives) {
      if (directive.args.isNotEmpty &&
          directive.args.first == '[inline]' &&
          !blocks.containsKey(directive.name)) {
        _fail(directive, 'The referenced inline block is missing.');
      }
    }
    final staticMode = blocks.containsKey('secret');
    if (staticMode && tlsClient) {
      throw const FormatException(
        'secret is incompatible with client or tls-client.',
      );
    }
    if (!staticMode && !tlsClient) {
      throw const FormatException(
        'A TLS configuration requires client or tls-client.',
      );
    }
    if (remotes.isEmpty) {
      throw const FormatException(
        'The OpenVPN configuration requires at least one remote directive.',
      );
    }
    final servers = remotes.map((d) {
      _arity(d, 1, 3);
      final host = d.args.first;
      if (host.isEmpty || host.contains(RegExp(r'[\s/\\]'))) {
        _fail(d, 'Invalid remote address.');
      }
      return <String, dynamic>{
        'server': host.startsWith('[') && host.endsWith(']')
            ? host.substring(1, host.length - 1)
            : host,
        'server_port': d.args.length >= 2
            ? _number(d, d.args[1], 1, 65535)
            : port,
        'network': d.args.length >= 3 ? _protocol(d, d.args[2]) : protocol,
      };
    }).toList();
    if (servers.length == 1) {
      endpoint.addAll(servers.single);
    } else {
      endpoint['servers'] = servers;
      endpoint['network'] = protocol;
    }
    if (topology != null) endpoint['topology'] = topology;
    _addresses();
    if (routes.isNotEmpty) endpoint['routes'] = routes;
    if (filters.isNotEmpty) endpoint['pull_filters'] = filters;
    if (staticMode) {
      _static();
    } else {
      _tls();
    }
    return {
      'endpoints': [endpoint],
    };
  }

  void _read() {
    final lines = text
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .split('\n');
    for (var i = 0; i < lines.length; i++) {
      final firstLine = i + 1;
      var line = lines[i].trim();
      if (line.isEmpty || line.startsWith('#') || line.startsWith(';')) {
        continue;
      }
      final opening = RegExp(r'^<([A-Za-z0-9-]+)>$').firstMatch(line);
      if (opening != null) {
        final name = opening.group(1)!.toLowerCase();
        if (!{
          'ca',
          'cert',
          'key',
          'tls-auth',
          'tls-crypt',
          'tls-crypt-v2',
          'auth-user-pass',
          'secret',
          'peer-fingerprint',
        }.contains(name)) {
          throw FormatException(
            'Unsupported <$name> block on line $firstLine.',
          );
        }
        if (blocks.containsKey(name)) {
          throw FormatException('Duplicate <$name> block.');
        }
        final content = <String>[];
        var closed = false;
        while (++i < lines.length) {
          if (lines[i].trim().toLowerCase() == '</$name>') {
            closed = true;
            break;
          }
          if (RegExp(r'^</?[A-Za-z0-9-]+>$').hasMatch(lines[i].trim())) {
            throw FormatException(
              'The <$name> block on line $firstLine is not closed correctly.',
            );
          }
          content.add(lines[i]);
        }
        if (!closed) {
          throw FormatException(
            'Missing closing tag for the <$name> block on line $firstLine.',
          );
        }
        if (content.isEmpty || content.every((x) => x.trim().isEmpty)) {
          throw FormatException('The <$name> block is empty.');
        }
        blocks[name] = content.join('\n');
        blockLines[name] = firstLine;
        continue;
      }
      while (_continuation(line)) {
        line = line.substring(0, line.length - 1);
        if (++i >= lines.length) {
          throw FormatException('Incomplete continuation on line $firstLine.');
        }
        line += ' ${lines[i].trim()}';
      }
      final tokens = _tokens(line, firstLine);
      if (tokens.isEmpty) continue;
      final name = tokens.first.replaceFirst(RegExp(r'^--'), '').toLowerCase();
      directives.add(_Directive(name, tokens.skip(1).toList(), firstLine));
    }
  }

  void _apply(_Directive d) {
    switch (d.name) {
      // Exact equivalents of the core's TLS client/internal TUN defaults.
      case 'client':
      case 'tls-client':
        _arity(d, 0);
        tlsClient = true;
      case 'pull':
        _arity(d, 0);
        explicitPull = true;
      case 'dev':
        _arity(d, 1);
        if (d.args.single != 'tun') {
          _fail(d, 'This importer supports dev tun only.');
        }
      case 'dev-type':
        _arity(d, 1);
        if (d.args.single != 'tun') {
          _fail(d, 'This importer supports dev-type tun only.');
        }
      case 'nobind':
        _arity(d, 0); // Outbound sockets are unbound by default in sing-box.
        noBind = true;
      case 'persist-key':
      case 'persist-tun':
      case 'mute-replay-warnings':
        _arity(d, 0);
      case 'verb':
        _arity(d, 1);
        _number(d, d.args.single, 0, 11);
      case 'mute':
        _arity(d, 1);
        _number(d, d.args.single, 0, 2147483647);
      case 'resolv-retry':
        _arity(d, 1);
        if (d.args.single != 'infinite') {
          _fail(
            d,
            'Use resolv-retry infinite to match the engine reconnect behavior.',
          );
        }
      case 'remote':
        remotes.add(d);
      case 'proto':
        _arity(d, 1);
        _once(d, 'network');
        protocol = _protocol(d, d.args.single);
      case 'port':
      case 'rport':
        _arity(d, 1);
        _once(d, 'remote-port');
        port = _number(d, d.args.single, 1, 65535);
      case 'remote-random':
        _arity(d, 0);
        _set(d, 'remote_random', true);
      case 'auth-user-pass':
        _arity(d, 0, 1);
        if (d.args.isNotEmpty && d.args.single != '[inline]') {
          _fail(
            d,
            'Enter credentials in the form or an inline block. External authentication files are unsupported.',
          );
        }
        _once(d, 'auth-user-pass');
        needsAuth = true;
      case 'auth-retry':
        _arity(d, 1);
        if (!{'none', 'nointeract'}.contains(d.args.single)) {
          _fail(
            d,
            'Use none or nointeract. Interactive authentication retries are unsupported.',
          );
        }
        _set(d, 'auth_retry', d.args.single);
      case 'ca':
      case 'cert':
      case 'key':
      case 'tls-crypt':
      case 'tls-crypt-v2':
        _arity(d, 1);
        if (d.args.single != '[inline]') {
          _fail(
            d,
            'Put the content in an inline block. External file paths are unsupported.',
          );
        }
        _once(d, 'material-${d.name}');
      case 'tls-auth':
      case 'secret':
        _arity(d, 1, 2);
        if (d.args.first != '[inline]') {
          _fail(d, 'The ${d.name} key must be inline.');
        }
        _once(d, 'material-${d.name}');
        if (d.args.length == 2) _direction(d, d.args[1]);
      case 'key-direction':
        _arity(d, 1);
        _direction(d, d.args.single);
      case 'verify-x509-name':
        _arity(d, 1, 2);
        final type = d.args.length == 2 ? d.args[1] : 'subject';
        if (!{'subject', 'name', 'name-prefix'}.contains(type)) {
          _fail(d, 'Invalid verify-x509-name type.');
        }
        _tlsSet(d, 'server_name', d.args.first);
        _tlsSet(d, 'server_name_type', type);
      case 'remote-cert-tls':
        _arity(d, 1);
        if (!{'server', 'client'}.contains(d.args.single)) {
          _fail(d, 'Invalid remote-cert-tls value.');
        }
        _tlsSet(d, 'remote_certificate_tls', d.args.single);
      case 'remote-cert-ku':
        _arity(d, 1, 16);
        if (d.args.any((v) => !RegExp(r'^[0-9a-fA-F]{1,8}$').hasMatch(v))) {
          _fail(d, 'The remote-cert-ku mask must be hexadecimal.');
        }
        _tlsSet(d, 'remote_certificate_ku', d.args);
      case 'remote-cert-eku':
        _arity(d, 1);
        _tlsSet(d, 'remote_certificate_eku', d.args.single);
      case 'ns-cert-type':
        _arity(d, 1);
        if (!{'server', 'client'}.contains(d.args.single)) {
          _fail(d, 'Invalid ns-cert-type value.');
        }
        _tlsSet(d, 'ns_certificate_type', d.args.single);
      case 'tls-cert-profile':
        _arity(d, 1);
        if (!{
          'legacy',
          'preferred',
          'insecure',
          'suiteb',
        }.contains(d.args.single)) {
          _fail(d, 'Invalid certificate profile.');
        }
        _tlsSet(d, 'certificate_profile', d.args.single);
      case 'tls-version-min':
      case 'tls-version-max':
        _arity(d, 1);
        if (!{'1.0', '1.1', '1.2', '1.3'}.contains(d.args.single)) {
          _fail(d, 'Invalid TLS version.');
        }
        _tlsSet(
          d,
          d.name == 'tls-version-min' ? 'version_min' : 'version_max',
          d.args.single,
        );
      case 'tls-cipher':
        _arity(d, 1);
        _tlsSet(d, 'cipher', d.args.single);
      case 'tls-groups':
      case 'ecdh-curve':
        _arity(d, 1);
        _tlsSet(d, 'groups', d.args.single);
      case 'peer-fingerprint':
        _arity(d, 1);
        (tls.putIfAbsent('peer_fingerprint', () => <String>[]) as List<String>)
            .add(_fingerprint(d, d.args.single));
      case 'data-ciphers':
      case 'ncp-ciphers':
        _arity(d, 1);
        final ciphers = d.args.single.split(':');
        if (ciphers.any((x) => x.isEmpty || x.startsWith('?'))) {
          _fail(
            d,
            'List data-ciphers explicitly. Optional ciphers marked with ? are unsupported.',
          );
        }
        _set(d, 'data_ciphers', ciphers);
      case 'data-ciphers-fallback':
        _arity(d, 1);
        _set(d, 'data_ciphers_fallback', d.args.single);
      case 'cipher':
        _arity(d, 1);
        _once(d, 'legacy-cipher');
        legacyCipher = d.args.single;
      case 'auth':
        _arity(d, 1);
        _set(d, 'auth', d.args.single);
      case 'tun-mtu':
        _arity(d, 1);
        _set(d, 'mtu', _number(d, d.args.single, 576, 9000));
      case 'mssfix':
        _arity(d, 0, 2);
        _once(d, 'mss_fix');
        if (d.args.isNotEmpty) {
          final limit = _number(d, d.args.first, 0, 9000);
          if (limit == 0) {
            if (d.args.length > 1) {
              _fail(d, 'mssfix 0 cannot be combined with a mode.');
            }
            endpoint['mss_fix_disabled'] = true;
          } else {
            endpoint['mss_fix'] = limit;
            if (d.args.length > 1) {
              if (!{'mtu', 'fixed'}.contains(d.args[1])) {
                _fail(d, 'Invalid mssfix mode.');
              }
              endpoint['mss_fix_mode'] = d.args[1];
            }
          }
        }
      case 'fragment':
        _arity(d, 1);
        _set(d, 'fragment', _number(d, d.args.single, 68, 65535));
      case 'replay-window':
        _arity(d, 1, 2);
        _set(d, 'replay_window', _number(d, d.args.first, 1, 65536));
        if (d.args.length > 1) {
          _set(d, 'replay_window_time', '${_number(d, d.args[1], 1, 600)}s');
        }
      case 'compress':
        _once(d, 'compression-family');
        _arity(d, 0, 1);
        final mode = d.args.isEmpty ? 'stub' : d.args.single;
        if (!{
          'none',
          'no',
          'lz4',
          'lz4-v2',
          'stub',
          'stub-v2',
          'disabled',
          'off',
        }.contains(mode)) {
          _fail(d, 'Unsupported compress value.');
        }
        _set(d, 'compression', mode);
      case 'comp-lzo':
        _once(d, 'compression-family');
        _arity(d, 0, 1);
        final mode = d.args.isEmpty ? 'adaptive' : d.args.single;
        if (!{
          'none',
          'no',
          'yes',
          'adaptive',
          'asym',
          'disabled',
          'off',
        }.contains(mode)) {
          _fail(d, 'Unsupported comp-lzo value.');
        }
        _set(d, 'compression_lzo', mode);
      case 'allow-compression':
        _arity(d, 1);
        if (!{'no', 'asym', 'yes'}.contains(d.args.single)) {
          _fail(d, 'Invalid allow-compression value.');
        }
        _set(d, 'allow_compression', d.args.single);
      case 'route-nopull':
        _arity(d, 0);
        _set(d, 'route_no_pull', true);
      case 'pull-filter':
        _arity(d, 2);
        if (!{'accept', 'ignore', 'reject'}.contains(d.args.first) ||
            d.args[1].isEmpty) {
          _fail(d, 'Invalid pull-filter value.');
        }
        filters.add({'action': d.args.first, 'text': d.args[1]});
      case 'route':
        _arity(d, 1, 3);
        if (d.args.length > 2 && d.args[2] != 'vpn_gateway') {
          _fail(d, 'Individual route gateways cannot be imported.');
        }
        final ip = _ipv4(d, d.args.first);
        final bits = d.args.length > 1 ? _mask(d, d.args[1]) : 32;
        routes.add('${_network(ip, bits)}/$bits');
      case 'route-ipv6':
        _arity(d, 1);
        routes.add(_prefix6(d, d.args.single));
      case 'route-gateway':
        _arity(d, 1);
        _ipv4(d, d.args.single);
        _set(d, 'route_gateway', d.args.single);
      case 'route-metric':
        _arity(d, 1);
        _set(d, 'route_metric', _number(d, d.args.single, 0, 2147483647));
      case 'redirect-gateway':
      case 'redirect-private':
        _once(d, 'redirect-mode');
        _arity(d, 0, 3);
        if (d.args.any((x) => !{'def1', 'ipv6', '!ipv4'}.contains(x))) {
          _fail(d, 'Supported flags are def1, ipv6, and !ipv4.');
        }
        _set(
          d,
          d.name == 'redirect-gateway'
              ? 'redirect_gateway'
              : 'redirect_private',
          true,
        );
        if (d.args.isNotEmpty) _set(d, 'redirect_gateway_flags', d.args);
      case 'block-ipv6':
        _arity(d, 0);
        _set(d, 'block_ipv6', true);
      case 'topology':
        _arity(d, 1);
        _once(d, 'topology');
        if (!{'net30', 'p2p', 'subnet'}.contains(d.args.single)) {
          _fail(d, 'Invalid topology.');
        }
        topology = d.args.single;
      case 'ifconfig':
        _arity(d, 2);
        _once(d, 'ifconfig');
        ipv4 = d;
      case 'ifconfig-ipv6':
        _arity(d, 2);
        _once(d, 'ifconfig-ipv6');
        ipv6 = d;
      case 'ping':
        _arity(d, 1);
        _set(
          d,
          'ping_interval',
          '${_number(d, d.args.single, 0, 2147483647)}s',
        );
      case 'ping-restart':
        _arity(d, 1);
        _pingRestart(d, d.args.single);
      case 'keepalive':
        _arity(d, 2);
        _set(d, 'ping_interval', '${_number(d, d.args.first, 1, 2147483647)}s');
        _pingRestart(d, d.args[1]);
      case 'reneg-sec':
        _arity(d, 1);
        final seconds = _number(d, d.args.single, 0, 2147483647);
        _once(d, 'renegotiate-time');
        endpoint[seconds == 0
            ? 'renegotiate_disabled'
            : 'renegotiate_interval'] = seconds == 0
            ? true
            : '${seconds}s';
      case 'reneg-bytes':
      case 'reneg-pkts':
        _arity(d, 1);
        _set(
          d,
          d.name == 'reneg-bytes' ? 'renegotiate_bytes' : 'renegotiate_packets',
          _number(d, d.args.single, 0, 9007199254740991),
        );
      case 'tls-timeout':
      case 'hand-window':
      case 'connect-timeout':
        _arity(d, 1);
        _set(
          d,
          {
            'tls-timeout': 'tls_timeout',
            'hand-window': 'handshake_window',
            'connect-timeout': 'connect_timeout',
          }[d.name]!,
          '${_number(d, d.args.single, 1, 2147483647)}s',
        );
      case 'explicit-exit-notify':
        _arity(d, 0, 1);
        _set(
          d,
          'explicit_exit_notify',
          d.args.isEmpty ? 1 : _number(d, d.args.single, 0, 64),
        );
      default:
        _fail(
          d,
          'This directive cannot be imported. Use the equivalent JSON configuration.',
        );
    }
  }

  void _static() {
    if (tls.isNotEmpty ||
        blocks.keys.any(
          (x) => {
            'ca',
            'cert',
            'key',
            'tls-auth',
            'tls-crypt',
            'tls-crypt-v2',
            'peer-fingerprint',
            'auth-user-pass',
          }.contains(x),
        ) ||
        needsAuth ||
        explicitPull) {
      throw const FormatException(
        'secret mode is incompatible with TLS options and user credentials.',
      );
    }
    if (endpoint.containsKey('data_ciphers') ||
        endpoint.containsKey('data_ciphers_fallback') ||
        filters.isNotEmpty ||
        endpoint.containsKey('route_no_pull')) {
      throw const FormatException(
        'secret mode does not support data-ciphers or pull.',
      );
    }
    if (legacyCipher == null) {
      throw const FormatException('Specify cipher in secret mode.');
    }
    if (!endpoint.containsKey('address')) {
      throw const FormatException(
        'secret mode requires ifconfig or ifconfig-ipv6.',
      );
    }
    if ((endpoint['address'] as List<String>).any((x) => x.contains('.')) &&
        !endpoint.containsKey('peer_address')) {
      throw const FormatException(
        'IPv4 secret mode requires an explicit peer address. Use JSON to configure topology subnet.',
      );
    }
    if (endpoint.keys.any(
      (x) => {
        'renegotiate_disabled',
        'renegotiate_interval',
        'renegotiate_bytes',
        'renegotiate_packets',
        'tls_timeout',
        'handshake_window',
        'auth_retry',
      }.contains(x),
    )) {
      throw const FormatException(
        'TLS options are unavailable in secret mode.',
      );
    }
    endpoint['mode'] = 'static_key';
    endpoint['static_key'] = [_material('secret')];
    endpoint['cipher'] = legacyCipher;
    if (direction != null) endpoint['key_direction'] = direction;
  }

  void _tls() {
    if (legacyCipher != null) {
      throw const FormatException(
        'Replace the legacy cipher directive in TLS mode with explicit data-ciphers and data-ciphers-fallback.',
      );
    }
    endpoint['mode'] = 'tls';
    if (blocks.containsKey('ca')) tls['certificate'] = [_material('ca')];
    if (blocks.containsKey('cert')) {
      tls['client_certificate'] = [_material('cert')];
    }
    if (blocks.containsKey('key')) {
      final key = _material('key');
      if (key.contains('ENCRYPTED') || key.contains('Proc-Type: 4,')) {
        throw const FormatException(
          'The OpenVPN importer does not support encrypted private keys.',
        );
      }
      tls['client_key'] = [key];
    }
    if (blocks.containsKey('cert') != blocks.containsKey('key')) {
      throw const FormatException(
        'Provide both the client certificate and key inline.',
      );
    }
    if (blocks.containsKey('peer-fingerprint')) {
      final fingerprints = _material('peer-fingerprint')
          .split('\n')
          .where((x) => x.trim().isNotEmpty)
          .map(
            (x) => _fingerprint(
              _Directive(
                'peer-fingerprint',
                [],
                blockLines['peer-fingerprint']!,
              ),
              x.trim(),
            ),
          );
      (tls.putIfAbsent('peer_fingerprint', () => <String>[]) as List<String>)
          .addAll(fingerprints);
    }
    if (!tls.containsKey('certificate') &&
        !tls.containsKey('peer_fingerprint')) {
      throw const FormatException(
        'Provide a <ca> block or peer-fingerprint to verify the server.',
      );
    }
    if (tls.containsKey('remote_certificate_tls') &&
        tls.containsKey('remote_certificate_eku')) {
      throw const FormatException(
        'remote-cert-tls cannot be used with remote-cert-eku.',
      );
    }
    final minimum = double.parse(tls['version_min'] as String? ?? '1.2');
    final maximum = double.parse(tls['version_max'] as String? ?? '1.3');
    if (maximum < minimum) {
      throw const FormatException(
        'The maximum TLS version is below the minimum.',
      );
    }
    final wraps = [
      'tls-auth',
      'tls-crypt',
      'tls-crypt-v2',
    ].where(blocks.containsKey).toList();
    if (wraps.length > 1) {
      throw const FormatException(
        'Use at most one of tls-auth, tls-crypt, and tls-crypt-v2.',
      );
    }
    if (wraps.isNotEmpty) {
      final wrap = wraps.single;
      if (direction != null && wrap != 'tls-auth') {
        throw const FormatException(
          'key-direction is valid only with tls-auth or secret.',
        );
      }
      tls['control_wrap'] = {
        'type': wrap.replaceAll('-', '_'),
        'key': [_material(wrap)],
        if (direction != null) 'direction': direction,
      };
    } else if (direction != null) {
      throw const FormatException('key-direction requires tls-auth or secret.');
    }
    final inlineAuth = blocks['auth-user-pass'];
    if (inlineAuth != null) {
      if (username != null || password != null) {
        throw const FormatException(
          'Enter credentials in either the configuration or the form.',
        );
      }
      final lines = inlineAuth.split('\n');
      if (lines.length != 2 || lines.any((x) => x.isEmpty)) {
        throw const FormatException(
          'The auth-user-pass block must contain exactly two lines: username and password.',
        );
      }
      endpoint['username'] = lines[0];
      endpoint['password'] = lines[1];
    } else if (needsAuth) {
      if (username == null ||
          username!.isEmpty ||
          password == null ||
          password!.isEmpty) {
        throw const OpenVpnCredentialsRequired();
      }
      endpoint['username'] = username;
      endpoint['password'] = password;
    } else if (username != null || password != null) {
      throw const FormatException(
        'Add auth-user-pass to apply the supplied credentials.',
      );
    }
    for (final name in [
      'ca',
      'cert',
      'key',
      'tls-auth',
      'tls-crypt',
      'tls-crypt-v2',
    ]) {
      if (assigned.contains('material-$name') && !blocks.containsKey(name)) {
        throw FormatException('The inline <$name> block is missing.');
      }
    }
    endpoint['tls'] = tls;
  }

  void _addresses() {
    final addresses = <String>[];
    if (ipv4 != null) {
      final d = ipv4!;
      _ipv4(d, d.args.first);
      if (topology == 'subnet') {
        final bits = _mask(d, d.args[1]);
        addresses.add('${d.args.first}/$bits');
      } else {
        _ipv4(d, d.args[1]);
        addresses.add('${d.args.first}/32');
        endpoint['peer_address'] = d.args[1];
      }
    }
    if (ipv6 != null) {
      final d = ipv6!;
      addresses.add(_prefix6(d, d.args.first));
      _ipv6(d, d.args[1]);
      endpoint['peer_address_ipv6'] = d.args[1];
    }
    if (addresses.isNotEmpty) endpoint['address'] = addresses;
  }

  String _material(String name) => blocks[name]!.trim();
  void _pingRestart(_Directive d, String value) {
    final seconds = _number(d, value, 0, 2147483647);
    _once(d, 'ping-restart');
    endpoint[seconds == 0 ? 'ping_restart_disabled' : 'ping_restart'] =
        seconds == 0 ? true : '${seconds}s';
  }

  void _direction(_Directive d, String value) {
    final mapped = switch (value) {
      '0' => 'server',
      '1' => 'client',
      _ => null,
    };
    if (mapped == null) _fail(d, 'key-direction must be 0 or 1.');
    if (direction != null && direction != mapped) {
      _fail(d, 'The key direction conflicts with a previous value.');
    }
    direction = mapped;
  }

  String _protocol(_Directive d, String value) {
    final protocol = switch (value.toLowerCase()) {
      'udp' || 'udp4' || 'udp6' => value.toLowerCase(),
      'tcp' || 'tcp-client' => 'tcp',
      'tcp4' || 'tcp4-client' => 'tcp4',
      'tcp6' || 'tcp6-client' => 'tcp6',
      _ => null,
    };
    if (protocol == null) {
      _fail(d, 'proto must be UDP or client-mode TCP.');
    }
    return protocol;
  }

  String _fingerprint(_Directive d, String value) {
    final compact = value.replaceAll(':', '').toLowerCase();
    if (!RegExp(r'^[a-f0-9]{64}$').hasMatch(compact)) {
      _fail(d, 'The SHA-256 fingerprint must be 32 bytes.');
    }
    return compact;
  }

  void _once(_Directive d, String key) {
    if (!assigned.add(key)) {
      _fail(d, 'This option is duplicated or conflicts with another option.');
    }
  }

  void _set(_Directive d, String key, dynamic value) {
    _once(d, key);
    endpoint[key] = value;
  }

  void _tlsSet(_Directive d, String key, dynamic value) {
    _once(d, 'tls.$key');
    tls[key] = value;
  }

  void _arity(_Directive d, int min, [int? max]) {
    if (d.args.length < min || d.args.length > (max ?? min)) {
      _fail(d, 'Invalid number of arguments.');
    }
  }

  int _number(_Directive d, String value, int min, int max) {
    final number = int.tryParse(value);
    if (number == null || number < min || number > max) {
      _fail(d, 'Value is outside the allowed range.');
    }
    return number;
  }

  Never _fail(_Directive d, String message) =>
      throw FormatException('OpenVPN line ${d.line} (${d.name}): $message');
  List<int> _ipv4(_Directive d, String value) {
    final parts = value.split('.');
    if (parts.length != 4 ||
        parts.any(
          (x) => !RegExp(r'^\d{1,3}$').hasMatch(x) || int.parse(x) > 255,
        )) {
      _fail(d, 'Invalid IPv4 address.');
    }
    return parts.map(int.parse).toList();
  }

  int _mask(_Directive d, String mask) {
    final bytes = _ipv4(d, mask);
    var seenZero = false;
    var bits = 0;
    for (final byte in bytes) {
      for (var i = 7; i >= 0; i--) {
        if ((byte & (1 << i)) != 0) {
          if (seenZero) _fail(d, 'The netmask must be contiguous.');
          bits++;
        } else {
          seenZero = true;
        }
      }
    }
    return bits;
  }

  String _network(List<int> bytes, int bits) => List.generate(4, (i) {
    final remaining = bits - i * 8;
    final mask = remaining >= 8
        ? 255
        : remaining <= 0
        ? 0
        : (255 << (8 - remaining)) & 255;
    return bytes[i] & mask;
  }).join('.');
  void _ipv6(_Directive d, String address) {
    if (!RegExp(r'^[a-fA-F0-9:]+$').hasMatch(address) ||
        !address.contains(':') ||
        address.contains(':::') ||
        (address.startsWith(':') && !address.startsWith('::')) ||
        (address.endsWith(':') && !address.endsWith('::'))) {
      _fail(d, 'Invalid IPv6 address.');
    }
    final halves = address.split('::');
    if (halves.length > 2) _fail(d, 'Invalid IPv6 address.');
    final groups = halves
        .expand((h) => h.split(':').where((x) => x.isNotEmpty))
        .toList();
    if (groups.any((g) => g.length > 4) ||
        (halves.length == 1 ? groups.length != 8 : groups.length >= 8)) {
      _fail(d, 'Invalid IPv6 address.');
    }
  }

  String _prefix6(_Directive d, String prefix) {
    final parts = prefix.split('/');
    if (parts.length != 2) {
      _fail(d, 'The IPv6 prefix must include the network length.');
    }
    _ipv6(d, parts.first);
    _number(d, parts.last, 0, 128);
    return prefix;
  }

  bool _continuation(String line) {
    var count = 0;
    for (var i = line.length - 1; i >= 0 && line[i] == r'\'; i--) {
      count++;
    }
    return count.isOdd;
  }

  List<String> _tokens(String line, int number) {
    final result = <String>[];
    var token = StringBuffer();
    String? quote;
    var escaped = false;
    var started = false;
    for (var i = 0; i < line.length; i++) {
      final c = line[i];
      if (escaped) {
        token.write(c);
        escaped = false;
        started = true;
        continue;
      }
      if (c == r'\') {
        escaped = true;
        started = true;
        continue;
      }
      if (quote != null) {
        if (c == quote) {
          quote = null;
        } else {
          token.write(c);
        }
        started = true;
        continue;
      }
      if (c == '"' || c == "'") {
        quote = c;
        started = true;
        continue;
      }
      if ((c == '#' || c == ';') && !started) break;
      if (RegExp(r'\s').hasMatch(c)) {
        if (started) {
          result.add(token.toString());
          token = StringBuffer();
          started = false;
        }
      } else {
        token.write(c);
        started = true;
      }
    }
    if (quote != null || escaped) {
      throw FormatException('Incomplete quote or escape on line $number.');
    }
    if (started) result.add(token.toString());
    return result;
  }
}
