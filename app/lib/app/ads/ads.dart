import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

/// AdMob 광고 단위 ID. 출시 빌드는 `dart_defines.release.json`에 넣는다 (docs/RELEASE.md 8장).
///
/// 비워 두면 Google 테스트 광고 ID를 쓴다. 개발 중에 실제 광고가 나와
/// 잘못 누르면 무효 트래픽으로 AdMob 계정이 정지될 수 있어서, 기본값을 테스트 광고로 둔다.
/// 앱 ID(`ADMOB_APP_ID`)는 Android 매니페스트에 들어가므로 `android/app/build.gradle.kts`에서 읽는다.
class AdUnits {
  const AdUnits({
    required this.banner,
    required this.native,
    required this.interstitial,
  });

  /// Google이 공개한 Android 테스트 광고 단위.
  static const test = AdUnits(
    banner: 'ca-app-pub-3940256099942544/9214589741',
    native: 'ca-app-pub-3940256099942544/2247696110',
    interstitial: 'ca-app-pub-3940256099942544/1033173712',
  );

  factory AdUnits.fromEnvironment() {
    const banner = String.fromEnvironment('ADMOB_BANNER_ID');
    const native = String.fromEnvironment('ADMOB_NATIVE_ID');
    const interstitial = String.fromEnvironment('ADMOB_INTERSTITIAL_ID');
    return AdUnits(
      banner: banner.isEmpty ? test.banner : banner,
      native: native.isEmpty ? test.native : native,
      interstitial: interstitial.isEmpty ? test.interstitial : interstitial,
    );
  }

  final String banner;
  final String native;
  final String interstitial;

  /// 하나라도 테스트 광고면 true. 설정 › 개발용에 보여 준다.
  bool get usesTestAds =>
      banner == test.banner ||
      native == test.native ||
      interstitial == test.interstitial;
}

/// 광고. 화면은 이것만 보고, AdMob SDK는 [AdMobAds]에만 둔다.
/// 테스트와 iOS(아직 AdMob 앱 미등록)에서는 [NoAds]로 아무 광고도 띄우지 않는다.
abstract interface class Ads {
  /// 광고를 요청해도 되는지 (동의 확인과 SDK 초기화가 끝났는지). 앱 시작 뒤 조금 늦게 true가 된다.
  ValueListenable<bool> get ready;

  /// 유럽 등에서 동의를 받은 경우, 설정에서 동의를 바꿀 수 있는 메뉴를 보여야 하는지.
  ValueListenable<bool> get privacyOptionsRequired;

  AdUnits get units;

  /// 기록 저장 뒤처럼 한 일을 마친 때 부른다. 하루 한 번만 전면 광고를 보여 준다.
  /// 보여 줬으면 true.
  Future<bool> maybeShowInterstitial();

  /// 광고 개인정보 설정(동의 다시 고르기) 창.
  Future<void> showPrivacyOptions();
}

class NoAds implements Ads {
  const NoAds();

  static final _off = ValueNotifier(false);

  @override
  ValueListenable<bool> get ready => _off;

  @override
  ValueListenable<bool> get privacyOptionsRequired => _off;

  @override
  AdUnits get units => AdUnits.test;

  @override
  Future<bool> maybeShowInterstitial() async => false;

  @override
  Future<void> showPrivacyOptions() async {}
}

/// 전면 광고를 마지막으로 보여 준 날. 하루 한 번 제한이 앱을 다시 켜도 유지되도록 파일에 둔다.
/// 사용자 기록이 아니라서 기기 DB·백업에는 넣지 않는다.
class InterstitialCap {
  InterstitialCap(this._file, {this._now = DateTime.now});

  final File _file;
  final DateTime Function() _now;
  String? _lastDay;
  bool _loaded = false;

  static String _day(DateTime t) =>
      '${t.year}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  Future<bool> shownToday() async {
    if (!_loaded) {
      _loaded = true;
      try {
        final data = jsonDecode(await _file.readAsString());
        _lastDay =
            (data as Map<String, dynamic>)['lastInterstitialDay'] as String?;
      } on Object {
        _lastDay = null; // 파일이 없거나 깨졌으면 오늘 아직 안 본 것으로 본다.
      }
    }
    return _lastDay == _day(_now());
  }

  Future<void> markShown() async {
    _lastDay = _day(_now());
    _loaded = true;
    try {
      await _file.writeAsString(jsonEncode({'lastInterstitialDay': _lastDay}));
    } on FileSystemException catch (e) {
      debugPrint('광고 기록 저장 실패: $e');
    }
  }
}

/// Google AdMob.
///
/// 앱 시작 순서를 늦추지 않도록 [start]는 첫 화면이 뜬 뒤 백그라운드로 부른다.
/// 1. UMP로 동의가 필요한지 확인하고, 필요하면(유럽 등) 동의 창을 띄운다. 한국 사용자는 보통 필요 없음.
/// 2. 광고를 요청해도 되면 SDK를 초기화하고 [ready]를 켠다.
/// 3. 오늘 전면 광고를 아직 안 보여 줬으면 하나 미리 받아 둔다.
class AdMobAds implements Ads {
  AdMobAds({required this.units, required this._cap});

  @override
  final AdUnits units;
  final InterstitialCap _cap;

  final _ready = ValueNotifier(false);
  final _privacyOptionsRequired = ValueNotifier(false);
  InterstitialAd? _interstitial;
  bool _loadingInterstitial = false;

  @override
  ValueListenable<bool> get ready => _ready;

  @override
  ValueListenable<bool> get privacyOptionsRequired => _privacyOptionsRequired;

  Future<void> start() async {
    try {
      await _updateConsent().timeout(
        const Duration(seconds: 15),
        onTimeout: () => debugPrint('[광고] 동의 확인이 늦어 지난 동의 상태로 진행'),
      );
      if (!await ConsentInformation.instance.canRequestAds()) {
        debugPrint('[광고] 동의가 없어 광고를 요청하지 않음');
        return;
      }
      _privacyOptionsRequired.value =
          await ConsentInformation.instance
              .getPrivacyOptionsRequirementStatus() ==
          PrivacyOptionsRequirementStatus.required;
      await MobileAds.instance.initialize();
      _ready.value = true;
      debugPrint('[광고] 준비됨${units.usesTestAds ? ' (테스트 광고)' : ''}');
      unawaited(_preloadInterstitial());
    } on Object catch (e) {
      // 광고가 안 떠도 앱은 그대로 쓸 수 있어야 한다.
      debugPrint('[광고] 시작 실패: $e');
    }
  }

  Future<void> _updateConsent() {
    final done = Completer<void>();
    ConsentInformation.instance.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () async {
        await ConsentForm.loadAndShowConsentFormIfRequired((error) {
          if (error != null) debugPrint('[광고] 동의 창 오류: ${error.message}');
        });
        if (!done.isCompleted) done.complete();
      },
      (error) {
        debugPrint('[광고] 동의 정보 확인 실패: ${error.message}');
        if (!done.isCompleted) done.complete();
      },
    );
    return done.future;
  }

  Future<void> _preloadInterstitial() async {
    if (_interstitial != null || _loadingInterstitial) return;
    if (await _cap.shownToday()) return;
    _loadingInterstitial = true;
    await InterstitialAd.load(
      adUnitId: units.interstitial,
      request: const AdRequest(),
      adLoadCallback: InterstitialAdLoadCallback(
        onAdLoaded: (ad) {
          _loadingInterstitial = false;
          _interstitial = ad;
        },
        onAdFailedToLoad: (error) {
          _loadingInterstitial = false;
          debugPrint('[광고] 전면 광고 받기 실패: ${error.code} ${error.message}');
        },
      ),
    );
  }

  @override
  Future<bool> maybeShowInterstitial() async {
    if (!_ready.value) return false;
    if (await _cap.shownToday()) return false;
    final ad = _interstitial;
    if (ad == null) {
      // 아직 못 받았으면 이번엔 넘기고 다음 기회를 위해 받아 둔다 (자정을 넘겨 켜 둔 경우 포함).
      unawaited(_preloadInterstitial());
      return false;
    }
    _interstitial = null;
    ad.fullScreenContentCallback = FullScreenContentCallback(
      onAdDismissedFullScreenContent: (ad) => ad.dispose(),
      onAdFailedToShowFullScreenContent: (ad, error) {
        debugPrint('[광고] 전면 광고 표시 실패: ${error.message}');
        ad.dispose();
      },
    );
    await _cap.markShown();
    await ad.show();
    return true;
  }

  @override
  Future<void> showPrivacyOptions() =>
      ConsentForm.showPrivacyOptionsForm((error) {
        if (error != null) debugPrint('[광고] 개인정보 설정 창 오류: ${error.message}');
      });
}
