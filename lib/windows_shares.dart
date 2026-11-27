import 'dart:ffi';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

final class _ShareInfo extends Struct {
  external Pointer<Utf16> name;

  @Uint32()
  external int type;

  external Pointer<Utf16> remark;
}

typedef _EnumNative = Uint32 Function(
  Pointer<Utf16>,
  Uint32,
  Pointer<Pointer<_ShareInfo>>,
  Uint32,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);
typedef _EnumDart = int Function(
  Pointer<Utf16>,
  int,
  Pointer<Pointer<_ShareInfo>>,
  int,
  Pointer<Uint32>,
  Pointer<Uint32>,
  Pointer<Uint32>,
);

Future<List<String>> windowsShares(String host) =>
    Isolate.run(() => _list(host));

List<String> _list(String host) {
  final dll = DynamicLibrary.open('netapi32.dll');
  final enumerate = dll.lookupFunction<_EnumNative, _EnumDart>('NetShareEnum');
  final free = dll
      .lookupFunction<
        Uint32 Function(Pointer<Void>),
        int Function(Pointer<Void>)
      >('NetApiBufferFree');
  return using((arena) {
    final server = host == 'localhost'
        ? nullptr.cast<Utf16>()
        : (r'\\' + host).toNativeUtf16(allocator: arena);
    final buffer = arena<Pointer<_ShareInfo>>();
    final count = arena<Uint32>();
    final total = arena<Uint32>();
    final resume = arena<Uint32>();
    final names = <String>[];
    int status;
    do {
      status = enumerate(server, 1, buffer, 0xffffffff, count, total, resume);
      try {
        if (status != 0 && status != 234) {
          throw StateError('Windows エラー $status');
        }
        for (var i = 0; i < count.value; i++) {
          final info = buffer.value[i];
          final name = info.name.toDartString();
          if ((info.type & 0xff) == 0 && !name.endsWith(r'$')) {
            names.add(name);
          }
        }
      } finally {
        if (buffer.value != nullptr) {
          free(buffer.value.cast());
          buffer.value = nullptr;
        }
      }
    } while (status == 234);
    return names;
  });
}
