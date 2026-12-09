import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:education_protocol/education_protocol.dart';

import '../learning_progress/evidence_store.dart';
import '../learning_progress/review_bank.dart';
import '../learning_progress/review_queue.dart';
import '../lesson_player/tutor_speech.dart';
import '../notebook/notebook_controller.dart';
import '../ocr/dataset_recorder.dart';
import '../ocr/on_device_ocr.dart';
import '../tutor/tutor_client.dart';
import 'token_store.dart';
import 'tutor_session.dart';

/// How a device finds its tutor. Everything comes from build defines and
/// files in the app's documents folder, so nothing secret is in the repo:
///
///   flutter run --dart-define=TUTOR_URL=https://host:8000/ \
///     --dart-define=TUTOR_INVITE=<invite code> \
///     --dart-define=PACK_PUBLIC_KEY=<base64 of the 32 byte Ed25519 key>
///
/// and, in the documents folder, `content/pack.json` with its signature in
/// `content/pack.sig`. If any piece is missing or the pack does not verify,
/// the notebook works without the tutor and Mark says the tutor is offline.
class TutorSetup {
  TutorSetup._();

  static const String serverUrl = String.fromEnvironment('TUTOR_URL');
  static const String invite = String.fromEnvironment('TUTOR_INVITE');
  static const String packPublicKey = String.fromEnvironment('PACK_PUBLIC_KEY');
  static const bool onDeviceOcr = bool.fromEnvironment('ON_DEVICE_OCR', defaultValue: true);
  static const bool captureDataset = bool.fromEnvironment('CAPTURE_DATASET', defaultValue: false);

  /// The tutor session for [controller]'s page, or null when this device is
  /// not set up for the tutor. Never throws.
  static Future<TutorSession?> open(
    NotebookController controller,
    Directory documents, {
    EvidenceStore? evidenceStore,
    ReviewQueueController? reviewQueue,
  }) async {
    if (serverUrl.isEmpty || packPublicKey.isEmpty) return null;
    try {
      final pack = await loadPack(documents);
      if (pack == null) return null;
      final dir = await Directory('${documents.path}/tutor').create(recursive: true);
      final legacyFile = File('${dir.path}/token');
      final TokenStore tokenStore = Platform.isIOS
          ? KeychainTokenStore(legacyFile: legacyFile)
          : FileTokenStore(legacyFile);
      final client = RemoteTutorClient(
        HttpTutorTransport(Uri.parse(serverUrl)),
        token: await tokenStore.read(),
      );
      final recorder = HandwritingDatasetRecorder(
        Directory('${documents.path}/handwriting_dataset'),
        defaultEnabled: captureDataset,
      );
      await recorder.load();
      return TutorSession(
        controller: controller,
        client: client,
        pack: pack,
        evidenceStore: evidenceStore,
        reviewQueue: reviewQueue,
        onDeviceReader: (onDeviceOcr && Platform.isIOS) ? OnDeviceCropReader(AppleVisionLineRecognizer()) : null,
        datasetRecorder: recorder,
        speaker: Platform.isIOS ? IosTutorSpeaker() : null,
        authorize: (_) async {
          if (client.token == null) {
            await client.redeem(invite, await _deviceKey(dir));
            await tokenStore.write(client.token!);
          }
          if (client.sessionId == null) {
            await client.startSession(pageId: controller.notebook.pageId, packSha256: pack.sha256);
          }
        },
      );
    } on Object {
      return null;
    }
  }

  /// Loads and verifies the local signed content pack if present, or returns null.
  static Future<ContentPack?> loadPack(Directory documents) async {
    if (packPublicKey.isEmpty) return null;
    try {
      final content = Directory('${documents.path}/content');
      return await ContentPack.load(
        await File('${content.path}/pack.json').readAsBytes(),
        signatureBase64: await File('${content.path}/pack.sig').readAsString(),
        publicKey: base64.decode(packPublicKey),
      );
    } on Object {
      return null;
    }
  }

  /// Opens local evidence storage and review queue (works offline too).
  static Future<(EvidenceStore, ReviewQueueController?, ReviewBank?)> openProgress(Directory documents) async {
    final dir = await Directory('${documents.path}/learning_progress').create(recursive: true);
    final store = FileEvidenceStore(dir);
    final pack = await loadPack(documents);
    if (pack == null) return (store, null, null);
    final bank = ReviewBank.fromPack(pack);
    final queue = ReviewQueueController(store: store, directory: dir, itemBank: bank.idsByConcept);
    await queue.load();
    return (store, queue, bank);
  }

  /// A random device key ID, made once and kept.
  static Future<String> _deviceKey(Directory dir) async {
    final f = File('${dir.path}/device_key_id');
    if (await f.exists()) return (await f.readAsString()).trim();
    final r = Random.secure();
    final id = List.generate(16, (_) => r.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
    await f.writeAsString(id, flush: true);
    return id;
  }
}
