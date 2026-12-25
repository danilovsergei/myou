import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:myou_protocol/myou_protocol.dart';
import 'package:myou_client/player/player_dialogs.dart';

void main() {
  group('player_dialogs', () {
    testWidgets('showTvOptionDialog renders active checkmark and returns selected value', (
      tester,
    ) async {
      String? picked;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  picked = await showTvOptionDialog<String>(
                    context: context,
                    dialogKey: const Key('test_opt_dialog'),
                    title: 'Pick Mode',
                    items: const [
                      TvOptionItem(value: 'a', label: 'Alpha', leadingText: '1', isActive: true),
                      TvOptionItem(
                        key: Key('opt_beta'),
                        value: 'b',
                        label: 'Beta',
                        leadingText: '2',
                        isActive: false,
                      ),
                    ],
                  );
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('test_opt_dialog')), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);

      await tester.tap(find.byKey(const Key('opt_beta')));
      await tester.pumpAndSettle();
      expect(picked, 'b');
    });

    testWidgets('showPlayerTvSpeedDialog returns chosen playback speed', (tester) async {
      double? chosen;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  chosen = await showPlayerTvSpeedDialog(context, playbackSpeed: 1.0);
                },
                child: const Text('Speed'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Speed'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('1.5x'));
      await tester.pumpAndSettle();

      expect(chosen, 1.5);
    });

    testWidgets('showPlayerShareDialog returns current timestamp when timestamp option is tapped', (
      tester,
    ) async {
      Duration? pickedOffset;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  pickedOffset = await showPlayerShareDialog(
                    context,
                    videoId: 'abc123',
                    currentPosition: const Duration(seconds: 65),
                  );
                },
                child: const Text('Share'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Share'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('share_option_timestamp')));
      await tester.pumpAndSettle();

      expect(pickedOffset, const Duration(seconds: 65));
    });

    testWidgets('showPlayerTvChaptersDialog returns selected chapter', (tester) async {
      const chapters = [
        VideoChapter(title: 'Intro', startSeconds: 0),
        VideoChapter(title: 'Main', startSeconds: 90),
      ];
      VideoChapter? selected;

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: ElevatedButton(
                onPressed: () async {
                  selected = await showPlayerTvChaptersDialog(
                    context,
                    chapters: chapters,
                    position: Duration.zero,
                  );
                },
                child: const Text('Chapters'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Chapters'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Main'));
      await tester.pumpAndSettle();

      expect(selected?.startSeconds, 90);
    });
  });
}
