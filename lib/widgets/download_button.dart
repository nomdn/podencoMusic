import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:material_ui/material_ui.dart';

import '../bili_api.dart';
import '../download_format.dart';
import '../downloader.dart';
import '../models.dart';
import '../music_store.dart';
import '../web_download.dart';
import 'download_format_sheet.dart';

/// 单曲下载按钮。四种状态：未下载 / 排队（时钟）/ 下载中（进度环）/ 已下载（对勾）。
class DownloadButton extends StatelessWidget {
  const DownloadButton({super.key, required this.track, this.iconSize = 20});

  final Track track;
  final double iconSize;

  // 每个 Platform 判断都要先挡 kIsWeb：Web 编译目标上 dart:io 的
  // Platform.isXxx 会抛 Unsupported operation（实测下载完成后崩在这里）
  bool get _canOpenFolder =>
      !kIsWeb &&
      (MusicStore.isSupported ||
          Platform.isWindows ||
          Platform.isMacOS ||
          Platform.isLinux);

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    // B站音轨在 Web 上默认下不了：CDN 要求 Referer，浏览器加不了，
    // 跨域还会被拦。配了反代之后这条限制就没了 —— 取流由服务端代劳，
    // 浏览器只面对一个同源的普通下载地址。
    if (kIsWeb && track.isBili && !BiliApi.proxyEnabled) {
      return const SizedBox.shrink();
    }

    // Web：只有支持 File System Access 的浏览器（Chrome / Edge 系）才
    // 显示下载按钮，其余浏览器没有文件下载能力，保持隐藏
    if (kIsWeb && !webFsSupported) return const SizedBox.shrink();

    return ListenableBuilder(
      listenable: downloader,
      builder: (context, _) {
        final state = downloader.stateOf(track.cid);

        if (state.isRunning) {
          return SizedBox(
            width: iconSize + 16,
            height: iconSize + 16,
            child: Center(
              child: SizedBox(
                width: 18,
                height: 18,
                child: CircularProgressIndicator(
                  // progress 为 0 说明服务端没给 Content-Length，转成不确定进度
                  value: state.progress > 0 ? state.progress : null,
                  strokeWidth: 2,
                ),
              ),
            ),
          );
        }

        final done = state.isDone || downloader.isDownloaded(track);
        final queued = state.isQueued;

        final hint = done
            ? '已在本地（长按 / 右键可另存其它格式）'
            : queued
                ? '排队中'
                : '下载（长按或右键选择格式）';

        final button = IconButton(
          // 排队中的歌点了没反应（download 会拒绝重入），干脆禁用
          onPressed: queued ? null : () => _start(context),
          iconSize: iconSize,
          icon: Icon(
            done
                ? Icons.download_done
                : queued
                    ? Icons.schedule
                    : Icons.download_outlined,
          ),
          color: done ? scheme.primary : null,
          // 不用 IconButton 自带的 tooltip：它在**所有平台**上默认把长按
          // 当作「显示提示」（Tooltip._defaultTriggerMode = longPress），
          // 长按手势会被它抢走，我们外面那层 GestureDetector 收不到事件。
          // 桌面端靠右键走，看不出来；触屏上就成了「长按没反应」。
          tooltip: null,
        );

        // 点击 = 按默认格式下载；长按（触屏）/ 右键（鼠标）弹格式选择。
        // tooltip 改成手动触发，悬浮时照常显示，长按则让给格式菜单。
        return GestureDetector(
          onLongPress: queued ? null : () => _pickFormat(context),
          onSecondaryTap: queued ? null : () => _pickFormat(context),
          child: Tooltip(
            message: hint,
            triggerMode: TooltipTriggerMode.manual,
            child: button,
          ),
        );
      },
    );
  }

  /// 长按 / 右键：选这一次要用什么格式，不影响设置里的默认值。
  Future<void> _pickFormat(BuildContext context) async {
    final choice = await showDownloadFormatSheet(
      context,
      trackName: track.name.isEmpty ? '未命名曲目' : track.name,
    );
    if (choice == null || !context.mounted) return;
    await _start(context, format: choice);
  }

  Future<void> _start(BuildContext context, {DownloadFormat? format}) async {
    final messenger = ScaffoldMessenger.of(context);

    // 已经下过了、而且是走默认格式点的，就只是把路径再报一遍。
    // 明确指定了格式时不走这条 —— 用户可能就是想要另一种格式的副本。
    if (format == null && downloader.stateOf(track.cid).isDone) {
      final path = downloader.stateOf(track.cid).path;
      _toastSaved(messenger, path ?? '');
      return;
    }

    final path = await downloader.download(track, format: format);
    if (path == null) {
      final state = downloader.stateOf(track.cid);
      final error = state.error ?? '音轨归档失败';
      messenger.showSnackBar(SnackBar(content: Text(error)));
      return;
    }
    _toastSaved(messenger, path, note: downloader.stateOf(track.cid).note);
  }

  void _toastSaved(
    ScaffoldMessengerState messenger,
    String path, {
    String? note,
  }) {
    // Web 的「path」其实是落进授权目录的文件名，说法得跟着变
    final message = kIsWeb
        ? '已归档至授权下载目录：$path'
        : path.startsWith('content://')
        ? '已归档至系统音乐库 · Music/PodencoMusic'
        : '已归档：$path';

    messenger.hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(note == null ? message : '$message\n$note'),
        duration: Duration(seconds: note == null ? 6 : 9),
        action: _canOpenFolder
            ? SnackBarAction(
                label: '打开归档目录',
                onPressed: () => downloader.openFolder(),
              )
            : null,
      ),
    );
  }
}
