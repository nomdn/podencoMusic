import 'package:material_ui/material_ui.dart';

/// 应用主题：Material 3 默认外观，整套配色由一颗种子色推导。
///
/// 单独抽成函数而不是写死在 `PodencoApp` 里，一是种子色现在用户可改，
/// 二是想给出一份可以直接断言的结果（`appTheme(seed, light).colorScheme`
/// 该跟着种子变），不用把整个 App 树拉起来才测得到。
///
/// 特意保持 Material 3 默认：不改圆角、不改字体、不叠渐变。种子色之外
/// 的一切交给框架推导。
ThemeData appTheme(Color seed, Brightness brightness) => ThemeData(
  colorScheme: ColorScheme.fromSeed(seedColor: seed, brightness: brightness),
);
