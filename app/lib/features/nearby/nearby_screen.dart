import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/ads/ad_widgets.dart';
import '../../app/router.dart';
import '../../app/theme/app_colors.dart';
import '../../app/theme/app_spacing.dart';
import '../../app/widgets/common_widgets.dart';
import '../../app/widgets/cuisine_widgets.dart';
import '../../app/widgets/load_error.dart';
import '../../app/widgets/restaurant_tile.dart';
import '../../app/widgets/weather_text.dart';
import '../../core/geo.dart';
import '../../data/providers.dart';
import '../../domain/models/cuisine.dart';
import '../../domain/models/restaurant.dart';
import 'nearby_controller.dart';
import 'nearby_map.dart';

/// S-10 주변 목록 / S-11 주변 지도.
class NearbyScreen extends ConsumerWidget {
  const NearbyScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final locationState = ref.watch(locationStateProvider);
    final location = locationState.location;
    final view = ref.watch(nearbyViewProvider);
    final weather = ref.watch(weatherProvider);

    return Scaffold(
      appBar: AppBar(
        titleSpacing: Gap.sm,
        title: TextButton.icon(
          onPressed: () => context.push(Routes.location),
          icon: const Icon(Icons.place_outlined),
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: Text(
                  location?.name ??
                      (locationState.locating ? '위치 찾는 중…' : '위치 설정'),
                  style: context.text.titleLarge,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const Icon(Icons.arrow_drop_down),
            ],
          ),
        ),
        actions: [
          IconButton(
            tooltip: view.mapMode ? '목록으로 보기' : '지도로 보기',
            onPressed: ref.read(nearbyViewProvider.notifier).toggleMap,
            icon: Icon(
              view.mapMode ? Icons.format_list_bulleted : Icons.map_outlined,
            ),
          ),
          IconButton(
            tooltip: '새로고침',
            onPressed: () => ref
              ..invalidate(nearbyPlacesProvider)
              ..invalidate(weatherProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.lg, Gap.sm),
            child: WeatherSummary(
              weather: weather,
              style: context.text.bodySmall,
            ),
          ),
          const _CuisineFilterBar(),
          const _LoadStatus(),
          if (!view.mapMode) const _ListTools(),
          Expanded(
            child: view.mapMode ? const NearbyMap() : const _NearbyList(),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: view.mapMode
          ? null
          : FloatingActionButton.extended(
              // 탭마다 떠 있는 버튼이 있어서 서로 다른 이름을 붙여야 한다.
              heroTag: 'nearby-recommend',
              onPressed: () => context.go(Routes.recommend),
              icon: const Icon(Icons.auto_awesome),
              label: const Text('오늘의 추천 받기'),
            ),
    );
  }
}

class _CuisineFilterBar extends ConsumerWidget {
  const _CuisineFilterBar();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selected = ref.watch(nearbyViewProvider.select((v) => v.cuisine));
    final places = ref.watch(shownPlacesProvider).value;
    int? count(Cuisine? c) => places == null
        ? null
        : c == null
        ? places.length
        : places.where((p) => p.restaurant.cuisine == c).length;

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.lg, Gap.sm),
      child: Row(
        children: [
          for (final c in <Cuisine?>[null, ...Cuisine.filterable])
            Padding(
              padding: const EdgeInsets.only(right: Gap.sm),
              child: CuisineChip(
                cuisine: c,
                count: count(c),
                selected: selected == c,
                onSelected: () =>
                    ref.read(nearbyViewProvider.notifier).setCuisine(c),
              ),
            ),
        ],
      ),
    );
  }
}

/// 주변 식당을 불러온 정도. 식당이 많은 동네는 가까운 곳부터 먼저 보여주고
/// 나머지를 이어 받으므로, 그동안 몇 곳을 찾았는지와 진행 막대를 보여준다.
class _LoadStatus extends ConsumerWidget {
  const _LoadStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final async = ref.watch(nearbyPlacesProvider);
    final data = async.value;
    void reload() => ref.invalidate(nearbyPlacesProvider);

    Widget? child;
    if (data == null) {
      // 오류는 목록 자리에서 안내한다.
      if (!async.hasError) {
        child = const _StatusLine(text: '주변 식당을 찾는 중이에요…', busy: true);
      }
    } else if (async.isLoading) {
      child = const _StatusLine(text: '다시 불러오는 중이에요…', busy: true);
    } else if (data.loadingMore) {
      child = _StatusLine(
        text: '가까운 ${data.places.length}곳을 먼저 보여드려요 · 더 찾는 중…',
        busy: true,
      );
    } else if (data.error != null) {
      child = _StatusLine(
        text: '${data.places.length}곳까지 불러왔어요 · 나머지는 못 불러왔어요',
        actionLabel: '다시 시도',
        onAction: reload,
      );
    } else if (!data.complete) {
      child = _StatusLine(
        text: '식당이 많아 가까운 ${data.places.length}곳만 보여요',
        actionLabel: '더 불러오기',
        onAction: reload,
      );
    }
    return AnimatedSize(
      duration: const Duration(milliseconds: 200),
      alignment: Alignment.topCenter,
      child: child ?? const SizedBox(width: double.infinity),
    );
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.text,
    this.busy = false,
    this.actionLabel,
    this.onAction,
  });

  final String text;
  final bool busy;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final action = actionLabel;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            Gap.lg,
            0,
            action == null ? Gap.lg : Gap.xs,
            action == null ? Gap.xs : 0,
          ),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  text,
                  style: context.text.bodySmall,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              if (action != null)
                TextButton(onPressed: onAction, child: Text(action)),
            ],
          ),
        ),
        if (busy)
          const LinearProgressIndicator(
            minHeight: 2,
            semanticsLabel: '주변 식당 불러오는 중',
          ),
      ],
    );
  }
}

class _ListTools extends ConsumerWidget {
  const _ListTools();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = ref.watch(nearbyViewProvider);
    final controller = ref.read(nearbyViewProvider.notifier);
    return Padding(
      padding: const EdgeInsets.fromLTRB(Gap.lg, 0, Gap.xs, 0),
      child: Row(
        children: [
          Text('정렬', style: context.text.bodySmall),
          const SizedBox(width: Gap.sm),
          // 글자를 키워도 오른쪽 체크박스 글자가 줄바꿈되지 않도록 정렬 쪽이 줄어들게 한다.
          Expanded(
            child: Align(
              alignment: Alignment.centerLeft,
              child: DropdownButton<NearbySort>(
                value: view.sort,
                isDense: true,
                underline: const SizedBox.shrink(),
                style: context.text.titleSmall,
                onChanged: (sort) => controller.setSort(sort!),
                items: [
                  for (final s in NearbySort.values)
                    DropdownMenuItem(value: s, child: Text(s.label)),
                ],
              ),
            ),
          ),
          InkWell(
            onTap: () => controller.setHideRecent(!view.hideRecent),
            borderRadius: BorderRadius.circular(8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Checkbox(
                  value: view.hideRecent,
                  onChanged: (v) => controller.setHideRecent(v ?? false),
                ),
                Text('최근 간 곳 숨김', style: context.text.bodySmall),
                const SizedBox(width: Gap.sm),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _NearbyList extends ConsumerWidget {
  const _NearbyList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final list = ref.watch(nearbyListProvider);
    final lastVisit = ref.watch(lastVisitDaysProvider);
    final radiusM = ref.watch(settingsProvider.select((s) => s.radiusM));
    final cuisine = ref.watch(nearbyViewProvider.select((v) => v.cuisine));
    final sample = ref.watch(usesSampleDataProvider);
    final loadingMore = ref.watch(
      nearbyPlacesProvider.select((a) => a.value?.loadingMore ?? false),
    );
    final adsReady = ref.watch(adsReadyProvider);

    return list.when(
      loading: () => const ListSkeleton(),
      error: (error, _) => LoadErrorView(
        error: error,
        onRetry: () => ref.invalidate(nearbyPlacesProvider),
      ),
      data: (places) {
        // 가까운 곳에 맞는 식당이 없어도 이어 받는 중이면 더 기다린다.
        if (places.isEmpty && loadingMore) return const ListSkeleton();
        if (places.isEmpty) {
          final what = cuisine == null ? '식당' : '${cuisine.label} 식당';
          return StateView(
            emoji: '🍽',
            title: '${formatDistance(radiusM)} 안에 $what이 없어요',
            actionLabel: radiusM < 2000 ? '반경 2km로 넓히기' : null,
            onAction: () => ref
                .read(settingsProvider.notifier)
                .update((s) => s.copyWith(radiusM: 2000)),
          );
        }
        // 식당 사이에 광고 자리를 끼운다. 광고 자리는 null.
        final rows = adsReady
            ? withAdSlots(places)
            : List<NearbyPlace?>.of(places);
        bool isAd(int i) => i < rows.length && rows[i] == null;
        return RefreshIndicator(
          onRefresh: () {
            ref.invalidate(weatherProvider);
            return ref.refresh(nearbyPlacesProvider.future);
          },
          child: ListView.separated(
            // 떠 있는 추천 버튼에 마지막 줄이 가리지 않게 아래를 비운다.
            padding: const EdgeInsets.only(bottom: 96),
            itemCount: rows.length + 1,
            // 광고 앞뒤 구분선은 광고가 직접 그린다 (광고를 못 받으면 선도 같이 없어진다).
            separatorBuilder: (_, i) => isAd(i) || isAd(i + 1)
                ? const SizedBox.shrink()
                : const Divider(),
            itemBuilder: (context, index) {
              if (index == rows.length) {
                return Padding(
                  padding: const EdgeInsets.all(Gap.lg),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      // 가까운 곳부터 보여주는 중이면 목록 끝에서 더 찾고 있다고 알린다.
                      if (loadingMore)
                        Padding(
                          padding: const EdgeInsets.only(bottom: Gap.md),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const SizedBox.square(
                                dimension: 16,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              const SizedBox(width: Gap.sm),
                              Text(
                                '더 먼 식당을 찾는 중이에요',
                                style: context.text.bodySmall,
                              ),
                            ],
                          ),
                        ),
                      Text(
                        sample
                            ? '줄을 왼쪽으로 밀면 숨길 수 있어요 · 지금은 예시 데이터예요'
                            : '줄을 왼쪽으로 밀면 숨길 수 있어요 · 장소 정보: 카카오',
                        style: context.text.labelSmall,
                      ),
                    ],
                  ),
                );
              }
              final place = rows[index];
              if (place == null) return const NativeListAd(divided: true);
              return _DismissibleRow(
                place: place,
                lastVisitDays: lastVisit[place.restaurant.id],
              );
            },
          ),
        );
      },
    );
  }
}

class _DismissibleRow extends ConsumerWidget {
  const _DismissibleRow({required this.place, required this.lastVisitDays});

  final NearbyPlace place;
  final int? lastVisitDays;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = place.restaurant;
    return Dismissible(
      key: ValueKey(r.id),
      direction: DismissDirection.endToStart,
      background: Container(
        color: context.scheme.error,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: Gap.xl),
        child: Text(
          '숨기기',
          style: context.text.labelLarge?.copyWith(
            color: context.scheme.onError,
          ),
        ),
      ),
      onDismissed: (_) => hideRestaurant(ref, ScaffoldMessenger.of(context), r),
      child: RestaurantTile(
        place: place,
        lastVisitDays: lastVisitDays,
        onTap: () => context.push(Routes.restaurant(r.id)),
      ),
    );
  }
}

/// 목록에 광고 자리(null)를 끼운다: [first]번째 식당 뒤, 그 뒤로 [every]곳마다, 최대 [max]개.
/// 목록이 [first]곳 이하로 짧으면 넣지 않는다.
@visibleForTesting
List<T?> withAdSlots<T>(
  List<T> items, {
  int first = 5,
  int every = 10,
  int max = 3,
}) {
  final rows = <T?>[];
  var ads = 0;
  for (var i = 0; i < items.length; i++) {
    rows.add(items[i]);
    final count = i + 1;
    final isSlot = count >= first && (count - first) % every == 0;
    if (isSlot && ads < max && count < items.length) {
      rows.add(null);
      ads++;
    }
  }
  return rows;
}

/// 식당을 숨기고 되돌리기 알림을 띄운다.
void hideRestaurant(
  WidgetRef ref,
  ScaffoldMessengerState messenger,
  Restaurant restaurant,
) {
  final excluded = ref.read(excludedProvider.notifier)..hide(restaurant);
  showUndo(
    messenger,
    '${restaurant.name} 숨김',
    () => excluded.restore(restaurant.id),
  );
}
