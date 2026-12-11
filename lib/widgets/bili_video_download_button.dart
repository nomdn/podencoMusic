import 'package:material_ui/material_ui.dart';

import '../bili_api.dart';
import '../bili_video_download.dart';
import '../music_store.dart';


/// 视频下载按钮：显示当前下载状态 / 进度，点一下开始，进行中可取消。
///
/// 画质由播放器页面把当前 qn 和可用档位传进来：主按钮按当前档位下，
/// 旁边的清晰度菜单可以临时换一档再下。真正的取流/合并策略全在
/// [BiliVideoDownloader] 里，这里只负责展示结果和把错误说清楚。
class BiliVideoDownloadButton extends StatefulWidget {
  const BiliVideoDownloadButton({
    super.key,
    required this.bvid,
    this.title = '',
    this.author = '',
    this.qn,
    this.qualities = const [],
    this.qualityLabels = const [],
  });

  final String bvid;
  final String title;
  final String author;

  /// 播放器当前选中的清晰度（B站 qn）。null 时按 720P 下。
  final int? qn;

  /// 服务端实际能给的档位，用来渲染下载清晰度菜单。
  final List<int> qualities;

  /// 与 [qualities] 一一对应的文案，缺省时回落到 [BiliApi.qualityLabels]。
  final List<String> qualityLabels;

  @override
  State<BiliVideoDownloadButton> createState() =>
      _BiliVideoDownloadButtonState();
}

class _BiliVideoDownloadButtonState extends State<BiliVideoDownloadButton> {
  Future<void> _download(int qn) async {
    final path = await biliVideoDownloader.download(
      widget.bvid,
      title: widget.title,
      author: widget.author,
      qn: qn,
    );
    if (!mounted) return;
    final state = biliVideoDownloader.stateOf(widget.bvid);
    final messenger = ScaffoldMessenger.of(context);
    if (path != null) {
      // Android 上 path 是 MediaStore 的 content:// URI，直接甩给用户看没意义；
      // 告诉它落在系统影片目录，并给一个能直接打开该目录的入口。
      final storedAt = MusicStore.isSupported
          ? 'Movies/PodencoMusic'
          : path;
      messenger.showSnackBar(
        SnackBar(
          content: Text('视频已归档（${state.qualityLabel}）：$storedAt'),
          duration: const Duration(seconds: 5),
          action: MusicStore.isSupported
              ? SnackBarAction(
                  label: '打开目录',
                  onPressed: () => MusicStore.openVideoFolder(),
                )
              : null,
        ),
      );
    } else if (state.error != null) {
      messenger.showSnackBar(SnackBar(content: Text(state.error!)));
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: biliVideoDownloader,
      builder: (context, _) {
        final state = biliVideoDownloader.stateOf(widget.bvid);
        final running = state.status == BiliVideoDownloadStatus.running;

        if (running) {
          return Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    value: state.progress > 0 ? state.progress : null,
                    strokeWidth: 2,
                  ),
                ),
                const SizedBox(width: 10),
                Text(
                  '视频归档中 ${(state.progress * 100).round()}%',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => biliVideoDownloader.cancel(widget.bvid),
                  child: const Text('取消'),
                ),
              ],
            ),
          );
        }

        // 播放页已经拿过一份可用档位，直接复用，别再为下载多请求一次 playurl。
        // map 保住「qn → 文案」对应关系，排序后也不会串位。
        final qualityNames = <int, String>{
          for (var i = 0; i < widget.qualities.length; i++)
            widget.qualities[i]: i < widget.qualityLabels.length
                ? widget.qualityLabels[i]
                : (BiliApi.qualityLabels[widget.qualities[i]] ??
                    '${widget.qualities[i]}P'),
        };
        final options = qualityNames.keys.toList()
          ..sort((a, b) => b.compareTo(a));
        if (options.isEmpty) {
          options.add(64);
          qualityNames[64] = '720P';
        }
        final currentQn = widget.qn ?? 64;
        String labelOf(int qn) =>
            qualityNames[qn] ?? BiliApi.qualityLabels[qn] ?? '${qn}P';

        return Align(
          alignment: Alignment.centerLeft,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextButton.icon(
                onPressed: () => _download(currentQn),
                icon: const Icon(Icons.video_file_outlined, size: 18),
                label: Text(
                  state.status == BiliVideoDownloadStatus.done
                      ? '重新下载视频（上次 ${state.qualityLabel}）'
                      : '下载视频 · ${labelOf(currentQn)}',
                ),
              ),
              PopupMenuButton<int>(
                tooltip: '选择下载清晰度',
                icon: const Icon(Icons.high_quality, size: 18),
                initialValue: options.contains(currentQn) ? currentQn : null,
                onSelected: _download,
                itemBuilder: (_) => [
                  for (final qn in options)
                    PopupMenuItem<int>(
                      value: qn,
                      child: Text(labelOf(qn)),
                    ),
                  const PopupMenuDivider(),
                  const PopupMenuItem<int>(
                    value: -1,
                    enabled: false,
                    child: Text(
                      '桌面需 ffmpeg · 安卓用原生合流 · 不支持时回退 720P',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }
}
