import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:material_ui/material_ui.dart';

import '../../data/providers.dart';
import '../theme/app_colors.dart';
import '../theme/app_spacing.dart';
import 'ads.dart';

/// 광고 자리 위의 작은 "광고" 표시. 식당 정보와 헷갈리지 않게 한다 (AdMob 정책: 광고임을 분명히).
class _AdLabel extends StatelessWidget {
  const _AdLabel();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: Gap.xs),
      child: Text(
        '광고',
        style: context.text.labelSmall?.copyWith(
          color: context.colors.textSecondary,
        ),
      ),
    );
  }
}

/// 광고 준비(동의·초기화)가 끝나면 [builder]를 그린다. 그 전이나 광고를 안 쓰면 빈칸.
class _WhenAdsReady extends ConsumerWidget {
  const _WhenAdsReady({required this.builder});

  final Widget Function(BuildContext context, Ads ads) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ads = ref.watch(adsProvider);
    return ValueListenableBuilder<bool>(
      valueListenable: ads.ready,
      builder: (context, ready, _) =>
          ready ? builder(context, ads) : const SizedBox.shrink(),
    );
  }
}

/// 화면 내용 사이에 넣는 배너 (식당 상세 아래쪽).
/// 버튼 바로 옆에 붙이면 잘못 누르기 쉬워 정책 위반이 될 수 있으므로 스크롤 내용 안에 둔다.
class InlineBannerAd extends StatelessWidget {
  const InlineBannerAd({super.key});

  @override
  Widget build(BuildContext context) {
    return _WhenAdsReady(
      builder: (context, ads) => LayoutBuilder(
        builder: (context, constraints) => _InlineBanner(
          adUnitId: ads.units.banner,
          width: (constraints.maxWidth - Gap.lg * 2).truncate(),
        ),
      ),
    );
  }
}

class _InlineBanner extends StatefulWidget {
  const _InlineBanner({required this.adUnitId, required this.width});

  final String adUnitId;
  final int width;

  @override
  State<_InlineBanner> createState() => _InlineBannerState();
}

class _InlineBannerState extends State<_InlineBanner> {
  BannerAd? _ad;
  AdSize? _size;

  @override
  void initState() {
    super.initState();
    final banner = BannerAd(
      adUnitId: widget.adUnitId,
      // 화면 폭에 맞춘 인라인 적응형 배너. 실제 높이는 받은 뒤에 알 수 있다.
      size: AdSize.getCurrentOrientationInlineAdaptiveBannerAdSize(
        widget.width,
      ),
      request: const AdRequest(),
      listener: BannerAdListener(
        onAdLoaded: (ad) async {
          final size = await (ad as BannerAd).getPlatformAdSize();
          if (!mounted || size == null) return;
          setState(() => _size = size);
        },
        onAdFailedToLoad: (ad, error) {
          debugPrint('[광고] 배너 받기 실패: ${error.code} ${error.message}');
          ad.dispose();
          if (mounted) setState(() => _ad = null);
        },
      ),
    );
    _ad = banner;
    banner.load();
  }

  @override
  void dispose() {
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ad = _ad;
    final size = _size;
    if (ad == null || size == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.lg, Gap.lg, Gap.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AdLabel(),
          Center(
            child: SizedBox(
              width: size.width.toDouble(),
              height: size.height.toDouble(),
              child: AdWidget(ad: ad),
            ),
          ),
        ],
      ),
    );
  }
}

/// 주변 목록 사이에 끼우는 네이티브 광고 (Google 작은 템플릿).
/// 목록을 스크롤해 화면 밖으로 나가도 다시 받지 않도록 살려 둔다.
class NativeListAd extends StatelessWidget {
  const NativeListAd({super.key, this.divided = false});

  /// 광고를 받았을 때만 위아래에 구분선을 그린다 (목록 안에 넣을 때).
  final bool divided;

  /// 작은 템플릿 높이. 실기기(SM G981N, 기본 글자 크기)에서 내용이 약 75라 80으로 잡고,
  /// 휴대폰 글자 크기를 키우면 글자 줄이 커지는 만큼 늘린다 (아이콘은 글자 크기와 무관).
  static double heightFor(TextScaler scaler) {
    final scale = scaler.scale(1).clamp(1.0, 2.0);
    return 80 + 40 * (scale - 1);
  }

  @override
  Widget build(BuildContext context) {
    return _WhenAdsReady(
      builder: (context, ads) =>
          _NativeAd(adUnitId: ads.units.native, divided: divided),
    );
  }
}

class _NativeAd extends StatefulWidget {
  const _NativeAd({required this.adUnitId, required this.divided});

  final String adUnitId;
  final bool divided;

  @override
  State<_NativeAd> createState() => _NativeAdState();
}

class _NativeAdState extends State<_NativeAd>
    with AutomaticKeepAliveClientMixin {
  NativeAd? _ad;
  bool _loaded = false;

  /// 광고를 요청할 때의 테마. 템플릿 색은 받을 때 정해지므로, 테마가 바뀌면 그 색으로 다시 받는다.
  /// 받기에 실패하면 같은 테마에서는 다시 요청하지 않는다.
  Brightness? _requestedFor;

  @override
  bool get wantKeepAlive => true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final brightness = Theme.of(context).brightness;
    if (brightness == _requestedFor) return;
    _requestedFor = brightness;
    _ad?.dispose();
    _ad = null;
    _loaded = false;
    _load();
  }

  void _load() {
    final scheme = context.scheme;
    final colors = context.colors;
    final ad = NativeAd(
      adUnitId: widget.adUnitId,
      request: const AdRequest(),
      nativeTemplateStyle: NativeTemplateStyle(
        templateType: TemplateType.small,
        mainBackgroundColor: scheme.surface,
        cornerRadius: 0,
        callToActionTextStyle: NativeTemplateTextStyle(
          textColor: scheme.onPrimary,
          backgroundColor: colors.brand,
          style: NativeTemplateFontStyle.bold,
          size: 14,
        ),
        primaryTextStyle: NativeTemplateTextStyle(
          textColor: scheme.onSurface,
          style: NativeTemplateFontStyle.bold,
          size: 15,
        ),
        secondaryTextStyle: NativeTemplateTextStyle(
          textColor: colors.textSecondary,
          size: 13,
        ),
        tertiaryTextStyle: NativeTemplateTextStyle(
          textColor: colors.textSecondary,
          size: 13,
        ),
      ),
      listener: NativeAdListener(
        // 테마가 바뀌어 버린 예전 광고의 늦은 응답은 무시한다.
        onAdLoaded: (ad) {
          if (mounted && identical(ad, _ad)) setState(() => _loaded = true);
        },
        onAdFailedToLoad: (ad, error) {
          debugPrint('[광고] 네이티브 받기 실패: ${error.code} ${error.message}');
          ad.dispose();
          if (mounted && identical(ad, _ad)) setState(() => _ad = null);
        },
      ),
    );
    _ad = ad;
    ad.load();
  }

  @override
  void dispose() {
    _ad?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final ad = _ad;
    if (ad == null || !_loaded) return const SizedBox.shrink();
    final content = Padding(
      padding: const EdgeInsets.fromLTRB(Gap.lg, Gap.sm, Gap.lg, Gap.sm),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const _AdLabel(),
          SizedBox(
            height: NativeListAd.heightFor(MediaQuery.textScalerOf(context)),
            child: AdWidget(ad: ad),
          ),
        ],
      ),
    );
    if (!widget.divided) return content;
    return Column(children: [const Divider(), content, const Divider()]);
  }
}
