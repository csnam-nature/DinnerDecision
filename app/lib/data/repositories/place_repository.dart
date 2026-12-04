import '../../core/geo.dart';
import '../../domain/cuisine_mapper.dart';
import '../../domain/models/restaurant.dart';
import '../api/api_client.dart';
import '../sample/sample_data.dart';

/// 주변 식당을 한 번 불러올 때 지금까지 받은 결과.
///
/// 식당이 아주 많은 동네는 여러 번에 나눠 받는다. 가까운 곳부터 채우므로
/// 첫 묶음만으로도 화면을 먼저 보여줄 수 있다.
class PlaceBatch {
  const PlaceBatch(
    this.restaurants, {
    this.done = true,
    this.complete = true,
    this.error,
  });

  /// 지금까지 받은 식당 전체 (앞 묶음을 포함한다).
  final List<Restaurant> restaurants;

  /// 더 받을 것이 없는지. 다 받았거나, 정한 횟수를 다 썼거나, 이어 받다가 실패했을 때.
  final bool done;

  /// 반경 안을 모두 확인했는지. false면 다시 불러오면 더 채워진다.
  final bool complete;

  /// 앞 묶음은 받았지만 이어 받다가 실패한 이유. 이때도 받은 만큼은 보여준다.
  final Object? error;
}

/// 주변 식당을 가져오는 곳.
abstract interface class PlaceRepository {
  /// [radiusM] 안의 음식점을 받는 대로 내보낸다. 값마다 지금까지 받은 전체 목록이고,
  /// 마지막 값은 [PlaceBatch.done]이 true다. 거리 계산과 정렬은 부르는 쪽에서 한다.
  /// 첫 묶음을 받기 전에 실패하면 스트림이 오류로 끝난다.
  Stream<PlaceBatch> watchNearby({
    required double lat,
    required double lng,
    required int radiusM,
  });

  /// 식당 상세에 쓸 한 곳. 모르는 id면 null.
  Future<Restaurant?> findById(String id);
}

extension PlaceRepositoryFetchAll on PlaceRepository {
  /// 다 받을 때까지 기다린 뒤 전체 목록.
  Future<List<Restaurant>> fetchNearby({
    required double lat,
    required double lng,
    required int radiusM,
  }) async => (await watchNearby(
    lat: lat,
    lng: lng,
    radiusM: radiusM,
  ).last).restaurants;
}

/// 서버 `/places`를 부르는 구현 (PLAN.md 4장).
///
/// 서버는 카카오 호출 횟수 제한 때문에 식당이 아주 많은 동네에서는 일부만 주고
/// `complete: false`로 알린다. 다시 부르면 서버 캐시 다음부터 이어서 채우므로
/// [maxRounds]번까지 다시 부른다.
///
/// 첫 요청은 [firstBudget]으로 카카오 호출 수를 줄여 가까운 칸만(약 200곳) 빨리 받고,
/// 그 결과를 먼저 내보낸 뒤 나머지를 이어 받는다. budget을 모르는 예전 서버는
/// 무시하고 평소대로 주므로 그대로 동작한다.
class ApiPlaceRepository implements PlaceRepository {
  ApiPlaceRepository({
    required this._client,
    required this._mapper,
    this.maxRounds = 5,
    this.firstBudget = 15,
  });

  final ApiClient _client;
  final CuisineMapper _mapper;
  final int maxRounds;

  /// 첫 요청의 카카오 호출 수. null이면 서버 설정대로.
  final int? firstBudget;
  final _known = <String, Restaurant>{};

  /// 마지막 검색에서 반경 안을 모두 확인했는지.
  bool lastComplete = true;

  @override
  Stream<PlaceBatch> watchNearby({
    required double lat,
    required double lng,
    required int radiusM,
  }) async* {
    var restaurants = const <Restaurant>[];
    for (var round = 1; round <= maxRounds; round++) {
      final Map<String, dynamic> body;
      try {
        body = await _client.get(
          '/places',
          query: {
            'lat': coarseCoord(lat),
            'lng': coarseCoord(lng),
            // 줄인 좌표로 검색해도 반경 끝 식당이 빠지지 않게 넓게 받는다.
            // 정확한 반경 거르기는 nearbyPlacesProvider가 정확한 좌표로 한다.
            'radius': radiusM + coarseMarginM,
            if (round == 1 && firstBudget != null) 'budget': firstBudget,
          },
        );
      } on Object catch (error) {
        // 아직 아무것도 못 받았으면 화면에 오류를 보여야 한다.
        if (round == 1) rethrow;
        lastComplete = false;
        yield PlaceBatch(restaurants, complete: false, error: error);
        return;
      }
      final complete = body['complete'] == true;
      // 서버는 매번 캐시된 칸까지 합친 전체를 주므로 앞 결과를 바꿔 끼운다.
      restaurants = [
        for (final item in body['places'] as List<dynamic>? ?? const [])
          restaurantFromJson(item as Map<String, dynamic>, _mapper),
      ];
      _known
        ..clear()
        ..addEntries(restaurants.map((r) => MapEntry(r.id, r)));
      lastComplete = complete;
      final done = complete || round == maxRounds;
      yield PlaceBatch(restaurants, done: done, complete: complete);
      if (done) return;
    }
  }

  @override
  Future<Restaurant?> findById(String id) async => _known[id];
}

/// 서버가 준 식당 하나. 분류는 앱의 cuisine_mapping.json으로 정한다.
Restaurant restaurantFromJson(Map<String, dynamic> json, CuisineMapper mapper) {
  final category = json['category'] as String? ?? '';
  final classified = mapper.classify(category);
  final road = json['roadAddress'] as String? ?? '';
  final url = json['url'] as String? ?? '';
  return Restaurant(
    id: json['id'] as String,
    name: json['name'] as String,
    categoryRaw: category,
    cuisine: classified.cuisine,
    subCategory: classified.subCategory,
    tags: classified.tags,
    roadAddress: road.isNotEmpty ? road : json['address'] as String? ?? '',
    phone: json['phone'] as String? ?? '',
    lat: (json['lat'] as num).toDouble(),
    lng: (json['lng'] as num).toDouble(),
    kakaoUrl: url.isEmpty ? null : url,
  );
}

/// 예시 식당을 돌려주는 가짜 구현. 서버 주소 없이 실행하거나 테스트할 때 쓴다.
class FakePlaceRepository implements PlaceRepository {
  FakePlaceRepository({
    this.delay = const Duration(milliseconds: 600),
    this.firstBatch,
  });

  /// 불러오는 중 화면을 볼 수 있게 일부러 두는 지연.
  final Duration delay;

  /// 정하면 서버처럼 가까운 [firstBatch]곳을 먼저 내보내고, [delay] 뒤에 나머지를 더한다.
  final int? firstBatch;
  final _known = <String, Restaurant>{};

  @override
  Stream<PlaceBatch> watchNearby({
    required double lat,
    required double lng,
    required int radiusM,
  }) async* {
    await Future<void>.delayed(delay);
    final all = sampleRestaurantsAround(lat, lng);
    final first = firstBatch;
    if (first != null && first < all.length) {
      int distance(Restaurant r) =>
          distanceMeters(lat, lng, r.lat, r.lng).round();
      final near = [...all]..sort((a, b) => distance(a).compareTo(distance(b)));
      final head = near.take(first).toList();
      _remember(head);
      yield PlaceBatch(head, done: false, complete: false);
      await Future<void>.delayed(delay);
    }
    _remember(all);
    yield PlaceBatch(all);
  }

  void _remember(List<Restaurant> restaurants) => _known
    ..clear()
    ..addEntries(restaurants.map((r) => MapEntry(r.id, r)));

  @override
  Future<Restaurant?> findById(String id) async => _known[id];
}
