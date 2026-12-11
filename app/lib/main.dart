import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'app/ads/ads.dart';
import 'app/app.dart';
import 'app/firebase_setup.dart';
import 'app/startup_error_app.dart';
import 'app/widgets/app_map_view.dart';
import 'app/widgets/naver_map_view.dart';
import 'data/api/api_client.dart';
import 'data/app_config.dart';
import 'data/local/app_database.dart';
import 'data/local/photo_store.dart';
import 'data/providers.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // 오류 수집을 가장 먼저 켜야 시작 중에 난 오류도 남는다.
  final firebase = await initFirebase(serverMode: apiBaseUrl.isNotEmpty);
  debugPrint('[시작] Firebase ${firebase.enabled ? '사용' : '안 씀'}');
  final List<Override> overrides;
  try {
    overrides = await _startup();
  } on Object catch (e, stack) {
    // 첫 화면에서 멈춰 있지 않고 무엇이 잘못됐는지 보여준다.
    debugPrint('시작 실패: $e\n$stack');
    firebase.reporter.record(e, stack, reason: 'startup', fatal: true);
    runApp(StartupErrorApp(error: e));
    return;
  }
  final ads = await _ads();
  runApp(
    ProviderScope(
      overrides: [
        ...overrides,
        firebaseEnabledProvider.overrideWithValue(firebase.enabled),
        errorReporterProvider.overrideWithValue(firebase.reporter),
        appCheckTokenProvider.overrideWithValue(firebase.appCheckToken),
        adsProvider.overrideWithValue(ads),
      ],
      child: const DinnerDecisionApp(),
    ),
  );
  // 광고 동의 확인·초기화는 첫 화면을 늦추지 않게 화면을 띄운 뒤에 한다.
  if (ads is AdMobAds) unawaited(ads.start());
}

/// 광고는 지금 Android만 (AdMob에 Android 앱만 등록). iOS는 AdMob 앱을 만든 뒤에 켠다.
Future<Ads> _ads() async {
  if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
    return const NoAds();
  }
  try {
    final dir = await getApplicationSupportDirectory();
    return AdMobAds(
      units: AdUnits.fromEnvironment(),
      cap: InterstitialCap(File(p.join(dir.path, 'ads_state.json'))),
    );
  } on Object catch (e) {
    debugPrint('광고 없이 실행합니다: $e');
    return const NoAds();
  }
}

/// 시작 준비. 어디서 멈추는지 로그로 알 수 있게 단계마다 남긴다.
Future<List<Override>> _startup() async {
  final watch = Stopwatch()..start();
  void step(String what) =>
      debugPrint('[시작] $what (${watch.elapsedMilliseconds}ms)');

  final config = await AppConfig.load(rootBundle);
  step('규칙 파일');
  await initNaverMap();
  step('네이버 지도 ${AppMapView.useNaverMap ? '사용' : '안 씀'}');
  final docs = await getApplicationDocumentsDirectory();
  final photos = PhotoStore(Directory(p.join(docs.path, 'photos')));
  step('앱 폴더');

  // 서버 모드에서는 기록·설정을 기기 DB에 저장한다.
  // 예시 데이터 모드는 지금처럼 예시 기록을 메모리에만 둔다.
  final storage = apiBaseUrl.isEmpty
      ? const <Override>[]
      : await _deviceStorage(photos).timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw TimeoutException('기기 DB를 여는 데 20초가 넘게 걸렸어요'),
        );
  step('기기 DB');

  return [
    appConfigProvider.overrideWithValue(config),
    photoStoreProvider.overrideWithValue(photos),
    ...storage,
  ];
}

Future<List<Override>> _deviceStorage(PhotoStore photos) async {
  final db = AppDatabase();
  final data = await db.load();
  // 지운 기록의 사진은 '되돌리기' 때문에 바로 지우지 않고, 다음에 켤 때 정리한다.
  try {
    await photos.removeUnused({for (final log in data.logs) ?log.photoPath});
  } on FileSystemException catch (e) {
    debugPrint('사진 정리 실패: $e');
  }
  return [
    localStoreProvider.overrideWithValue(db),
    storedDataProvider.overrideWith(() => StoredDataController(data)),
  ];
}
