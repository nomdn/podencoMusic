/// 音频转码的入口。
///
/// 网页端没有原生库（LAME 是编译进 App 的 C 代码），所以在这个平台上
/// 一律报不支持 —— 下载器会退回到「按源格式保存」。
library;

export 'audio_transcode_base.dart';
export 'audio_transcode_stub.dart'
    if (dart.library.io) 'audio_transcode_io.dart';
