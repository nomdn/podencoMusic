import 'audio_transcode_base.dart';

/// 网页端的空实现。没有原生 LAME，任何转换都做不了。
class AudioTranscode {
  static bool get isSupported => false;

  static Future<String> convert(
    String inputPath, {
    required String outputPath,
    void Function(double progress)? onProgress,
    bool Function()? isCancelled,
  }) async {
    throw const TranscodeException('网页版不支持格式转换');
  }
}
