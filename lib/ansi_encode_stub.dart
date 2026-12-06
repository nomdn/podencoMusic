import 'dart:typed_data';

/// 拿不到系统 ANSI 代码页（非 Windows / 网页）：返回 null，调用方用 UTF-8。
Uint8List? encodeAnsi(String text) => null;
