import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 下载格式。两种具体格式 + 一个「照下载到的原样保存」。
///
/// 塞壬 CDN 每首歌只给一种格式：老歌是 MP3，新歌大量是 WAV。
/// 所以选了和源不一样的格式时，要本地转码（WAV→MP3 用 LAME 编码，
/// MP3→WAV 用 LAME 自带的解码器）。
enum DownloadFormat {
  source('source', '保持原格式', '直接保存下载到的文件，不做转码'),
  mp3('mp3', 'MP3', '体积小、兼容性好；源是 WAV 时会有音质损失'),
  wav('wav', 'WAV', '未压缩，体积大（一首常有几十 MB）；源是 MP3 时音质不会变好');

  const DownloadFormat(this.id, this.label, this.description);

  /// 存档用的稳定标识，改名字不会破坏已存的偏好。
  final String id;
  final String label;
  final String description;

  static DownloadFormat fromId(String? id) => values.firstWhere(
    (format) => format.id == id,
    orElse: () => DownloadFormat.source,
  );

  /// 目标扩展名；null 表示不做转换。
  String? get extension => this == DownloadFormat.source ? null : '.$id';
}

/// 「默认下载格式」的读写。用 [notifier] 是为了让设置页和下载按钮
/// 都跟着变，不用各自再读一次盘。
class DownloadFormatStore {
  static const _key = 'download_format_v1';

  static final ValueNotifier<DownloadFormat> notifier = ValueNotifier(
    DownloadFormat.source,
  );

  static DownloadFormat get value => notifier.value;

  static Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      notifier.value = DownloadFormat.fromId(prefs.getString(_key));
    } catch (_) {
      // 读不出来就用「保持原格式」，不该因为这个阻止启动
    }
  }

  static Future<void> set(DownloadFormat format) async {
    notifier.value = format;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key, format.id);
    } catch (_) {
      // 内存里已经改了，这次没落盘而已
    }
  }
}

/// 算出这次下载应该落成什么扩展名。
///
/// 返回 null = 保持源格式，不做转换。会被跳过的几种情况：
///   · 用户选的是「保持原格式」；
///   · 源已经是目标格式（没必要把 MP3 解码再编回 MP3）；
///   · 源根本不是 mp3/wav（B站的 m4a 音轨，LAME 处理不了 AAC）；
///   · 当前平台没有原生编解码库（Web）。
String? targetExtensionFor({
  required String sourceExtension,
  required DownloadFormat format,
  bool isBili = false,
  bool transcodeSupported = true,
}) {
  final target = format.extension;
  if (target == null) return null;
  if (isBili) return null;
  if (!transcodeSupported) return null;
  if (sourceExtension == target) return null;
  const convertible = {'.mp3', '.wav'};
  if (!convertible.contains(sourceExtension)) return null;
  return target;
}
