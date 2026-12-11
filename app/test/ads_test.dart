import 'dart:io';

import 'package:dinner_decision/app/ads/ad_widgets.dart';
import 'package:dinner_decision/app/ads/ads.dart';
import 'package:dinner_decision/app/app.dart';
import 'package:dinner_decision/data/providers.dart';
import 'package:dinner_decision/data/repositories/place_repository.dart';
import 'package:dinner_decision/features/nearby/nearby_screen.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'support.dart';

/// 광고 SDK를 부르지 않는 가짜. 전면 광고를 몇 번 요청했는지만 센다.
/// ready가 false라 화면의 광고 자리는 그리지 않는다 (테스트에는 AdMob 플랫폼 코드가 없음).
class FakeAds implements Ads {
  int interstitialRequests = 0;

  @override
  final ValueNotifier<bool> ready = ValueNotifier(false);

  @override
  final ValueNotifier<bool> privacyOptionsRequired = ValueNotifier(false);

  @override
  AdUnits get units => AdUnits.test;

  @override
  Future<bool> maybeShowInterstitial() async {
    interstitialRequests++;
    return false;
  }

  @override
  Future<void> showPrivacyOptions() async {}
}

void main() {
  group('withAdSlots', () {
    List<int> slotsOf(List<int?> rows) => [
      for (var i = 0; i < rows.length; i++)
        if (rows[i] == null) i,
    ];

    test('5번째 식당 뒤, 그 뒤로 10곳마다 광고 자리를 넣는다', () {
      final rows = withAdSlots(List.generate(25, (i) => i));
      // 식당 5곳 뒤(5), 식당 15곳 뒤(앞 광고 1개 포함 16). 25곳째는 목록 끝이라 넣지 않는다.
      expect(slotsOf(rows), [5, 16]);
      expect(rows.whereType<int>(), List.generate(25, (i) => i));
    });

    test('짧은 목록에는 넣지 않고, 목록 끝에는 붙이지 않는다', () {
      expect(slotsOf(withAdSlots(List.generate(3, (i) => i))), isEmpty);
      expect(slotsOf(withAdSlots(List.generate(5, (i) => i))), isEmpty);
      expect(slotsOf(withAdSlots(List.generate(6, (i) => i))), [5]);
    });

    test('최대 3개까지만', () {
      expect(slotsOf(withAdSlots(List.generate(100, (i) => i))).length, 3);
    });
  });

  group('InterstitialCap', () {
    late Directory temp;
    setUp(() => temp = Directory.systemTemp.createTempSync('ads_cap'));
    tearDown(() => temp.deleteSync(recursive: true));

    test('하루 한 번: 보여 준 날은 true, 다음 날은 false', () async {
      final file = File('${temp.path}/ads_state.json');
      var now = DateTime(2026, 12, 11, 19);
      final cap = InterstitialCap(file, now: () => now);
      expect(await cap.shownToday(), isFalse);

      await cap.markShown();
      expect(await cap.shownToday(), isTrue);
      // 앱을 다시 켜도(새 객체) 기억한다.
      expect(await InterstitialCap(file, now: () => now).shownToday(), isTrue);

      now = DateTime(2026, 12, 12, 8);
      expect(await cap.shownToday(), isFalse);
    });

    test('파일이 깨졌으면 아직 안 본 것으로 본다', () async {
      final file = File('${temp.path}/ads_state.json')..writeAsStringSync('{');
      expect(await InterstitialCap(file).shownToday(), isFalse);
    });
  });

  test('네이티브 광고 높이는 기본 80, 글자 크기를 키우면 늘어난다', () {
    expect(NativeListAd.heightFor(TextScaler.noScaling), 80);
    expect(NativeListAd.heightFor(const TextScaler.linear(1.5)), 100);
    // 아주 크게 키워도 끝없이 커지지 않는다.
    expect(NativeListAd.heightFor(const TextScaler.linear(3)), 120);
    // 작게 줄여도 80 아래로는 줄이지 않는다.
    expect(NativeListAd.heightFor(const TextScaler.linear(0.85)), 80);
  });

  test('광고 단위 ID를 넣지 않고 빌드하면 테스트 광고를 쓴다', () {
    final units = AdUnits.fromEnvironment();
    expect(units.banner, AdUnits.test.banner);
    expect(units.usesTestAds, isTrue);
  });

  testWidgets('새 기록을 저장하면 전면 광고를 요청한다', (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final ads = FakeAds();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appConfigProvider.overrideWithValue(loadTestConfig()),
          clockProvider.overrideWithValue(() => testToday),
          placeRepositoryProvider.overrideWithValue(
            FakePlaceRepository(delay: Duration.zero),
          ),
          adsProvider.overrideWithValue(ads),
        ],
        child: const DinnerDecisionApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('성수 할매순대국'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('오늘 여기서 먹었어요'));
    await tester.pumpAndSettle();
    expect(ads.interstitialRequests, 0);

    await tester.tap(find.widgetWithText(FilledButton, '저장'));
    await tester.pumpAndSettle();
    expect(find.text('기록했어요. 달력에 점이 생겼어요'), findsOneWidget);
    expect(ads.interstitialRequests, 1);
  });
}
