import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme_seed.dart';

/// 选主题色：预设点选 + HSV 三条滑杆 + 十六进制输入。
///
/// 没有引第三方取色器。需要的只是「选一个不透明色」，三条滑杆加一个
/// 十六进制输入框就能覆盖，少一个依赖少一份构建风险。
Future<Color?> showThemeColorDialog(
  BuildContext context, {
  required Color initial,
}) {
  return showDialog<Color>(
    context: context,
    builder: (_) => _ThemeColorDialog(initial: initial),
  );
}

class _ThemeColorDialog extends StatefulWidget {
  const _ThemeColorDialog({required this.initial});

  final Color initial;

  @override
  State<_ThemeColorDialog> createState() => _ThemeColorDialogState();
}

class _ThemeColorDialogState extends State<_ThemeColorDialog> {
  late HSVColor _hsv = HSVColor.fromColor(widget.initial);
  late final TextEditingController _hex = TextEditingController(
    text: ThemeSeedStore.toHex(widget.initial).substring(1),
  );

  /// 输入框里是不是一个完整的六位色号。不满六位时「确定」不可用，
  /// 否则用户敲了三个字符点确定，会拿到上一次的合法颜色而不自知。
  bool _hexComplete = true;

  @override
  void dispose() {
    _hex.dispose();
    super.dispose();
  }

  void _applyHsv(HSVColor hsv) {
    setState(() {
      _hsv = hsv;
      _hex.text = ThemeSeedStore.toHex(hsv.toColor()).substring(1);
      _hexComplete = true;
    });
  }

  void _onHexChanged(String raw) {
    final text = raw.trim();
    if (text.length != 6) {
      setState(() => _hexComplete = false);
      return;
    }
    final rgb = int.tryParse(text, radix: 16);
    if (rgb == null) {
      setState(() => _hexComplete = false);
      return;
    }
    setState(() {
      _hsv = HSVColor.fromColor(Color(0xFF000000 | rgb));
      _hexComplete = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final current = _hsv.toColor();

    return AlertDialog(
      title: const Text('主题色'),
      // 不写死宽度：AlertDialog 已经给了「屏幕宽 - 边距」的约束，Column 的
      // stretch 会吃满它。写死 320 在 320dp 宽的机器上会溢出。
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: current,
                    shape: BoxShape.circle,
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _hex,
                    maxLength: 6,
                    textCapitalization: TextCapitalization.characters,
                    decoration: InputDecoration(
                      prefixText: '#',
                      isDense: true,
                      counterText: '',
                      border: const OutlineInputBorder(),
                      hintText: 'E8B33C',
                      errorText: _hexComplete ? null : '需要 6 位十六进制',
                    ),
                    inputFormatters: const [_HexFormatter()],
                    onChanged: _onHexChanged,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _SliderRow(
              label: '色相',
              value: _hsv.hue / 360,
              gradient: LinearGradient(
                colors: [
                  for (var h = 0; h <= 360; h += 60)
                    HSVColor.fromAHSV(1, h.toDouble(), 1, 1).toColor(),
                ],
              ),
              onChanged: (v) => _applyHsv(_hsv.withHue(v * 360)),
            ),
            _SliderRow(
              label: '饱和',
              value: _hsv.saturation,
              gradient: LinearGradient(
                colors: [
                  HSVColor.fromAHSV(1, _hsv.hue, 0, _hsv.value).toColor(),
                  HSVColor.fromAHSV(1, _hsv.hue, 1, _hsv.value).toColor(),
                ],
              ),
              onChanged: (v) => _applyHsv(_hsv.withSaturation(v)),
            ),
            _SliderRow(
              label: '明度',
              value: _hsv.value,
              gradient: LinearGradient(
                colors: [
                  HSVColor.fromAHSV(1, _hsv.hue, _hsv.saturation, 0).toColor(),
                  HSVColor.fromAHSV(1, _hsv.hue, _hsv.saturation, 1).toColor(),
                ],
              ),
              onChanged: (v) => _applyHsv(_hsv.withValue(v)),
            ),
            const SizedBox(height: 12),
            Text(
              '预设',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 10,
              runSpacing: 10,
              children: [
                for (final seed in themeSeeds)
                  InkWell(
                    key: ValueKey('theme-seed-${seed.id}'),
                    borderRadius: BorderRadius.circular(20),
                    onTap: () => _applyHsv(HSVColor.fromColor(seed.color)),
                    child: Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: seed.color,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: seed.color == current
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outlineVariant,
                          width: seed.color == current ? 2 : 1,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _hexComplete
              ? () => Navigator.of(context).pop(_hsv.toColor())
              : null,
          child: const Text('确定'),
        ),
      ],
    );
  }
}

/// 带渐变轨道的滑杆：Slider 的轨道设成透明，渐变由底层 Container 画。
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.gradient,
    required this.onChanged,
  });

  final String label;
  final double value;
  final Gradient gradient;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        SizedBox(
          width: 40,
          child: Text(label, style: theme.textTheme.bodySmall),
        ),
        Expanded(
          child: SizedBox(
            height: 36,
            child: Stack(
              alignment: Alignment.center,
              children: [
                Container(
                  height: 10,
                  margin: const EdgeInsets.symmetric(horizontal: 12),
                  decoration: BoxDecoration(
                    gradient: gradient,
                    borderRadius: BorderRadius.circular(5),
                    border: Border.all(color: theme.colorScheme.outlineVariant),
                  ),
                ),
                SliderTheme(
                  data: SliderTheme.of(context).copyWith(
                    trackHeight: 10,
                    activeTrackColor: Colors.transparent,
                    inactiveTrackColor: Colors.transparent,
                    thumbColor: Colors.white,
                    overlayColor: theme.colorScheme.primary.withValues(
                      alpha: 0.12,
                    ),
                    thumbShape: const RoundSliderThumbShape(
                      enabledThumbRadius: 9,
                      elevation: 2,
                      pressedElevation: 3,
                    ),
                  ),
                  child: Slider(value: value, onChanged: onChanged),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 只放行十六进制字符。粘贴 `#E8B33C` 时把 `#` 和空白滤掉。
class _HexFormatter extends TextInputFormatter {
  const _HexFormatter();

  @override
  TextEditingValue formatEditUpdate(
    TextEditingValue oldValue,
    TextEditingValue newValue,
  ) {
    final filtered = newValue.text
        .replaceAll(RegExp(r'[#\s]'), '')
        .replaceAll(RegExp(r'[^0-9a-fA-F]'), '')
        .toUpperCase();
    final text = filtered.length > 6 ? filtered.substring(0, 6) : filtered;
    return TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
  }
}
