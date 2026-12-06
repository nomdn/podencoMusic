import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podenco_music/app_theme.dart';
import 'package:podenco_music/theme_seed.dart';

void main() {
  group('ThemeSeedStore 存取', () {
    test('每个预设色都能原样存下来再读回来', () {
      for (final seed in themeSeeds) {
        expect(ThemeSeedStore.parseHex(ThemeSeedStore.toHex(seed.color)), seed.color);
      }
    });

    test('色号格式固定为 #RRGGBB，大写', () {
      expect(ThemeSeedStore.toHex(defaultSeedColor), '#E8B33C');
      expect(ThemeSeedStore.toHex(const Color(0xFF000000)), '#000000');
      // alpha 不参与存储：种子色带透明度没有意义
      expect(ThemeSeedStore.toHex(const Color(0x80E8B33C)), '#E8B33C');
    });

    test('缺失或损坏的配置回落到默认色', () {
      expect(ThemeSeedStore.parseHex(null), defaultSeedColor);
      expect(ThemeSeedStore.parseHex(''), defaultSeedColor);
      expect(ThemeSeedStore.parseHex('#GGGGGG'), defaultSeedColor);
      expect(ThemeSeedStore.parseHex('#12345'), defaultSeedColor);
      // 合法但非预设：可以读出来，只是没有名字
      expect(ThemeSeedStore.parseHex('3F5C8C'), const Color(0xFF3F5C8C));
    });

    test('显示名：预设给名字，非预设给色号', () {
      expect(ThemeSeedStore.nameOf(defaultSeedColor), '琥珀');
      expect(ThemeSeedStore.nameOf(const Color(0xFF3F5C8C)), '#3F5C8C');
    });

    test('预设 id 唯一，且默认色在其中', () {
      final ids = themeSeeds.map((s) => s.id).toSet();
      expect(ids.length, themeSeeds.length);
      expect(themeSeeds.any((s) => s.color == defaultSeedColor), isTrue);
    });
  });

  group('appTheme', () {
    test('换种子色，推导出的主色跟着变', () {
      final amber = appTheme(defaultSeedColor, Brightness.light);
      final indigo = appTheme(const Color(0xFF40598C), Brightness.light);
      expect(amber.colorScheme.primary, isNot(indigo.colorScheme.primary));
    });

    test('亮暗是两套方案', () {
      final light = appTheme(defaultSeedColor, Brightness.light);
      final dark = appTheme(defaultSeedColor, Brightness.dark);
      expect(light.brightness, Brightness.light);
      expect(dark.brightness, Brightness.dark);
      expect(light.colorScheme.surface, isNot(dark.colorScheme.surface));
    });

    test('同一个种子色，结果稳定（可以缓存）', () {
      final a = appTheme(defaultSeedColor, Brightness.light);
      final b = appTheme(defaultSeedColor, Brightness.light);
      expect(a.colorScheme.primary, b.colorScheme.primary);
      expect(a, b);
    });
  });
}
