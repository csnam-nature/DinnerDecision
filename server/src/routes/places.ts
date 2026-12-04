import { intVar, type Env } from '../env';
import { ApiError, json, koreanCoordinate } from '../http';
import { D1CellStore } from '../lib/cellStore';
import { KakaoClient, type FetchLike } from '../lib/kakao';
import { searchNearby } from '../lib/placeSearch';

export const MIN_RADIUS_M = 100;
/**
 * 설정 화면에서 고를 수 있는 가장 넓은 반경(2km) + 여유 100m.
 * 앱은 위경도를 약 100m 단위로 줄여 보내므로, 반경 끝 식당이 빠지지 않게 조금 넓게 요청한다.
 */
export const MAX_RADIUS_M = 2100;
export const DEFAULT_CALL_BUDGET = 40;
/** budget 쿼리로 줄일 수 있는 가장 작은 값. 칸 하나(45곳 = 3페이지)는 채울 수 있어야 한다. */
export const MIN_CALL_BUDGET = 3;

/**
 * GET /places?lat=37.5446&lng=127.0559&radius=1000[&budget=15]
 * → { places: [...], complete, truncated, attribution }
 *
 * budget(선택): 이번 요청의 카카오 호출 수를 서버 설정보다 줄인다. 앱은 첫 화면을 빨리 띄우려고
 * 첫 요청만 작게 보내고(가까운 칸 몇 개 ≈ 200곳), 나머지는 다시 불러 이어서 채운다.
 * 늘리는 데는 쓸 수 없다.
 */
export async function handlePlaces(url: URL, env: Env, nowMs: number, fetchFn?: FetchLike): Promise<Response> {
  const { lat, lng } = koreanCoordinate(url);
  const radiusM = Math.round(Number(url.searchParams.get('radius') ?? MAX_RADIUS_M));
  if (!Number.isFinite(radiusM) || radiusM < MIN_RADIUS_M || radiusM > MAX_RADIUS_M) {
    throw new ApiError(400, 'BAD_REQUEST', `radius는 ${MIN_RADIUS_M}~${MAX_RADIUS_M} 사이여야 합니다`);
  }
  const serverBudget = Math.min(intVar(env.KAKAO_CALL_BUDGET, DEFAULT_CALL_BUDGET), 45);
  const requested = url.searchParams.get('budget');
  let budget = serverBudget;
  if (requested !== null) {
    const n = Number(requested);
    if (!Number.isInteger(n) || n < MIN_CALL_BUDGET) {
      throw new ApiError(400, 'BAD_REQUEST', `budget은 ${MIN_CALL_BUDGET} 이상의 정수여야 합니다`);
    }
    budget = Math.min(n, serverBudget);
  }
  const result = await searchNearby(new KakaoClient(env.KAKAO_REST_KEY, fetchFn), new D1CellStore(env.DB), {
    lat,
    lng,
    radiusM,
    budget,
    nowMs,
  });
  console.log(
    JSON.stringify({
      route: 'places',
      budget,
      count: result.places.length,
      complete: result.complete,
      kakaoCalls: result.kakaoCalls,
      cachedCells: result.cachedCells,
    }),
  );
  return json({
    places: result.places,
    complete: result.complete,
    truncated: result.truncated,
    attribution: '장소 정보: 카카오',
  });
}
