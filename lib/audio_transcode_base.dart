/// 转码失败的统一异常。消息已经是给人看的中文，界面直接显示即可。
class TranscodeException implements Exception {
  const TranscodeException(this.message);

  final String message;

  @override
  String toString() => message;
}
