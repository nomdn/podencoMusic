import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';

import 'bili_api.dart';
import 'music_store.dart';
import 'web_download.dart';

/// B站视频下载服务。
///
/// 和音频下载（[Downloader]）刻意分开：视频的目标格式是「能看的 mp4」，
/// 而音频下载要写 ID3 标签、进系统音乐库，两条管线的落盘和元数据完全不同。
///
/// 画质策略：
///   · 由调用方传入 qn（16/32/64/80/112/120），和播放器共用同一套 B站档位；
///   · 桌面端：检测到 ffmpeg 就下 dash 音视频双轨，合成用户选的档位；
///   · Android：用系统 MediaExtractor + MediaMuxer 原生合流，不依赖 ffmpeg，
///     同样能下 DASH 高清；合流失败会明确报错，用户可以改选 720P 重试；
///   · Web：只有合并流（fnval=1），B站硬性封顶 720P —— 选更高档服务端会
///     降级，文件名写它实际返回的清晰度，不假装下到了 4K；
///   · Android 落盘：先写应用缓存，完成后经 MediaStore.Video 归档到
///     Movies/PodencoMusic，因此文件管理器 / 相册里直接可见，私有目录不残留。
///
/// 一次视频下载的状态。
enum BiliVideoDownloadStatus { idle, running, done, failed }

class BiliVideoDownloadState {
  const BiliVideoDownloadState({
    this.status = BiliVideoDownloadStatus.idle,
    this.progress = 0,
    this.path,
    this.error,
    this.qualityLabel = '',
    this.merging = false,
  });

  final BiliVideoDownloadStatus status;

  /// 0~1
  final double progress;
  final String? path;
  final String? error;

  /// 实际画质文案（"720P" / "1080P" / "4K"），完成后给用户看
  final String qualityLabel;

  /// 两条轨都下完、正在合成 mp4 / 归档进影片库。这一步没有可报的进度，
  /// 长片要几十秒，界面得说清楚在干什么，不然停在 100% 像卡死。
  final bool merging;
}

/// Android 原生 DASH 合流：MediaExtractor + MediaMuxer。
///
/// 和 MusicStore 共用同一个 MethodChannel，只是方法不同。这里只传文件路径，
/// 视频字节不经过 MethodChannel —— 几十 MB 的 sample 过桥会非常慢。
class VideoMuxer {
  static const _channel = MethodChannel('com.mint.podencomusic/storage');

  static bool get isSupported => !kIsWeb && Platform.isAndroid;

  static Future<bool> muxToMp4({
    required String videoPath,
    required String audioPath,
    required String outputPath,
  }) async {
    if (!isSupported) return false;
    try {
      // 原生端成功时回的是输出路径（String），不是 bool —— 用 bool 接会抛
      // TypeError 被下面吞掉，结果每次都当成合流失败回退 720P。
      final out = await _channel.invokeMethod<String>('muxDashToMp4', {
        'videoPath': videoPath,
        'audioPath': audioPath,
        'outputPath': outputPath,
      });
      return out != null && out.isNotEmpty;
    } catch (e) {
      debugPrint('[bili-video-download] 原生合流失败：$e');
      return false;
    }
  }
}

/// 原生合流失败时抛出的内部信号：外层收到后用合并流重试一次。
class _MuxFallback implements Exception {
  const _MuxFallback();
}

class BiliVideoDownloader extends ChangeNotifier {
  final Map<String, BiliVideoDownloadState> _states = {};
  final Map<String, http.Client> _clients = {};
  final Set<String> _cancelled = {};

  BiliVideoDownloadState stateOf(String bvid) =>
      _states[bvid] ?? const BiliVideoDownloadState();

  /// 系统里有没有 ffmpeg。只探测一次并缓存。
  /// 桌面端才可能为 true（移动端/Web 一律 false）。
  String? _ffmpegPath;
  Future<String?> ffmpegPath() async {
    final cached = _ffmpegPath;
    if (cached != null) return cached.isEmpty ? null : cached;
    String? found;
    if (!kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      final candidates = Platform.isWindows
          ? ['ffmpeg', r'C:\ffmpeg\bin\ffmpeg.exe', r'C:\Program Files\ffmpeg\bin\ffmpeg.exe']
          : ['ffmpeg', '/usr/bin/ffmpeg', '/usr/local/bin/ffmpeg', '/opt/homebrew/bin/ffmpeg'];
      for (final c in candidates) {
        try {
          final r = await Process.run(
            c,
            ['-version'],
            stdoutEncoding: utf8,
            stderrEncoding: utf8,
          );
          if (r.exitCode == 0) {
            found = c;
            break;
          }
        } catch (_) {
          // 这个候选不存在，试下一个
        }
      }
    }
    _ffmpegPath = found ?? '';
    return found;
  }

  void cancel(String bvid) {
    _cancelled.add(bvid);
    _clients[bvid]?.close();
  }

  /// 下载一个视频。返回最终文件路径，失败返回 null。
  ///
  /// [qn] 是 B站清晰度 id，缺省 720P。调用方传的值服务端给不到时会自动
  /// 降档，[BiliVideoDownloadState.qualityLabel] 写的是实际拿到的档位。
  Future<String?> download(
    String bvid, {
    String title = '',
    String author = '',
    int qn = 64,

    /// 内部重试用：强制走 B站合并流（720P），不再尝试 DASH 合流。
    bool forceMuxed = false,
  }) async {
    if (_states[bvid]?.status == BiliVideoDownloadStatus.running) return null;
    _cancelled.remove(bvid);
    _publish(bvid, const BiliVideoDownloadState(status: BiliVideoDownloadStatus.running));

    try {
      final wantedQn = qn > 0 ? qn : 64;
      final ffmpeg = await ffmpegPath();
      // Android 用原生 MediaMuxer，不需要系统装 ffmpeg 也能下 DASH 高清
      final canDash = !forceMuxed && (ffmpeg != null || VideoMuxer.isSupported);

      late String url;
      late String label;
      String? audioUrl; // 非 null 表示走 dash 双轨，需要合流

      // 合并流：Web 上 videoStream 已包好反代（浏览器设不了 Referer）。
      // forceMuxed 保证和播放器那条 DASH 路径分开 —— 下载只有单段，
      // DASH 视频轨没声音，合不了就不能用。
      Future<({String url, String label})> muxedStream() async {
        final stream = await BiliApi.videoStream(
          bvid,
          qn: wantedQn,
          forceMuxed: true,
        );
        return (
          url: stream.url,
          // 服务端没给 quality 时别拿请求值冒充：合并流最高就 720P，
          // 请求 1080P+ 结果写成「1080P+」正是文件头说的「假装下到了」。
          label: qualityLabelOf(
            stream.quality > 0 ? stream.quality : (wantedQn < 64 ? wantedQn : 64),
          ),
        );
      }

      if (canDash) {
        try {
          final dash = await BiliApi.dashStreams(bvid, preferQn: wantedQn);
          url = dash.videoUrls.first;
          audioUrl = dash.audioUrls.first;
          label = qualityLabelOf(dash.quality > 0 ? dash.quality : wantedQn);
        } catch (e) {
          // DASH 拿不到（未登录 / 视频本身没有分流）时别直接判失败，
          // 退回 B站合并流，至少 720P 还能下。
          debugPrint('[bili-video-download] DASH 不可用，回退合并流：$e');
          final muxed = await muxedStream();
          url = muxed.url;
          label = muxed.label;
        }
      } else {
        final muxed = await muxedStream();
        url = muxed.url;
        label = muxed.label;
      }

      // 文件名主干（清理非法字符）
      final stem = _safeName(author.isEmpty ? title : '$author - $title');
      final fileName = '${stem.isEmpty ? bvid : stem}_$label.mp4';

      String location;
      if (kIsWeb) {
        // Web：只能下单段，走 File System Access
        if (!webFsSupported) {
          throw const BiliException('当前浏览器不支持文件下载（需 Chrome / Edge）');
        }
        if (!await webFs.ensureDirectoryAccess()) {
          throw const BiliException('未选择 / 未授权下载目录');
        }
        location = await webFs.writeFileFromUrl(
          url: url,
          fileName: fileName,
          handle: webFs.createDownloadHandle(),
          onProgress: (p) => _publishProgress(bvid, p),
        );
      } else {
        // Android 不能直接用 dart:io 写公共目录，先落缓存再交给 MediaStore；
        // 桌面端维持原来的「下载目录/PodencoMusic」直写。
        final archiveToMediaStore = MusicStore.isSupported;
        final dir = archiveToMediaStore
            ? await getTemporaryDirectory()
            : await _targetDir();
        final target = File('${dir.path}${Platform.pathSeparator}$fileName');

        if (!archiveToMediaStore &&
            await target.exists() &&
            await target.length() > 64 * 1024) {
          _publish(bvid, BiliVideoDownloadState(
            status: BiliVideoDownloadStatus.done,
            progress: 1,
            path: target.path,
            qualityLabel: label,
          ));
          return target.path;
        }

        final highAudio = audioUrl;
        try {
          if (highAudio != null && canDash) {
            // 下视频轨和音轨两份临时文件，再合成一个 mp4（不重编码，快）
            final tempDir = await Directory.systemTemp.createTemp('podenco_vid_');
            try {
              final videoFile = File('${tempDir.path}${Platform.pathSeparator}video.m4s');
              final audioFile = File('${tempDir.path}${Platform.pathSeparator}audio.m4s');
              await _streamToFile(url, videoFile, bvid, 0.5);
              if (_isCancelled(bvid)) return null;
              await _streamToFile(highAudio, audioFile, bvid, 0.5, offset: 0.5);
              if (_isCancelled(bvid)) return null;
              _publishMerging(bvid);

              if (ffmpeg != null) {
                await _mergeWithFfmpeg(
                  ffmpeg,
                  videoFile.path,
                  audioFile.path,
                  target.path,
                );
              } else {
                // Android：系统是 MediaExtractor + MediaMuxer，合流结果直接
                // 写 target，后面照旧交给 MediaStore 归档进 Movies。
                final ok = await VideoMuxer.muxToMp4(
                  videoPath: videoFile.path,
                  audioPath: audioFile.path,
                  outputPath: target.path,
                );
                if (!ok) {
                  // MediaExtractor 在部分 ROM 上读不了 fMP4；不是用户选错，
                  // 外层改用合并流重试一次，别让用户自己再点一遍。
                  throw const _MuxFallback();
                }
              }
            } finally {
              try {
                await tempDir.delete(recursive: true);
              } catch (_) {}
            }
          } else {
            // 720P 单段：直接流式写
            await _streamToFile(url, target, bvid, 1);
          }

          // 原生合流 / ffmpeg 一旦开始就停不下来，取消按钮在这期间点下去
          // 只是记了一笔。合完再看一眼：已取消就别归档，产物也删掉。
          if (_isCancelled(bvid)) {
            try {
              if (await target.exists()) await target.delete();
            } catch (_) {}
            return null;
          }

          if (archiveToMediaStore) {
            // 复制进影片库同样没有进度可报
            _publishMerging(bvid);
            final saved = await MusicStore.saveVideo(
              sourcePath: target.path,
              fileName: fileName,
              mimeType: 'video/mp4',
            );
            if (saved == null) {
              throw const BiliException('归档至影片库失败');
            }
            location = saved;
          } else {
            location = target.path;
          }
        } finally {
          // 归档完（或失败后）都别在应用缓存里留一份视频副本
          if (archiveToMediaStore) {
            try {
              if (await target.exists()) await target.delete();
            } catch (_) {}
          }
        }
      }

      _publish(bvid, BiliVideoDownloadState(
        status: BiliVideoDownloadStatus.done,
        progress: 1,
        path: location,
        qualityLabel: label,
      ));
      return location;
    } on _MuxFallback {
      // 合流期间用户点了取消：别再自动改下 720P
      if (_isCancelled(bvid)) return null;
      _publish(bvid, const BiliVideoDownloadState());
      return download(
        bvid,
        title: title,
        author: author,
        qn: qn,
        forceMuxed: true,
      );
    } on BiliException catch (e) {
      _fail(bvid, e.message);
      return null;
    } catch (e) {
      debugPrint('[bili-video-download] $bvid 失败：$e');
      _fail(bvid, '$e');
      return null;
    } finally {
      _clients.remove(bvid);
    }
  }

  bool _isCancelled(String bvid) {
    if (_cancelled.remove(bvid)) {
      _publish(bvid, const BiliVideoDownloadState());
      return true;
    }
    return false;
  }

  void _fail(String bvid, String error) {
    if (_isCancelled(bvid)) return;
    _publish(bvid, BiliVideoDownloadState(
      status: BiliVideoDownloadStatus.failed,
      error: error,
    ));
  }

  Future<Directory> _targetDir() async {
    Directory? base;
    if (Platform.isWindows || Platform.isMacOS || Platform.isLinux) {
      base = await getDownloadsDirectory();
    }
    base ??= await getApplicationDocumentsDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}PodencoMusic');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// 流式写文件。 [weight] 是本段占总进度的权重，[offset] 是起始进度。
  Future<void> _streamToFile(
    String url,
    File target,
    String bvid,
    double weight, {
    double offset = 0,
  }) async {
    final request = http.Request('GET', Uri.parse(url));
    request.headers.addAll(BiliApi.streamHeaders(bvid));
    final client = http.Client();
    _clients[bvid] = client;
    final sink = target.openWrite();
    try {
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw BiliException('视频流 HTTP ${response.statusCode}');
      }
      final total = response.contentLength ?? 0;
      var received = 0;
      await for (final chunk in response.stream) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) {
          _publishProgress(bvid, offset + (received / total) * weight);
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
      _clients.remove(bvid);
    }
  }

  /// 用系统 ffmpeg 把视频轨+音轨合成一个 mp4（-c copy 不重编码）。
  Future<void> _mergeWithFfmpeg(
    String ffmpeg,
    String videoPath,
    String audioPath,
    String outputPath,
  ) async {
    final result = await Process.run(ffmpeg, [
      '-y',
      '-i', videoPath,
      '-i', audioPath,
      '-c', 'copy',
      '-movflags', '+faststart',
      outputPath,
    ], stdoutEncoding: utf8, stderrEncoding: utf8);
    if (result.exitCode != 0) {
      throw BiliException('ffmpeg 合并失败：${result.stderr}');
    }
  }

  /// 画质 id → 文案，和播放器共用 [BiliApi.qualityLabels] 一张表，不再各写一份。
  ///
  /// 以前这里按区间自己判断：80（1080P）落进 `>= 64` 被写成「720P」，
  /// 112 又丢了「+」。表里没有的 id（HDR / 杜比视界 / 8K 等）取不超过它的
  /// 最高已知档位，比瞎猜一个名字靠谱。
  @visibleForTesting
  static String qualityLabelOf(int q) {
    final exact = BiliApi.qualityLabels[q];
    if (exact != null) return exact;
    final known = BiliApi.qualityLabels.keys.where((k) => k <= q).toList()
      ..sort();
    if (known.isEmpty) return BiliApi.qualityLabels[16] ?? '360P';
    return BiliApi.qualityLabels[known.last]!;
  }

  static String _safeName(String raw) {
    final safe = raw
        .replaceAll(RegExp(r'[\\/:*?"<>|]'), '_')
        .replaceAll(RegExp(r'[\x00-\x1F]'), '')
        .trim();
    return safe.length > 100 ? safe.substring(0, 100) : safe;
  }

  void _publish(String bvid, BiliVideoDownloadState state) {
    _states[bvid] = state;
    notifyListeners();
  }

  void _publishProgress(String bvid, double progress) {
    final prev = _states[bvid]?.progress ?? 0;
    if (progress - prev < 0.02 && progress < 1) return;
    _states[bvid] = BiliVideoDownloadState(
      status: BiliVideoDownloadStatus.running,
      progress: progress,
    );
    notifyListeners();
  }

  /// 进入「合成 / 归档」阶段：进度条转成不定态，按钮文案跟着换。
  void _publishMerging(String bvid) {
    _states[bvid] = const BiliVideoDownloadState(
      status: BiliVideoDownloadStatus.running,
      progress: 1,
      merging: true,
    );
    notifyListeners();
  }

}

/// 全局单例
final biliVideoDownloader = BiliVideoDownloader();
