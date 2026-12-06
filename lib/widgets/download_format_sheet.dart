import 'package:material_ui/material_ui.dart';

import '../download_format.dart';

/// 长按 / 右键下载按钮时弹出的格式选择。
///
/// 返回值是这一次要用的格式；用户点外面关掉就是 null（照旧不下）。
Future<DownloadFormat?> showDownloadFormatSheet(
  BuildContext context, {
  required String trackName,
}) {
  return showModalBottomSheet<DownloadFormat>(
    context: context,
    showDragHandle: true,
    builder: (sheetContext) {
      final theme = Theme.of(sheetContext).colorScheme;
      final current = DownloadFormatStore.value;

      return SafeArea(
        // 面板高度受窗口限制（矮屏、横屏、小窗口），内容比它高时给它滚动，
        // 而不是让 Column 溢出 —— 溢出的部分会被裁掉，等于选项点不到。
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '下载格式',
                      style: Theme.of(sheetContext).textTheme.titleMedium,
                    ),
                    const SizedBox(height: 2),
                    Text(
                      trackName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(sheetContext).textTheme.bodySmall
                          ?.copyWith(color: theme.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
              for (final format in DownloadFormat.values)
                ListTile(
                  contentPadding: const EdgeInsets.symmetric(horizontal: 24),
                  leading: Icon(switch (format) {
                    DownloadFormat.source => Icons.file_present_outlined,
                    DownloadFormat.mp3 => Icons.audiotrack,
                    DownloadFormat.wav => Icons.graphic_eq,
                  }),
                  title: Text(format.label),
                  subtitle: Text(format.description),
                  trailing: format == current
                      ? Text(
                          '默认',
                          style: TextStyle(color: theme.primary, fontSize: 12),
                        )
                      : null,
                  onTap: () => Navigator.of(sheetContext).pop(format),
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 8, 24, 16),
                child: Text(
                  '塞壬每首歌只提供一种格式，换成另一种会在本地转码，'
                  '多花几秒到十几秒。B站音轨是 M4A，不参与转换。',
                  style: Theme.of(sheetContext).textTheme.bodySmall
                      ?.copyWith(color: theme.onSurfaceVariant, height: 1.4),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
