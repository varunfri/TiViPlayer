import 'package:android_tv_text_field/native_textfield_tv.dart';
import 'package:custom_tv_text_field/custom_tv_text_field.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tv_player_app/services/app_platform.dart';
import 'package:tv_player_app/ui/theme.dart';
import 'package:tv_player_app/ui/widgets/tv_focusable.dart';

void main() {
  tearDown(() {
    AppPlatform.debugOverrideIsAndroidTV = null;
  });

  group('Android TV D-Pad & Keyboard Navigation', () {
    testWidgets(
      'D-Pad Up/Down moves focus cleanly across multiple TvAdaptiveTextFields and buttons without trapping',
      (WidgetTester tester) async {
        AppPlatform.debugOverrideIsAndroidTV = true;

        final ctrl1 = TextEditingController();
        final ctrl2 = TextEditingController();
        final ctrl3 = TextEditingController();
        final node1 = FocusNode(debugLabel: 'field1');
        final node2 = FocusNode(debugLabel: 'field2');
        final node3 = FocusNode(debugLabel: 'field3');
        final btnNode = FocusNode(debugLabel: 'submitBtn');
        var submitted = false;

        await tester.pumpWidget(
          MaterialApp(
            theme: TvTheme.themeData,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 400,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TvAdaptiveTextField(
                        controller: ctrl1,
                        focusNode: node1,
                        autofocus: true,
                        decoration: const InputDecoration(
                          hintText: 'Playlist Name',
                        ),
                      ),
                      const SizedBox(height: 12),
                      TvAdaptiveTextField(
                        controller: ctrl2,
                        focusNode: node2,
                        decoration: const InputDecoration(hintText: 'M3U URL'),
                      ),
                      const SizedBox(height: 12),
                      TvAdaptiveTextField(
                        controller: ctrl3,
                        focusNode: node3,
                        isNumeric: true,
                        decoration: const InputDecoration(hintText: 'PIN'),
                      ),
                      const SizedBox(height: 16),
                      TvFocusable(
                        focusNode: btnNode,
                        onTap: () => submitted = true,
                        child: const Padding(
                          padding: EdgeInsets.symmetric(
                            horizontal: 20,
                            vertical: 10,
                          ),
                          child: Text('Save'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(node1.hasFocus, isTrue);
        expect(node2.hasFocus, isFalse);

        // Move Down: Field 1 -> Field 2
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        expect(node2.hasFocus, isTrue, reason: 'Down should move to Field 2');

        // Move Down: Field 2 -> Field 3
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        expect(node3.hasFocus, isTrue, reason: 'Down should move to Field 3');

        // Move Down: Field 3 -> Save button
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        expect(btnNode.hasFocus, isTrue, reason: 'Down should move to Save');

        // Move Up: Save -> Field 3 -> Field 2 -> Field 1
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump(const Duration(milliseconds: 200));
        expect(node3.hasFocus, isTrue, reason: 'Up should return to Field 3');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump(const Duration(milliseconds: 200));
        expect(node2.hasFocus, isTrue, reason: 'Up should return to Field 2');

        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pump(const Duration(milliseconds: 200));
        expect(node1.hasFocus, isTrue, reason: 'Up should return to Field 1');

        // Navigate back to Save and activate with Select
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pump(const Duration(milliseconds: 200));
        expect(btnNode.hasFocus, isTrue);

        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        expect(submitted, isTrue);

        ctrl1.dispose();
        ctrl2.dispose();
        ctrl3.dispose();
        node1.dispose();
        node2.dispose();
        node3.dispose();
        btnNode.dispose();
      },
    );

    testWidgets(
      'Pressing Select or Enter on focused TvAdaptiveTextField opens CustomTVTextField keyboard and updates controller + onChanged',
      (WidgetTester tester) async {
        AppPlatform.debugOverrideIsAndroidTV = true;

        final ctrl = TextEditingController();
        final node = FocusNode(debugLabel: 'searchField');
        String? latestChanged;

        await tester.pumpWidget(
          MaterialApp(
            theme: TvTheme.themeData,
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 320,
                  child: TvAdaptiveTextField(
                    controller: ctrl,
                    focusNode: node,
                    autofocus: true,
                    onChanged: (val) => latestChanged = val,
                    decoration: const InputDecoration(
                      hintText: 'Search channels...',
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 200));

        expect(node.hasFocus, isTrue);

        if (find.byType(NativeTextField).evaluate().isNotEmpty) {
          final methodCalls = <MethodCall>[];
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(
                const MethodChannel('native_textfield_tv'),
                (call) async {
                  methodCalls.add(call);
                  return null;
                },
              );
          addTearDown(() {
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(
                  const MethodChannel('native_textfield_tv'),
                  null,
                );
          });

          // Press D-Pad Select to request focus on native Android EditText
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
          await tester.pump(const Duration(milliseconds: 100));
          expect(
            methodCalls.any((c) => c.method == 'requestFocus'),
            isTrue,
            reason:
                'D-Pad Select should requestFocus on NativeTextField PlatformView',
          );

          // Simulate Google TV Remote / Android IME updating controller
          ctrl.text = 'news';
          await tester.pump();
          expect(ctrl.text, 'news');
          expect(latestChanged, 'news');
        } else {
          expect(find.byType(CustomTVTextField), findsOneWidget);

          // Press D-Pad Select to open the CustomTVTextField on-screen keyboard
          await tester.sendKeyEvent(LogicalKeyboardKey.select);
          await tester.pump(const Duration(milliseconds: 300));

          expect(
            find.byType(Dialog),
            findsOneWidget,
            reason: 'CustomTVTextField keyboard dialog should open on Select',
          );

          final keyA = find.text('a');
          final keyUpperA = find.text('A');
          if (keyA.evaluate().isNotEmpty) {
            await tester.tap(keyA.first);
          } else if (keyUpperA.evaluate().isNotEmpty) {
            await tester.tap(keyUpperA.first);
          }
          await tester.pump();

          expect(ctrl.text.toLowerCase(), 'a');
          expect(latestChanged?.toLowerCase(), 'a');
        }

        ctrl.dispose();
        node.dispose();
      },
    );

    testWidgets(
      'D-Pad Left/Right/Up/Down navigates 2D TvFocusable grid and triggers Select/Enter/GameButtonA',
      (WidgetTester tester) async {
        AppPlatform.debugOverrideIsAndroidTV = true;

        final nodes = List.generate(4, (i) => FocusNode(debugLabel: 'tile_$i'));
        final tapped = <int>[];

        await tester.pumpWidget(
          MaterialApp(
            theme: TvTheme.themeData,
            home: Scaffold(
              body: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TvFocusable(
                        focusNode: nodes[0],
                        autofocus: true,
                        onTap: () => tapped.add(0),
                        child: const SizedBox(
                          width: 120,
                          height: 60,
                          child: Center(child: Text('Tile 0')),
                        ),
                      ),
                      const SizedBox(width: 16),
                      TvFocusable(
                        focusNode: nodes[1],
                        onTap: () => tapped.add(1),
                        child: const SizedBox(
                          width: 120,
                          height: 60,
                          child: Center(child: Text('Tile 1')),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      TvFocusable(
                        focusNode: nodes[2],
                        onTap: () => tapped.add(2),
                        child: const SizedBox(
                          width: 120,
                          height: 60,
                          child: Center(child: Text('Tile 2')),
                        ),
                      ),
                      const SizedBox(width: 16),
                      TvFocusable(
                        focusNode: nodes[3],
                        onTap: () => tapped.add(3),
                        child: const SizedBox(
                          width: 120,
                          height: 60,
                          child: Center(child: Text('Tile 3')),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        expect(nodes[0].hasFocus, isTrue);

        // Right -> Tile 1, activate with Select
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
        await tester.pumpAndSettle();
        expect(nodes[1].hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();

        // Down -> Tile 3, activate with Enter
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(nodes[3].hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();

        // Left -> Tile 2, activate with GameButtonA
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await tester.pumpAndSettle();
        expect(nodes[2].hasFocus, isTrue);
        await tester.sendKeyEvent(LogicalKeyboardKey.gameButtonA);
        await tester.pump();

        // Up -> Tile 0
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
        await tester.pumpAndSettle();
        expect(nodes[0].hasFocus, isTrue);

        expect(tapped, [1, 3, 2]);

        for (final n in nodes) {
          n.dispose();
        }
      },
    );
  });
}
