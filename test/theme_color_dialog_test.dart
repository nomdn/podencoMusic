import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:podenco_music/widgets/theme_color_dialog.dart';

/// 主题色对话框：预设点选、十六进制输入、以及「输入不完整不许确定」。
void main() {
  Future<Color? Function()> openDialog(
    WidgetTester tester, {
    Color initial = const Color(0xFFE8B33C),
  }) async {
    Color? picked;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                picked = await showThemeColorDialog(context, initial: initial);
              },
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    return () => picked;
  }

  testWidgets('输入六位色号，确定后返回该颜色', (tester) async {
    final result = await openDialog(tester);

    await tester.enterText(find.byType(TextField), '1E8E3E');
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(result(), const Color(0xFF1E8E3E));
  });

  testWidgets('粘贴带 # 和小写的色号也能认', (tester) async {
    final result = await openDialog(tester);

    await tester.enterText(find.byType(TextField), '#c09a6b');
    await tester.pump();
    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();

    expect(result(), const Color(0xFFC09A6B));
  });

  testWidgets('不足六位时确定不可用，也不会返回旧颜色', (tester) async {
    final result = await openDialog(tester);

    await tester.enterText(find.byType(TextField), 'E8B');
    await tester.pump();

    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, '确定'),
    );
    expect(button.onPressed, isNull);
    expect(find.text('需要 6 位十六进制'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result(), isNull);
  });

  testWidgets('点预设色，输入框跟着回填，确定后返回预设值', (tester) async {
    final result = await openDialog(tester);

    await tester.tap(find.byKey(const ValueKey('theme-seed-indigo')));
    await tester.pump();

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, '40598C');

    await tester.tap(find.text('确定'));
    await tester.pumpAndSettle();
    expect(result(), const Color(0xFF40598C));
  });

  testWidgets('打开时带上当前的十六进制值', (tester) async {
    await openDialog(tester, initial: const Color(0xFFB4674E));

    final field = tester.widget<TextField>(find.byType(TextField));
    expect(field.controller?.text, 'B4674E');
  });

  testWidgets('320dp 窄屏不溢出', (tester) async {
    tester.view.physicalSize = const Size(960, 1920); // 320dp @3x
    tester.view.devicePixelRatio = 3;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await openDialog(tester);
    expect(tester.takeException(), isNull);
    expect(find.text('确定'), findsOneWidget);
  });
}
