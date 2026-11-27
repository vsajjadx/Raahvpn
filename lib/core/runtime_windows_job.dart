import 'dart:ffi';

/// A non-inheritable Windows job handle with KILL_ON_JOB_CLOSE. The OS closes
/// this handle if the Flutter process crashes, terminating the VPN child too.
/// This complements explicit disconnect; it is not a firewall kill switch.
class WindowsProcessJob {
  WindowsProcessJob() {
    _kernel = DynamicLibrary.open('kernel32.dll');
    _closeHandle = _kernel
        .lookupFunction<Int32 Function(IntPtr), int Function(int)>(
          'CloseHandle',
        );
    final createJob = _kernel
        .lookupFunction<
          IntPtr Function(Pointer<Void>, Pointer<Uint16>),
          int Function(Pointer<Void>, Pointer<Uint16>)
        >('CreateJobObjectW');
    _handle = createJob(nullptr, nullptr);
    if (_handle == 0) throw StateError('Windows process job unavailable');
    final getProcessHeap = _kernel
        .lookupFunction<IntPtr Function(), int Function()>('GetProcessHeap');
    final heapAlloc = _kernel
        .lookupFunction<
          Pointer<Void> Function(IntPtr, Uint32, IntPtr),
          Pointer<Void> Function(int, int, int)
        >('HeapAlloc');
    final heapFree = _kernel
        .lookupFunction<
          Int32 Function(IntPtr, Uint32, Pointer<Void>),
          int Function(int, int, Pointer<Void>)
        >('HeapFree');
    final setInformation = _kernel
        .lookupFunction<
          Int32 Function(IntPtr, Int32, Pointer<Void>, Uint32),
          int Function(int, int, Pointer<Void>, int)
        >('SetInformationJobObject');
    final heap = getProcessHeap();
    final length = sizeOf<IntPtr>() == 8 ? 144 : 112;
    final information = heapAlloc(heap, 8, length);
    if (information == nullptr) {
      close();
      throw StateError('Windows process job allocation failed');
    }
    try {
      // JOBOBJECT_EXTENDED_LIMIT_INFORMATION.BasicLimitInformation.LimitFlags
      (information.cast<Uint8>() + 16).cast<Uint32>().value = 0x2000;
      if (setInformation(_handle, 9, information, length) == 0) {
        close();
        throw StateError('Windows process ownership unavailable');
      }
    } finally {
      heapFree(heap, 0, information);
    }
  }

  late final DynamicLibrary _kernel;
  late final int Function(int) _closeHandle;
  int _handle = 0;

  void attach(int pid) {
    if (_handle == 0) throw StateError('Windows process job is closed');
    final openProcess = _kernel
        .lookupFunction<
          IntPtr Function(Uint32, Int32, Uint32),
          int Function(int, int, int)
        >('OpenProcess');
    final assign = _kernel
        .lookupFunction<Int32 Function(IntPtr, IntPtr), int Function(int, int)>(
          'AssignProcessToJobObject',
        );
    // PROCESS_SET_QUOTA | PROCESS_TERMINATE
    final process = openProcess(0x0100 | 0x0001, 0, pid);
    if (process == 0) throw StateError('Windows child process unavailable');
    try {
      if (assign(_handle, process) == 0) {
        throw StateError('Windows child process ownership unavailable');
      }
    } finally {
      _closeHandle(process);
    }
  }

  void close() {
    if (_handle != 0) {
      _closeHandle(_handle);
      _handle = 0;
    }
  }
}
