import 'runtime_types.dart';
import 'runtime_web.dart' if (dart.library.io) 'runtime_io.dart' as platform;

export 'runtime_types.dart';

VpnRuntime createVpnRuntime() => platform.createVpnRuntime();
