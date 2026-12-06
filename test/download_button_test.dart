import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podenco_music/models.dart';
import 'package:podenco_music/widgets/download_button.dart';

/// 下载按钮上的手势：长按（触屏）与右键（鼠标）都要能弹出格式选择。
///
/// 这条测试是为了盯住一个已经踩过的坑：IconButton 的 tooltip 在所有平台上
/// 都把长按当作「显示提示」，会把长按从外层 GestureDetector 手里抢走。
/// 桌面端因为走右键不受影响，所以这个 bug 只在 Android 上表现成「长按没反应」。
void main() {
  const track = Track(
    cid: 'test-cid',
    name: '测试曲目',
    albumCid: '',
    artists: ['塞壬唱片-MSR'],
  );

  Future<void> pumpButton(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: DownloadButton(track: track)),
        ),
      ),
    );
  }

  testWidgets('长按下载按钮弹出格式选择', (tester) async {
    await pumpButton(tester);
    expect(find.text('下载格式'), findsNothing);

    await tester.longPress(find.byType(IconButton));
    await tester.pumpAndSettle();

    expect(find.text('下载格式'), findsOneWidget, reason: '长按没有弹出格式选择');
    // 三个选项都在
    expect(find.text('遵循源文件'), findsOneWidget);
    expect(find.text('MP3'), findsWidgets);
    expect(find.text('WAV'), findsWidgets);
  });
}
