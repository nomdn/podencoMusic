import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

import 'bili_api.dart';

/// 应用内网页登录：拉起系统 WebView 打开 B站官方登录页，登录完成后
/// 把整串 Cookie 交回来。
///
/// 只有 Android 有这条通道。桌面端没有可用的内嵌浏览器（Windows 要
/// WebView2 运行时、Linux 得塞 CEF），网页端则读不到其他域的 Cookie，
/// 这两类平台继续用扫码。
class BiliWebLogin {
  const BiliWebLogin._();

  static const _channel = MethodChannel('com.mint.podencomusic/bili_login');

  static bool get isSupported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 打开登录页，返回可直接交给 [BiliApi.loginWithCookie] 的 Cookie 串。
  /// 用户点「关闭」或按返回键时返回 null —— 那是主动放弃，不是失败。
  static Future<String?> open() async {
    if (!isSupported) return null;
    try {
      return await _channel.invokeMethod<String>('login');
    } on PlatformException catch (e) {
      throw BiliException(e.message ?? '打开登录页失败');
    }
  }
}
