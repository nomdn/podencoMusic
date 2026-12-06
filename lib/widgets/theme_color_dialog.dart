import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme_seed.dart';

/// 选主题色：一个十六进制输入框 + 一排预设色。
///
/// 没做滑杆。种子色是给整套 Material 3 配色当输入的，用户心里通常已经
/// 有一个色号，或者只想从预设里挑一个；三段滑杆调出同一个颜色要多点十几次，
/// 反而挡路。要精确值就直接敲，要省事就点预设。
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
  late Color _color = widget.initial;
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

  void _select(Color color) {
    setState(() {
      _color = color;
      _hex.text = ThemeSeedStore.toHex(color).substring(1);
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
      _color = Color(0xFF000000 | rgb);
      _hexComplete = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AlertDialog(
      title: const Text('主题色'),
      // 不写死宽度：AlertDialog 已经给了「屏幕宽 - 边距」的约束，Column 的
      // stretch 会吃满它。写死具体值在 320dp 宽的机器上会溢出。
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: _color,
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
                  onTap: () => _select(seed.color),
                  child: Container(
                    width: 30,
                    height: 30,
                    decoration: BoxDecoration(
                      color: seed.color,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: seed.color == _color
                            ? theme.colorScheme.primary
                            : theme.colorScheme.outlineVariant,
                        width: seed.color == _color ? 2 : 1,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: _hexComplete
              ? () => Navigator.of(context).pop(_color)
              : null,
          child: const Text('确定'),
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
