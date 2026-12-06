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
}
