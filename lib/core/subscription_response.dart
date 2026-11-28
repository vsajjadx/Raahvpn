/// Downloaded profile text and optional provider-reported account usage.
class SubscriptionResponse {
  const SubscriptionResponse(this.body, {this.usage});

  final String body;
  final SubscriptionUsage? usage;
}

/// Values from the standard Subscription-Userinfo response header.
/// A missing/invalid header never makes an otherwise valid subscription fail.
class SubscriptionUsage {
  const SubscriptionUsage({
    required this.usedBytes,
    this.totalBytes,
    this.expiresAt,
  });

  final int usedBytes;
  final int? totalBytes;
  final DateTime? expiresAt;
  static const _maxSafeInteger = 9007199254740991;

  static int? _number(Object? value) =>
      value is int && value >= 0 && value <= _maxSafeInteger ? value : null;

  static SubscriptionUsage? parse(String? header) {
    if (header == null || header.trim().isEmpty || header.length > 4096) {
      return null;
    }
    final values = <String, int>{};
    for (final part in header.split(';')) {
      final separator = part.indexOf('=');
      if (separator < 0) continue;
      final key = part.substring(0, separator).trim().toLowerCase();
      if (!{'upload', 'download', 'total', 'expire'}.contains(key)) continue;
      final raw = part.substring(separator + 1).trim();
      if (values.containsKey(key) || !RegExp(r'^\d+$').hasMatch(raw)) {
        return null;
      }
      final value = _number(int.tryParse(raw));
      if (value == null) return null;
      values[key] = value;
    }
    final upload = values['upload'];
    final download = values['download'];
    if (upload == null || download == null) return null;
    final used = _number(upload + download);
    if (used == null) return null;
    final expiry = values['expire'];
    // Unix seconds, bounded to year 9999 so corrupted values cannot overflow.
    if (expiry != null && expiry > 253402300799) return null;
    return SubscriptionUsage(
      usedBytes: used,
      totalBytes: (values['total'] ?? 0) > 0 ? values['total'] : null,
      expiresAt: expiry != null && expiry > 0
          ? DateTime.fromMillisecondsSinceEpoch(expiry * 1000, isUtc: true)
          : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'usedBytes': usedBytes,
    if (totalBytes != null) 'totalBytes': totalBytes,
    if (expiresAt != null) 'expiresAt': expiresAt!.toUtc().toIso8601String(),
  };

  static SubscriptionUsage? fromJson(Object? value) {
    if (value is! Map) return null;
    final used = _number(value['usedBytes']);
    final total = _number(value['totalBytes']);
    if (used == null || (value['totalBytes'] != null && total == null)) {
      return null;
    }
    final rawExpiry = value['expiresAt'];
    final expiry = rawExpiry is String ? DateTime.tryParse(rawExpiry) : null;
    if (rawExpiry != null && expiry == null) return null;
    return SubscriptionUsage(
      usedBytes: used,
      totalBytes: total != null && total > 0 ? total : null,
      expiresAt: expiry?.toUtc(),
    );
  }

  static const _units = ['B', 'KB', 'MB', 'GB', 'TB', 'PB'];

  static (int unit, int divisor) _scale(int magnitude) {
    var unit = 0;
    var divisor = 1;
    while (magnitude >= 1024 && unit < _units.length - 1) {
      magnitude ~/= 1024;
      divisor *= 1024;
      unit++;
    }
    return (unit, divisor);
  }

  static String _count(int bytes, int divisor, int unit) {
    final fixed = (bytes / divisor).toStringAsFixed(unit == 0 ? 0 : 2);
    if (unit == 0) return fixed;
    return fixed
        .replaceFirst(RegExp(r'0+$'), '')
        .replaceFirst(RegExp(r'\.$'), '');
  }

  static String formatBytes(int bytes) {
    final (unit, divisor) = _scale(bytes);
    return '${_count(bytes, divisor, unit)} ${_units[unit]}';
  }

  String get label {
    final total = totalBytes;
    final (unit, divisor) = _scale(
      total != null && total > usedBytes ? total : usedBytes,
    );
    final used = _count(usedBytes, divisor, unit);
    return total == null
        ? '$used ${_units[unit]} used'
        : '$used / ${_count(total, divisor, unit)} ${_units[unit]}';
  }
}
