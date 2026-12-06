// 按平台选择实现：Windows 走 Win32 的 ANSI 代码页，其余平台没有这个概念。
export 'ansi_encode_stub.dart' if (dart.library.io) 'ansi_encode_io.dart';
