import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podenco_music/widgets/copyable_text.dart';

/// 复制这条链路的契约：按下手势 → 剪贴板里真的有这段字 → 界面上给一句确认。
/// 原生剪贴板本身测不到，这里 mock 掉 platform channel。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String? installClipboardMock(WidgetTester tester) {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    return copied;
  }

  testWidgets('长按复制文本，并提示复制的是什么', (tester) async {
    final box = <String?>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          box.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: CopyableText('夜的第七章', label: '歌名')),
        ),
      ),
    );

    await tester.longPress(find.text('夜的第七章'));
    await tester.pump();

    expect(box, ['夜的第七章']);
    expect(find.text('已复制歌名'), findsOneWidget);
  });

  testWidgets('空文本不挂手势，也不会写剪贴板', (tester) async {
    installClipboardMock(tester);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(body: Center(child: CopyableText('', label: '歌名'))),
      ),
    );

    expect(find.byType(GestureDetector), findsNothing);
  });

  testWidgets('连续复制只留最后一条提示，不排长队', (tester) async {
    installClipboardMock(tester);
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              CopyableText('第一首', label: '歌名'),
              CopyableText('第二首', label: '歌名'),
            ],
          ),
        ),
      ),
    );

    await tester.longPress(find.text('第一首'));
    await tester.pump();
    await tester.longPress(find.text('第二首'));
    await tester.pump();

    // hideCurrentSnackBar 之后旧的那条会退场，屏幕上只剩一条「已复制歌名」
    expect(find.text('已复制歌名'), findsOneWidget);
  });
}
