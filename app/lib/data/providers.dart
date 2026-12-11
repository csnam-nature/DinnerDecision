import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/dates.dart';
import '../core/geo.dart';
import '../domain/models/app_location.dart';
import '../domain/models/app_settings.dart';
import '../domain/models/meal_log.dart';
import '../domain/models/restaurant.dart';
import '../domain/models/weather.dart';
import '../domain/recommend/recommend_engine.dart';
import '../app/ads/ads.dart';
import '../app/firebase_setup.dart';
import 'api/api_client.dart';
import 'app_config.dart';
import 'device_files.dart';
import 'external_launcher.dart';
import 'local/backup_service.dart';
import 'local/photo_store.dart';
import 'local/stored_data.dart';
import 'repositories/location_repository.dart';
import 'repositories/place_repository.dart';
import 'repositories/weather_repository.dart';
import 'sample/sample_data.dart';

/// 지금 시각. 테스트에서 날짜를 고정하려고 따로 둔다.
final clockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// main()에서 읽은 규칙 파일. ProviderScope에서 값을 넣어 준다.
final appConfigProvider = Provider<AppConfig>(
  (ref) =>
      throw UnimplementedError('ProviderScope에서 appConfigProvider 값을 넣어야 합니다'),
);

/// Firebase(오류 수집·앱 인증)를 켰는지. main()에서 넣는다. 테스트와 설정 파일이 없을 때는 false.
final firebaseEnabledProvider = Provider<bool>((ref) => false);

/// 처리하지 못한 오류를 남기는 곳 (Crashlytics). 기본은 아무것도 하지 않는다.
final errorReporterProvider = Provider<ErrorReporter>(
  (ref) => const NoopErrorReporter(),
);

/// 광고 (AdMob). Android 앱이면 main()에서 [AdMobAds]를 넣는다.
/// 기본값(테스트·iOS)은 광고를 띄우지 않는다.
final adsProvider = Provider<Ads>((ref) => const NoAds());

/// 광고 준비(동의 확인·초기화)가 끝났는지. 목록에 광고 자리를 만들지 정할 때 쓴다.
final adsReadyProvider = Provider<bool>((ref) {
  final ready = ref.watch(adsProvider).ready;
  void changed() => ref.invalidateSelf();
  ready.addListener(changed);
  ref.onDispose(() => ready.removeListener(changed));
  return ready.value;
});

/// 서버 요청에 붙일 App Check 토큰. Firebase를 켜면 main()에서 넣는다.
final appCheckTokenProvider = Provider<TokenProvider?>((ref) => null);

/// 서버 클라이언트. 서버 주소(API_BASE_URL) 없이 빌드하면 null이고, 예시 데이터로 동작한다.
final apiClientProvider = Provider<ApiClient?>(
  (ref) => apiBaseUrl.isEmpty
      ? null
      : ApiClient(
          baseUrl: apiBaseUrl,
          appCheckToken: ref.watch(appCheckTokenProvider),
        ),
);

/// 예시 데이터로 동작하는지. 화면의 '예시 데이터' 안내에 쓴다.
final usesSampleDataProvider = Provider<bool>(
  (ref) => ref.watch(apiClientProvider) == null,
);

/// 다른 앱·웹 열기 (네이버 지도, 카카오 장소, 전화).
final externalLauncherProvider = Provider<ExternalLauncher>(
  (ref) => const UrlLauncherExternal(),
);

final restaurantLinksProvider = Provider<RestaurantLinks>(
  (ref) => RestaurantLinks(ref.watch(externalLauncherProvider)),
);

final recommendEngineProvider = Provider<RecommendEngine>(
  (ref) => RecommendEngine(rules: ref.watch(appConfigProvider).weatherRules),
);

// ── 기기 저장 ────────────────────────────────────────

/// 기기 저장소. main()에서 서버 모드면 기기 DB(drift)로 바꿔 넣는다.
/// 기본값(예시 데이터 모드·테스트)은 저장하지 않는 메모리 저장소.
final localStoreProvider = Provider<LocalStore>((ref) => MemoryStore());

/// 앱을 켤 때 기기에서 읽은 값. 백업에서 복원하면 통째로 바뀌고,
/// 기록·설정·숨긴 식당 controller들이 이 값으로 다시 시작한다.
class StoredDataController extends Notifier<StoredData> {
  StoredDataController([this._initial]);

  final StoredData? _initial;

  @override
  StoredData build() =>
      _initial ??
      StoredData(
        logs: sampleMealLogs(ref.read(clockProvider)()),
        onboardingDone: true,
      );

  void replace(StoredData data) => state = data;
}

final storedDataProvider = NotifierProvider<StoredDataController, StoredData>(
  StoredDataController.new,
);

/// 기록 사진 폴더. main()에서 앱 폴더로 정해 넣는다. null이면 사진 기능을 숨긴다.
final photoStoreProvider = Provider<PhotoStore?>((ref) => null);

/// 사진 고르기·파일 공유·파일 고르기.
final deviceFilesProvider = Provider<DeviceFiles>(
  (ref) => const PlatformDeviceFiles(),
);

final backupServiceProvider = Provider<BackupService>(BackupService.new);

/// 저장은 기다리지 않는다. 화면은 메모리 값으로 바로 바뀌고, 실패하면 로그만 남긴다.
void _persist(Future<void> write, String what) {
  unawaited(write.catchError((Object e) => debugPrint('기기 저장 실패($what): $e')));
}

// ── 설정 ──────────────────────────────────────────────

class SettingsController extends Notifier<AppSettings> {
  @override
  AppSettings build() =>
      ref.watch(storedDataProvider.select((d) => d.settings));

  void update(AppSettings Function(AppSettings current) change) {
    state = change(state);
    _persist(ref.read(localStoreProvider).saveSettings(state), '설정');
  }

  void toggleDislike(String tag) {
    final tags = {...state.dislikedTags};
    if (!tags.remove(tag)) tags.add(tag);
    update((s) => s.copyWith(dislikedTags: tags));
  }
}

final settingsProvider = NotifierProvider<SettingsController, AppSettings>(
  SettingsController.new,
);

/// 기록하거나 숨길 때 저장해 둔 식당 정보. 지금 주변에 없는 식당의 상세에 쓴다.
class KnownRestaurantsController extends Notifier<Map<String, Restaurant>> {
  @override
  Map<String, Restaurant> build() =>
      ref.watch(storedDataProvider.select((d) => d.restaurants));

  void remember(Restaurant r) => state = {...state, r.id: r};
}

final knownRestaurantsProvider =
    NotifierProvider<KnownRestaurantsController, Map<String, Restaurant>>(
      KnownRestaurantsController.new,
    );

/// 사용자가 숨긴 식당. id → 식당.
class ExcludedController extends Notifier<Map<String, Restaurant>> {
  @override
  Map<String, Restaurant> build() =>
      ref.watch(storedDataProvider.select((d) => d.excluded));

  void hide(Restaurant restaurant) {
    state = {...state, restaurant.id: restaurant};
    ref.read(knownRestaurantsProvider.notifier).remember(restaurant);
    _persist(
      ref.read(localStoreProvider).setExcluded(restaurant, excluded: true),
      '숨긴 식당',
    );
  }

  void restore(String id) {
    final restaurant = state[id];
    if (restaurant == null) return;
    state = {...state}..remove(id);
    _persist(
      ref.read(localStoreProvider).setExcluded(restaurant, excluded: false),
      '숨긴 식당',
    );
  }
}

final excludedProvider =
    NotifierProvider<ExcludedController, Map<String, Restaurant>>(
      ExcludedController.new,
    );

/// 첫 실행 안내(온보딩)를 마쳤는지.
class OnboardingController extends Notifier<bool> {
  @override
  bool build() => ref.watch(storedDataProvider.select((d) => d.onboardingDone));

  void complete() {
    if (state) return;
    state = true;
    _persist(ref.read(localStoreProvider).setOnboardingDone(), '온보딩');
  }
}

final onboardingDoneProvider = NotifierProvider<OnboardingController, bool>(
  OnboardingController.new,
);

// ── 위치·날씨 ─────────────────────────────────────────

final locationRepositoryProvider = Provider<LocationRepository>((ref) {
  final client = ref.watch(apiClientProvider);
  return client == null
      ? const FakeLocationRepository()
      : DeviceLocationRepository(client);
});

/// 기준 위치와 GPS로 찾는 중인지, 실패했는지.
class LocationState {
  const LocationState({this.location, this.locating = false, this.failure});

  /// 아직 못 정했으면 null.
  final AppLocation? location;
  final bool locating;
  final LocationFailure? failure;
}

class LocationController extends Notifier<LocationState> {
  @override
  LocationState build() {
    if (ref.watch(usesSampleDataProvider)) {
      return LocationState(location: sampleLocations.first);
    }
    // 첫 실행 안내 중이면 안내 화면에서 위치 권한을 물은 뒤에 찾는다.
    if (!ref.read(onboardingDoneProvider)) return const LocationState();
    // 서버를 쓰면 켤 때 GPS로 현재 위치를 찾는다.
    Future.microtask(locateMe);
    return const LocationState(locating: true);
  }

  /// GPS로 현재 위치를 찾는다. 실패하면 이전 위치를 그대로 두고 이유를 남긴다.
  Future<LocationFailure?>? _running;

  /// 이미 찾는 중이면 새로 시작하지 않고 그 결과를 같이 기다린다.
  /// (권한 창이 떠 있는데 또 요청하면 geolocator가 오류를 낸다.)
  Future<LocationFailure?> locateMe() =>
      _running ??= _locate().whenComplete(() => _running = null);

  Future<LocationFailure?> _locate() async {
    state = LocationState(location: state.location, locating: true);
    LocationFailure failure;
    try {
      final found = await ref.read(locationRepositoryProvider).current();
      if (!ref.mounted) return null;
      state = LocationState(location: found);
      return null;
    } on LocationException catch (e) {
      failure = e.failure;
    } on Object catch (e) {
      // 예상하지 못한 오류(플랫폼 오류 등)도 '찾는 중'에 멈춰 있지 않게 실패로 둔다.
      debugPrint('위치 찾기 실패: $e');
      failure = LocationFailure.timeout;
    }
    if (ref.mounted) {
      state = LocationState(location: state.location, failure: failure);
    }
    return failure;
  }

  void select(AppLocation location) =>
      state = LocationState(location: location);
}

final locationStateProvider =
    NotifierProvider<LocationController, LocationState>(LocationController.new);

/// 기준 위치. 아직 못 정했으면 null.
final locationProvider = Provider<AppLocation?>(
  (ref) => ref.watch(locationStateProvider).location,
);

/// 실패한 불러오기를 다시 할지. Riverpod 3은 기본으로 모든 오류를 10번까지 다시 하는데,
/// 위치 권한·서버 호출 제한 같은 오류는 다시 해도 소용이 없어서 네트워크 오류만 2번 다시 한다.
Duration? retryNetworkErrors(int retryCount, Object error) {
  if (error is ApiException && error.isOffline && retryCount < 2) {
    return Duration(seconds: 1 << retryCount);
  }
  return null;
}

/// 위치가 정해질 때까지 기다린다. GPS가 실패했고 위치가 없으면 [LocationException].
Future<AppLocation> _requireLocation(Ref ref) {
  // '찾는 중' 표시만 바뀔 때는 목록을 다시 불러오지 않도록 위치와 실패 이유만 본다.
  final (location, failure, notSet) = ref.watch(
    locationStateProvider.select(
      (s) => (s.location, s.failure, s.location == null && !s.locating),
    ),
  );
  if (location != null) return Future.value(location);
  if (failure != null) return Future.error(LocationException(failure));
  if (notSet) {
    return Future.error(const LocationException(LocationFailure.notSet));
  }
  // 위치가 바뀌면 이 provider가 다시 계산되므로 그때까지 '불러오는 중'으로 둔다.
  return Completer<AppLocation>().future;
}

/// 설정 › 개발용의 '예시 날씨'. null이면 실제 날씨(서버 `/weather`).
/// 예시 데이터 모드는 서버가 없으니 비 오는 날로 시작한다.
/// 서버 모드에서도 디버그 빌드에서는 예시 날씨로 바꿔 추천을 시험해 볼 수 있다.
class SampleWeatherController extends Notifier<SampleWeather?> {
  @override
  SampleWeather? build() =>
      ref.watch(usesSampleDataProvider) ? SampleWeather.rain : null;

  void select(SampleWeather? value) => state = value;
}

final sampleWeatherProvider =
    NotifierProvider<SampleWeatherController, SampleWeather?>(
      SampleWeatherController.new,
    );

/// 서버 날씨 저장소. 캐시를 들고 있으므로 예시 날씨를 바꿔도 다시 만들지 않는다.
final _apiWeatherRepositoryProvider = Provider<ApiWeatherRepository?>((ref) {
  final client = ref.watch(apiClientProvider);
  return client == null
      ? null
      : ApiWeatherRepository(client, clock: ref.watch(clockProvider));
});

final weatherRepositoryProvider = Provider<WeatherRepository>((ref) {
  final sample = ref.watch(sampleWeatherProvider);
  final api = ref.watch(_apiWeatherRepositoryProvider);
  if (sample != null || api == null) {
    return FakeWeatherRepository((sample ?? SampleWeather.rain).weather);
  }
  return api;
});

/// 지금 날씨. 날씨를 못 받으면 null이고, 추천은 날씨 없이 다양성·거리로만 한다 (PLAN.md 12장).
///
/// 같은 자리에 오래 있어도 날씨가 바뀌도록 받은 날씨는 [weatherRefreshAfter] 뒤에,
/// 못 받았으면 [weatherRetryAfter] 뒤에 다시 받는다 (저장소가 15분 캐시를 하므로
/// 서버를 더 자주 부르지는 않는다).
final weatherProvider = FutureProvider<Weather?>((ref) async {
  void refreshAfter(Duration delay) {
    if (!ref.mounted) return;
    final timer = Timer(delay, ref.invalidateSelf);
    ref.onDispose(timer.cancel);
  }

  final location = await _requireLocation(ref);
  try {
    final weather = await ref
        .watch(weatherRepositoryProvider)
        .fetchCurrent(lat: location.lat, lng: location.lng);
    refreshAfter(weatherRefreshAfter);
    return weather;
  } on ApiException catch (e) {
    debugPrint('날씨를 받지 못함: $e');
    refreshAfter(weatherRetryAfter);
    return null;
  }
});

const weatherRefreshAfter = Duration(minutes: 15);
const weatherRetryAfter = Duration(minutes: 2);

// ── 주변 식당 ─────────────────────────────────────────

final placeRepositoryProvider = Provider<PlaceRepository>((ref) {
  final client = ref.watch(apiClientProvider);
  return client == null
      ? FakePlaceRepository()
      : ApiPlaceRepository(
          client: client,
          mapper: ref.watch(appConfigProvider).cuisineMapper,
        );
});

/// 주변 식당 목록과 불러온 정도.
class NearbyPlaces {
  const NearbyPlaces(
    this.places, {
    this.loadingMore = false,
    this.complete = true,
    this.error,
  });

  /// 지금까지 받은 반경 안 식당. 가까운 순.
  final List<NearbyPlace> places;

  /// 가까운 곳을 먼저 보여주고 나머지를 이어 받는 중인지.
  final bool loadingMore;

  /// 반경 안을 모두 확인했는지. false면 '더 불러오기'로 이어서 채울 수 있다.
  final bool complete;

  /// 이어 받다가 실패한 이유. 받은 만큼은 [places]에 있다.
  final Object? error;
}

/// 현재 위치에서 검색 반경 안에 있는 식당. 가까운 순.
///
/// 식당이 많은 동네는 저장소가 여러 번에 나눠 받는데, 받을 때마다 새 값을 내보내서
/// 첫 묶음(가까운 약 200곳)부터 바로 보여주고 나머지는 뒤에서 채운다.
/// `nearbyPlacesProvider.future`는 그때까지 받은 가장 최근 값이다.
final nearbyPlacesProvider = StreamProvider<NearbyPlaces>((ref) async* {
  final location = await _requireLocation(ref);
  final radiusM = ref.watch(settingsProvider.select((s) => s.radiusM));
  final batches = ref
      .watch(placeRepositoryProvider)
      .watchNearby(lat: location.lat, lng: location.lng, radiusM: radiusM);
  await for (final batch in batches) {
    final places = [
      for (final r in batch.restaurants)
        if (_roundedDistance(location, r) case final d when d <= radiusM)
          NearbyPlace(restaurant: r, distanceM: d),
    ]..sort((a, b) => a.distanceM.compareTo(b.distanceM));
    yield NearbyPlaces(
      places,
      loadingMore: !batch.done,
      complete: batch.complete,
      error: batch.error,
    );
  }
}, retry: retryNetworkErrors);

/// 식당 상세 화면에 보여줄 식당. 위치를 모르면 거리는 null.
class PlaceDetail {
  const PlaceDetail({required this.restaurant, this.distanceM});

  final Restaurant restaurant;
  final int? distanceM;
}

/// 식당 상세 화면용.
///
/// 기록하거나 숨긴 식당은 기기에 저장해 둔 정보로 바로 보여준다. 인터넷이 없거나
/// 위치 권한이 없어도 달력에서 지난 식당을 열 수 있어야 하기 때문이다.
/// 그 밖의 식당은 주변 목록에서 찾는다.
final placeByIdProvider = FutureProvider.family<PlaceDetail?, String>((
  ref,
  id,
) async {
  final location = ref.watch(locationProvider);
  int? distance(Restaurant r) =>
      location == null ? null : _roundedDistance(location, r);

  final known = ref.watch(knownRestaurantsProvider)[id];
  if (known != null) {
    // 이번에 받은 주변 목록에 있으면 그쪽이 더 최신이다 (메모리에서 찾을 뿐 서버를 부르지 않는다).
    final fresh = await ref.read(placeRepositoryProvider).findById(id);
    final restaurant = fresh ?? known;
    return PlaceDetail(restaurant: restaurant, distanceM: distance(restaurant));
  }

  final here = await _requireLocation(ref);
  // 주변 목록을 먼저 받아야 저장소가 식당을 알고 있다. 목록은 여러 번에 나눠 오므로
  // 묶음마다 다시 계산하지 않고, 이 식당이 목록에 들어올 때만 다시 찾는다.
  await ref.watch(
    nearbyPlacesProvider.selectAsync(
      (n) => n.places.any((p) => p.restaurant.id == id),
    ),
  );
  final restaurant = await ref.watch(placeRepositoryProvider).findById(id);
  if (restaurant == null) return null;
  return PlaceDetail(
    restaurant: restaurant,
    distanceM: _roundedDistance(here, restaurant),
  );
}, retry: retryNetworkErrors);

int _roundedDistance(AppLocation from, Restaurant to) =>
    (distanceMeters(from.lat, from.lng, to.lat, to.lng) / 10).round() * 10;

// ── 식사 기록 ─────────────────────────────────────────

/// 식사 기록. 최근 기록이 앞에 온다.
class MealLogController extends Notifier<List<MealLog>> {
  var _nextId = 1;

  @override
  List<MealLog> build() {
    final logs = [...ref.watch(storedDataProvider.select((d) => d.logs))]
      ..sort(MealLog.newestFirst);
    _nextId = logs.fold(0, (max, log) => log.id > max ? log.id : max) + 1;
    return logs;
  }

  int newId() => _nextId++;

  /// 같은 id가 있으면 바꾸고, 없으면 더한다.
  /// [restaurant]가 있으면 식당 정보도 저장해 두어 나중에 상세를 열 수 있게 한다.
  void save(MealLog log, {Restaurant? restaurant}) {
    state = [
      for (final existing in state)
        if (existing.id != log.id) existing,
      log,
    ]..sort(MealLog.newestFirst);
    if (log.id >= _nextId) _nextId = log.id + 1;
    if (restaurant != null) {
      ref.read(knownRestaurantsProvider.notifier).remember(restaurant);
    }
    _persist(
      ref.read(localStoreProvider).saveLog(log, restaurant: restaurant),
      '기록',
    );
  }

  void delete(int id) {
    state = [
      for (final log in state)
        if (log.id != id) log,
    ];
    _persist(ref.read(localStoreProvider).deleteLog(id), '기록 삭제');
  }
}

final mealLogsProvider = NotifierProvider<MealLogController, List<MealLog>>(
  MealLogController.new,
);

/// 식당 id → 마지막으로 간 지 며칠 됐는지.
final lastVisitDaysProvider = Provider<Map<String, int>>((ref) {
  final today = ref.watch(clockProvider)();
  final result = <String, int>{};
  for (final log in ref.watch(mealLogsProvider)) {
    final id = log.restaurantId;
    if (id == null) continue;
    final days = daysBetween(log.date, today);
    if (!result.containsKey(id) || days < result[id]!) result[id] = days;
  }
  return result;
});
