import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:podenco_music/bili_api.dart';
import 'package:podenco_music/bili_web_login.dart';

/// 网页登录的 Dart 侧胶水：把原生回传的值、取消、异常翻译成三种结果。
/// （原生 WebView 页面本身测不到，这里只守通道契约。）
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.mint.podencomusic/bili_login');

  Future<void> mock(
    Future<Object?> Function(MethodCall call) handler,
  ) {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, handler);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    return Future.value();
  }

  test('原生回传的 Cookie 原样交给调用方', () async {
    await mock((call) async {
      expect(call.method, 'login');
      return 'SESSDATA=abc%2C123; bili_jct=def';
    });

    expect(
      await BiliWebLogin.open(),
      'SESSDATA=abc%2C123; bili_jct=def',
    );
  });

  test('用户关掉登录页返回 null，不当成失败', () async {
    await mock((_) async => null);
    expect(await BiliWebLogin.open(), isNull);
  });

  test('原生报错翻译成 BiliException', () async {
    await mock(
      (_) async => throw PlatformException(code: 'busy', message: '登录页已经打开了'),
    );

    await expectLater(
      BiliWebLogin.open(),
      throwsA(
        isA<BiliException>().having(
          (e) => e.message,
          'message',
          '登录页已经打开了',
        ),
      ),
    );
  });

  test('Windows 也算支持：runner 里嵌了 WebView2', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(BiliWebLogin.isSupported, isTrue);
  });

  test('登录时把应用统一使用的 UA 一并送过去', () async {
    String? sent;
    await mock((call) async {
      final args = call.arguments as Map;
      sent = args['ua'] as String?;
      return null;
    });

    await BiliWebLogin.open();

    // 原生侧不能自己另写一份 UA：登录页和之后的接口请求必须是同一个手印
    expect(sent, BiliApi.userAgent);
    expect(sent, contains('Chrome'));
  });

  test('Linux 不支持：没有内嵌浏览器，继续扫码', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);

    expect(BiliWebLogin.isSupported, isFalse);
    // 不支持时连通道都不碰，直接当"用户放弃"
    expect(BiliWebLogin.open(), completion(isNull));
  });
}
