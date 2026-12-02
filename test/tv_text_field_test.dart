import 'package:flauncher/lite_tv/tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('TV search enters text input only on activation and restores navigation on done', (tester) async {
    final next = FocusNode();
    addTearDown(next.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              const TvTextField(decoration: InputDecoration(hintText: 'Search')),
              TextButton(focusNode: next, onPressed: () {}, child: const Text('Channels')),
            ],
          ),
        ),
      ),
    );
    final navigation = tester.widget<InkWell>(find.ancestor(of: find.text('Search'), matching: find.byType(InkWell)));
    navigation.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(find.byType(EditableText), findsNothing);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(next.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isFalse);

    navigation.focusNode!.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);

    tester.testTextInput.enterText('НТВ');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNothing);
    expect(find.text('НТВ'), findsOneWidget);
    expect(navigation.focusNode!.hasFocus, isTrue);
  });
}
