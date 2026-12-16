import 'dart:convert';
import 'dart:io';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:education_protocol/education_protocol.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:learning_app/notebook/notebook_controller.dart';
import 'package:learning_app/notebook/notebook_screen.dart';
import 'package:learning_app/tutor/tutor_client.dart';
import 'package:learning_app/tutor_session/tutor_session.dart';
import 'package:learning_app/tutor_session/tutor_setup.dart';

import '../lesson_player/lesson_player_test.dart' show loadRepoPack;
import '../tutor/fake_server.dart';

const _repoPackPubKey = 'L/wCSLKYpKMd9rKpT+IyY0lrV3hoZBhXLCDcTKSu55o=';

class _MemoryAssetBundle extends CachingAssetBundle {
  _MemoryAssetBundle(this.files);
  final Map<String, List<int>> files;

  @override
  Future<ByteData> load(String key) async {
    final bytes = files[key];
    if (bytes == null) throw FlutterError('Asset not found: $key');
    final u8 = Uint8List.fromList(bytes);
    return ByteData.sublistView(u8);
  }
}

void main() {
  late Directory tmp;
  late ContentPack repoPack;

  setUpAll(() async => repoPack = await loadRepoPack());
  setUp(() => tmp = Directory.systemTemp.createTempSync('tutor_setup_test'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('TutorSetup.loadPack', () {
    test('falls back to bundled signed pack assets when Documents/content is empty', () async {
      final packBytes = File('assets/content/pack.json').readAsBytesSync();
      final sigBytes = File('assets/content/pack.sig').readAsBytesSync();
      final bundle = _MemoryAssetBundle({
        'assets/content/pack.json': packBytes,
        'assets/content/pack.sig': sigBytes,
      });

      final loaded = await TutorSetup.loadPack(tmp, bundle: bundle, publicKeyOverride: _repoPackPubKey);
      expect(loaded, isNotNull);
      expect(loaded!.sha256, repoPack.sha256);
    });

    test('rejects tampered signature in asset fallback', () async {
      final packBytes = File('assets/content/pack.json').readAsBytesSync();
      final badSig = utf8.encode('${base64.encode(List<int>.filled(64, 0))}\n');
      final bundle = _MemoryAssetBundle({
        'assets/content/pack.json': packBytes,
        'assets/content/pack.sig': badSig,
      });

      final loaded = await TutorSetup.loadPack(tmp, bundle: bundle, publicKeyOverride: _repoPackPubKey);
      expect(loaded, isNull);
    });
  });

  group('In-app reviewer invite redemption', () {
    test('submitInviteCode handles invalid/offline errors and succeeds on valid code', () async {
      final c = await NotebookController.open(File('${tmp.path}/p1.jsonl'));
      final server = FakeServer();
      final client = RemoteTutorClient(server, sleep: (_) async {});
      server.client = client;
      String? token;
      final session = TutorSession(
        controller: c,
        client: client,
        pack: repoPack,
        authorize: (_) async {},
        hasToken: () => token != null,
        redeemInvite: (code) async {
          if (code == 'BAD') throw const TutorException(TutorErrorCode.forbidden);
          token = 'tok-$code';
        },
        sleep: (_) async {},
      );
      addTearDown(() async {
        session.dispose();
        await c.close();
        c.dispose();
      });

      expect(session.canRedeemInvite, isTrue);
      expect(session.isSignedIn, isFalse);
      expect(session.needsInvite, isTrue);

      expect(await session.submitInviteCode('   '), 'Enter your invite code.');
      expect(await session.submitInviteCode('BAD'), 'That invite code was not accepted. Check it and try again.');
      expect(session.isSignedIn, isFalse);

      expect(await session.submitInviteCode('  ALPHA-42  '), isNull);
      expect(token, 'tok-ALPHA-42');
      expect(session.isSignedIn, isTrue);
      expect(session.needsInvite, isFalse);
    });

    testWidgets('NotebookScreen More -> Enter Invite Code redeems code via dialog', (tester) async {
      final c = (await tester.runAsync(() => NotebookController.open(File('${tmp.path}/p1.jsonl'))))!;
      final server = FakeServer();
      final client = RemoteTutorClient(server, sleep: (_) async {});
      server.client = client;
      String? redeemed;
      final session = TutorSession(
        controller: c,
        client: client,
        pack: repoPack,
        authorize: (_) async {},
        hasToken: () => redeemed != null,
        redeemInvite: (code) async {
          redeemed = code;
        },
        sleep: (_) async {},
      );
      addTearDown(() async {
        session.dispose();
        await tester.runAsync(c.close);
        c.dispose();
      });

      await tester.pumpWidget(CupertinoApp(
        home: NotebookScreen(controller: c, tutor: session, title: 'Linear equations, page 1'),
      ));
      await tester.pump();

      await tester.tap(find.bySemanticsLabel('More'));
      await tester.pumpAndSettle();
      expect(find.text('Enter Invite Code'), findsOneWidget);
      await tester.ensureVisible(find.text('Enter Invite Code'));
      await tester.tap(find.text('Enter Invite Code'));
      await tester.pumpAndSettle();

      await tester.enterText(find.byType(CupertinoTextField), 'INV-999');
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();

      expect(redeemed, 'INV-999');
      expect(session.isSignedIn, isTrue);
    });
  });
}
