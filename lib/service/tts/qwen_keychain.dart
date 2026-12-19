import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// Scope credentials to one workspace and region. Never place them in
/// SharedPreferences, command arguments, or the settings export.
class QwenKeychain {
  static const _service = 'com.anxcye.anxReader.qwen.tts';
  static Future<String?> read(String account) =>
      Isolate.run(() => _access(account, null));
  static Future<void> write(String account, String key) async {
    await Isolate.run(() => _access(account, key));
  }

  // null reads, an empty string removes, any other value creates or updates.
  static String? _access(String account, String? value) {
    if (!Platform.isMacOS) throw UnsupportedError('macOS Keychain');
    final security = DynamicLibrary.open(
        '/System/Library/Frameworks/Security.framework/Security');
    final release = DynamicLibrary.open(
            '/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation')
        .lookupFunction<Void Function(Pointer<Void>),
            void Function(Pointer<Void>)>('CFRelease');
    final find = security.lookupFunction<
        Int32 Function(
            Pointer<Void>,
            Uint32,
            Pointer<Utf8>,
            Uint32,
            Pointer<Utf8>,
            Pointer<Uint32>,
            Pointer<Pointer<Uint8>>,
            Pointer<Pointer<Void>>),
        int Function(
            Pointer<Void>,
            int,
            Pointer<Utf8>,
            int,
            Pointer<Utf8>,
            Pointer<Uint32>,
            Pointer<Pointer<Uint8>>,
            Pointer<Pointer<Void>>)>('SecKeychainFindGenericPassword');
    void check(int status) {
      if (status != 0) throw StateError('Keychain OSStatus $status');
    }

    return using((arena) {
      final service = _service.toNativeUtf8(allocator: arena);
      final user = account.toNativeUtf8(allocator: arena);
      final size = arena<Uint32>();
      final data = arena<Pointer<Uint8>>();
      final item = arena<Pointer<Void>>();
      final status = find(nullptr, service.length, service, user.length, user,
          value == null ? size : nullptr, value == null ? data : nullptr, item);
      const missing = -25300;
      if (status != missing) check(status);
      try {
        if (value == null) {
          if (status == missing) return null;
          final free = security.lookupFunction<
              Int32 Function(Pointer<Void>, Pointer<Uint8>),
              int Function(
                  Pointer<Void>, Pointer<Uint8>)>('SecKeychainItemFreeContent');
          try {
            return utf8.decode(data.value.asTypedList(size.value));
          } finally {
            free(nullptr, data.value);
          }
        }
        if (value.isEmpty) {
          if (status != missing) {
            check(security.lookupFunction<
                Int32 Function(Pointer<Void>),
                int Function(
                    Pointer<Void>)>('SecKeychainItemDelete')(item.value));
          }
          return null;
        }
        final secret = value.toNativeUtf8(allocator: arena);
        final n = secret.length;
        try {
          if (status == missing) {
            final add = security.lookupFunction<
                Int32 Function(
                    Pointer<Void>,
                    Uint32,
                    Pointer<Utf8>,
                    Uint32,
                    Pointer<Utf8>,
                    Uint32,
                    Pointer<Utf8>,
                    Pointer<Pointer<Void>>),
                int Function(
                    Pointer<Void>,
                    int,
                    Pointer<Utf8>,
                    int,
                    Pointer<Utf8>,
                    int,
                    Pointer<Utf8>,
                    Pointer<Pointer<Void>>)>('SecKeychainAddGenericPassword');
            check(add(nullptr, service.length, service, user.length, user, n,
                secret, nullptr));
          } else {
            final update = security.lookupFunction<
                Int32 Function(
                    Pointer<Void>, Pointer<Void>, Uint32, Pointer<Utf8>),
                int Function(Pointer<Void>, Pointer<Void>, int,
                    Pointer<Utf8>)>('SecKeychainItemModifyAttributesAndData');
            check(update(item.value, nullptr, n, secret));
          }
        } finally {
          secret.cast<Uint8>().asTypedList(n).fillRange(0, n, 0);
        }
        return null;
      } finally {
        if (item.value != nullptr) release(item.value);
      }
    });
  }
}
