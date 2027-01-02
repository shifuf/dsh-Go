import 'package:dsh_app/ui/chat/dsh_ui/dsh_ui_app_prompts.dart';
import 'package:dsh_app/ui/workspace/text_prompt.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../shell/golden_harness.dart';

void main() {
  final description = List.filled(12, '说明文字').join('\n');
  for (final miniApp in [false, true]) {
    final name = miniApp ? 'Mini app' : 'Workspace';
    testWidgets('$name prompt keeps its field and actions reachable above the keyboard', (tester) async {
      tester.view.devicePixelRatio = 2;
      tester.view.physicalSize = const Size(320 * 2, 568 * 2);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(goldenApp(home: const Scaffold(), brightness: Brightness.light));
      final context = tester.element(find.byType(Scaffold));
      final result = miniApp
          ? dshAppPrompt(context, '名称', description, null)
          : showTextPrompt(context, title: '名称', caption: description);
      await tester.pumpAndSettle();
      tester.view.viewInsets = const FakeViewPadding(bottom: 300 * 2);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final field = find.byType(TextField);
      await tester.ensureVisible(field);
      await tester.pumpAndSettle();
      expect(field.hitTestable(), findsOneWidget);
      await tester.enterText(field, '  draft  ');
      await tester.pumpAndSettle();
      final submit = find.byType(FilledButton);
      expect(find.byType(TextButton).hitTestable(), findsOneWidget);
      expect(tester.getBottomRight(submit).dy, lessThanOrEqualTo(568 - 300));
      await tester.tap(submit);
      await tester.pumpAndSettle();
      expect(await result, miniApp ? '  draft  ' : 'draft');
    });
  }
}
