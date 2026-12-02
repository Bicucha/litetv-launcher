import 'package:flauncher/widgets/marquee_text.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const long = 'Очень длинное название программы передач';
  const short = 'Коротко';

  Future<void> pump(
    WidgetTester tester,
    String text, {
    required double width,
    bool disableAnimations = false,
    double textScale = 1,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(400, 200), disableAnimations: false).copyWith(
            disableAnimations: disableAnimations,
            textScaler: TextScaler.linear(textScale),
          ),
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: MarqueeText(text, style: const TextStyle(fontSize: 15)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 40));
  }

  testWidgets('short text stays still without scrolling', (tester) async {
    await pump(tester, short, width: 400);

    expect(find.text(short), findsOneWidget);
    expect(find.byType(ClipRect), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long text scrolls while animations are enabled', (tester) async {
    await pump(tester, long, width: 60);

    expect(find.byType(ClipRect), findsOneWidget);
    expect(find.text(long), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('long text is truncated when animations are disabled', (tester) async {
    await pump(tester, long, width: 60, disableAnimations: true);

    expect(find.byType(ClipRect), findsNothing);
    expect(find.text(long), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('width is measured with the current text scale', (tester) async {
    // «mmmm» в тестовом шрифте — 4 квадрата по fontSize: 60 px при масштабе 1.
    await pump(tester, 'mmmm', width: 80);
    expect(find.byType(ClipRect), findsNothing);

    await pump(tester, 'mmmm', width: 80, textScale: 2);
    expect(find.byType(ClipRect), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('cycle distance equals the rendered width plus the gap', (tester) async {
    await pump(tester, long, width: 60, textScale: 1.1);

    final builder = tester.widget<AnimatedBuilder>(
      find.descendant(of: find.byType(ClipRect), matching: find.byType(AnimatedBuilder)),
    );
    final controller = builder.animation as AnimationController;
    final distance = controller.duration!.inMilliseconds / 1000 * 34;
    final paragraph = tester.renderObject<RenderParagraph>(find.text(long).first);

    // Иначе конец цикла не совпадает с началом и в прокрутке виден рывок.
    expect(distance, moreOrLessEquals(paragraph.size.width + 48, epsilon: 1));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
