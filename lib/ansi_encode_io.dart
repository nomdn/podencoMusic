import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

/// 把文本转成 **Windows 系统 ANSI 代码页**（CP_ACP）编码的字节。
///
/// 只为一件事存在：WAV 的 RIFF `LIST/INFO` 里没有编码字段，读的一方只能
/// 猜。Windows 资源管理器（以及一切 Win32 程序）按系统 ANSI 代码页解码，
/// 中文系统就是 GBK —— 写 UTF-8 进去会被显示成「鍗堝閽熸暡…」这种乱码。
/// 实测：UTF-8 写 INAM 后资源管理器读出的是乱码，改 GBK 后完全正常。
///
/// 不硬编码 GBK、而是问系统要 CP_ACP，是为了照顾两种情况：
///   · 非中文系统（英文 cp1252、日文 cp932）—— 该用哪个就是哪个；
///   · 开了「Beta: 使用 Unicode UTF-8」的系统 —— CP_ACP 会返回 65001，
///     此时等于 UTF-8，天然正确。
///
/// 非 Windows 返回 null，调用方回退 UTF-8（ffmpeg / VLC 都按 UTF-8 读 INFO）。
///
/// 字符在目标代码页里装不下时由系统替换成 `?`：INFO 只是给文件管理器看的
/// 次要副本，`id3 ` 块里那份 UTF-16 才是完整保真的主副本。
Uint8List? encodeAnsi(String text) {
  final fn = _wideCharToMultiByte();
  if (fn == null) return null;
  if (text.isEmpty) return Uint8List(0);

  // 每个 UTF-16 码元最多变成 4 字节 + 末尾 NUL，留够余量
  final capacity = text.length * 4 + 8;
  final wide = calloc<Uint16>(text.length + 1);
  final multi = calloc<Uint8>(capacity);
  try {
    final units = text.codeUnits;
    for (var i = 0; i < units.length; i++) {
      wide[i] = units[i];
    }
    wide[units.length] = 0;

    // cchWideChar = -1：源串以 NUL 结尾，返回值含结尾 NUL
    final written = fn(
      _cpAcp,
      0,
      wide,
      -1,
      multi,
      capacity,
      nullptr,
      nullptr,
    );
    if (written <= 1) return null; // 失败，或者只有结尾 NUL
    return Uint8List.fromList(multi.asTypedList(written - 1));
  } catch (_) {
    return null;
  } finally {
    calloc.free(wide);
    calloc.free(multi);
  }
}

/// CP_ACP = 0，Win32 约定「当前系统 ANSI 代码页」用 0 表示。
const int _cpAcp = 0;

typedef _WideCharToMultiByteNative = Int32 Function(
  Uint32 codePage,
  Uint32 flags,
  Pointer<Uint16> wide,
  Int32 wideLength,
  Pointer<Uint8> multi,
  Int32 multiLength,
  Pointer<Uint8> defaultChar,
  Pointer<Int32> usedDefault,
);

typedef _WideCharToMultiByteDart = int Function(
  int codePage,
  int flags,
  Pointer<Uint16> wide,
  int wideLength,
  Pointer<Uint8> multi,
  int multiLength,
  Pointer<Uint8> defaultChar,
  Pointer<Int32> usedDefault,
);

_WideCharToMultiByteDart? _cached;
bool _resolved = false;

_WideCharToMultiByteDart? _wideCharToMultiByte() {
  if (_resolved) return _cached;
  _resolved = true;
  if (!Platform.isWindows) return null;
  try {
    _cached = DynamicLibrary.open(
      'kernel32.dll',
    ).lookupFunction<_WideCharToMultiByteNative, _WideCharToMultiByteDart>(
      'WideCharToMultiByte',
    );
  } catch (_) {
    _cached = null;
  }
  return _cached;
}
