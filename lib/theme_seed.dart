import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 一个可选的主题种子色。
class ThemeSeed {
  const ThemeSeed(this.id, this.name, this.color);

  /// 稳定标识。改显示名不会破坏已存的偏好（和 DownloadFormat.id 同样的考虑）。
  final String id;

  /// 显示名用颜色本身的名字 —— 「主题 1 / 主题 2」这种编号不提供任何信息。
  final String name;

  final Color color;
}

/// 默认种子色：琥珀，跟塞壬的黄色调对得上。
const Color defaultSeedColor = Color(0xFFE8B33C);

/// 预设色。挑的都是饱和度不高的中性色 —— Material 3 会由种子推导出几十个
/// 角色色，种子越艳，推导出的容器色、表面色越容易过饱和，浅色尤其明显。
/// 这些颜色在浅色和深色下都能站得住。
const List<ThemeSeed> themeSeeds = [
  ThemeSeed('amber', '琥珀', defaultSeedColor),
  ThemeSeed('sand', '砂岩', Color(0xFFC09A6B)),
  ThemeSeed('clay', '赤陶', Color(0xFFB4674E)),
  ThemeSeed('moss', '苔绿', Color(0xFF6E8B5A)),
  ThemeSeed('celadon', '青瓷', Color(0xFF3E8E8A)),
  ThemeSeed('indigo', '靛蓝', Color(0xFF40598C)),
  ThemeSeed('violet', '紫藤', Color(0xFF7C6BA6)),
  ThemeSeed('graphite', '石墨', Color(0xFF4B4B4B)),
];

/// 主题种子色的读写。用 [notifier] 是为了让设置页、`MaterialApp` 都跟着变，
/// 不用各自再读一次盘。
class ThemeSeedStore {
  static const _key = 'theme_seed_v1';

  static final ValueNotifier<Color> notifier = ValueNotifier(defaultSeedColor);

  static Color get value => notifier.value;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      notifier.value = parseHex(prefs.getString(_key));
    } catch (_) {
      // 读不出来就用默认色，不该因为这个阻止启动
    }
  }

  static Future<void> set(Color color) async {
    notifier.value = color;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, toHex(color));
    } catch (_) {
      // 内存里已经换了，这次没落盘而已
    }
  }

  /// `#RRGGBB`。只存 RGB：种子色的 alpha 恒为 FF，带透明度没有意义。
  static String toHex(Color color) {
    final rgb = color.toARGB32() & 0xFFFFFF;
    return '#${rgb.toRadixString(16).padLeft(6, '0').toUpperCase()}';
  }

  /// 解析失败一律回落到默认色 —— 配置坏了不该让界面变成随机颜色。
  static Color parseHex(String? raw) {
    if (raw == null) return defaultSeedColor;
    final text = raw.trim().replaceFirst('#', '');
    if (text.length != 6) return defaultSeedColor;
    final rgb = int.tryParse(text, radix: 16);
    if (rgb == null) return defaultSeedColor;
    return Color(0xFF000000 | rgb);
  }

  /// 当前颜色的显示名。不是预设值（理论上不该发生）就直接显示色号。
  static String nameOf(Color color) {
    for (final seed in themeSeeds) {
      if (seed.color == color) return seed.name;
    }
    return toHex(color);
  }
}
