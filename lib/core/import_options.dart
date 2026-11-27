/// Credentials supplied separately from a shared configuration file or link.
/// Values are kept with the resulting profile in native secure storage only.
class ImportOptions {
  const ImportOptions({
    this.username,
    this.password,
    this.privateKey,
    this.privateKeyPassphrase,
    this.hostKey,
  });
  final String? username;
  final String? password;
  final String? privateKey;
  final String? privateKeyPassphrase;

  /// OpenSSH public host key (algorithm + base64), verified out of band.
  final String? hostKey;
}
