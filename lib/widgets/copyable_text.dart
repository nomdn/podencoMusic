import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../models.dart';
import 'add_to_playlist_sheet.dart';

/// 复制一段文字，并给一句确认。
///
/// 连续复制时要先收起上一条 —— 否则提示会排队，连点几次就把界面顶住十几秒。
Future<void> copyToClipboard(
  BuildContext context,
  String text, {
  String label = '',
}) async {
  final value = text.trim();
  if (value.isEmpty) return;
  await Clipboard.setData(ClipboardData(text: value));
  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  messenger.hideCurrentSnackBar();
  messenger.showSnackBar(
    SnackBar(
      content: Text(label.isEmpty ? '已复制' : '已复制$label'),
      duration: const Duration(seconds: 2),
      behavior: SnackBarBehavior.floating,
    ),
  );
}

/// 一段可复制的文字：长按（触屏）或右键（桌面）复制。
///
/// 为什么不用 SelectionArea 把整页包起来：那会让页面里所有 Text 都能拖选，
/// 也会抢走列表项已有的长按手势（加入歌单）。这里只往需要的地方挂一个
/// 手势，范围清楚，也不影响别处交互。
class CopyableText extends StatelessWidget {
  const CopyableText(
    this.text, {
    super.key,
    this.style,
    this.label = '',
    this.textAlign,
    this.maxLines,
    this.overflow,
  });

  final String text;
  final TextStyle? style;
  final String label;
  final TextAlign? textAlign;
  final int? maxLines;
  final TextOverflow? overflow;

  @override
  Widget build(BuildContext context) {
    final child = Text(
      text,
      style: style,
      textAlign: textAlign,
      maxLines: maxLines,
      overflow: overflow,
    );
    if (text.trim().isEmpty) return child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onLongPress: () => copyToClipboard(context, text, label: label),
      onSecondaryTap: () => copyToClipboard(context, text, label: label),
      child: child,
    );
  }
}

/// 曲目条的通用长按菜单。
///
/// 原来列表项长按直接弹「加入歌单」，现在多一个复制入口 —— 歌名、艺人这些
/// 东西经常要拿去搜，但直接点一下是播放，没有别的下手的地方。
Future<void> showTrackActions(BuildContext context, Track track) async {
  final artists = track.artists.join(' / ');
  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (sheet) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.playlist_add),
            title: const Text('加入歌单'),
            onTap: () {
              Navigator.of(sheet).pop();
              showAddToPlaylistSheet(context, [track]);
            },
          ),
          ListTile(
            leading: const Icon(Icons.music_note_outlined),
            title: const Text('复制歌名'),
            enabled: track.name.isNotEmpty,
            onTap: () {
              Navigator.of(sheet).pop();
              copyToClipboard(context, track.name, label: '歌名');
            },
          ),
          if (artists.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.person_outline),
              title: const Text('复制艺人'),
              onTap: () {
                Navigator.of(sheet).pop();
                copyToClipboard(context, artists, label: '艺人');
              },
            ),
          if (track.name.isNotEmpty && artists.isNotEmpty)
            ListTile(
              leading: const Icon(Icons.copy_all_outlined),
              title: const Text('复制「歌名 / 艺人」'),
              onTap: () {
                Navigator.of(sheet).pop();
                copyToClipboard(
                  context,
                  '${track.name} / $artists',
                  label: '歌名与艺人',
                );
              },
            ),
        ],
      ),
    ),
  );
}
