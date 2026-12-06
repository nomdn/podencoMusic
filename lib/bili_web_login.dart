import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, TargetPlatform;
import 'package:flutter/services.dart';

import 'bili_api.dart';

/// 应用内网页登录：开一个内嵌浏览器的窗口，直接打开 B站官方登录页，
/// 登录完成后把整串 Cookie 交回来。
///
/// Cookie 不能靠读页面来拿 —— SESSDATA 是 HttpOnly，`document.cookie` 里
/// 根本没有它。只能问浏览器自己的 Cookie 存储：Android 走
/// `CookieManager.getCookie()`，Windows 走 WebView2 的
/// `ICoreWebView2CookieManager`。两边做法一致，Dart 侧这段胶水也一样。
///
/// 网页端（浏览器里跑）读不到其他域的 Cookie，继续用扫码。
class BiliWebLogin {
  const BiliWebLogin._();

  static const _channel = MethodChannel('com.mint.podencomusic/bili_login');

  static bool get isSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.windows);

  /// 打开登录页，返回可直接交给 [BiliApi.loginWithCookie] 的 Cookie 串。
  /// 用户点「关闭」或按返回键时返回 null —— 那是主动放弃，不是失败。
  ///
  /// 顺带把 [BiliApi.userAgent] 送过去：原生窗口里那个浏览器要用同一个 UA，
  /// 否则登录时留下的设备手印和之后应用发请求的手印对不上。
  static Future<String?> open() async {
    if (!isSupported) return null;
    try {
      return await _channel.invokeMethod<String>('login', {
        'ua': BiliApi.userAgent,
      });
    } on PlatformException catch (e) {
      throw BiliException(e.message ?? '打开登录页失败');
    }
  }
}
