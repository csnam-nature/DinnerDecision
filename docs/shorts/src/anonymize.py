"""쇼츠용 스크린샷에서 실제 식당 이름·주소를 가짜로 바꿉니다.

원본 docs/screenshot/*.jpg는 그대로 두고, 고친 그림을 src/shots/에 저장합니다.
앱과 같은 글꼴(Pretendard)로, 원래 글자의 크기·색·위치에 맞춰 다시 씁니다.

    python3 anonymize.py
"""
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
SRC = ROOT / "docs" / "screenshot"
FONTS = ROOT / "app" / "assets" / "fonts"
OUT = HERE / "shots"

WEIGHT = {"regular": "Pretendard-Regular.otf", "semibold": "Pretendard-SemiBold.otf", "bold": "Pretendard-Bold.otf"}


def ink_bbox(img, box, thresh=170):
    """box 안에서 글자(어두운 픽셀)가 차지한 범위와 가장 어두운 색."""
    x0, y0, x1, y1 = box
    px = img.load()
    xs, ys, darkest = [], [], (255, 255, 255)
    for y in range(y0, y1):
        for x in range(x0, x1):
            r, g, b = px[x, y][:3]
            if (r + g + b) / 3 < thresh and not (r - b > 60):  # 주황(버튼)은 빼기
                xs.append(x); ys.append(y)
                if r + g + b < sum(darkest):
                    darkest = (r, g, b)
    if not xs:
        raise ValueError(f"글자를 찾지 못함: {box}")
    return (min(xs), min(ys), max(xs) + 1, max(ys) + 1), darkest


def fit_font(text, weight, width):
    """원래 글자 폭에 맞는 글꼴 크기."""
    best = None
    for size in range(20, 80):
        f = ImageFont.truetype(str(FONTS / WEIGHT[weight]), size)
        w = f.getbbox(text)[2] - f.getbbox(text)[0]
        if best is None or abs(w - width) < abs(best[1] - width):
            best = (f, w)
    return best[0]


def replace(img, box, old, new, weight, bg=None, keep_orange=False, measure_with=None):
    """box 안의 old 글자를 지우고 같은 자리에 new를 씁니다.

    measure_with: old 글자 일부만 보일 때(버튼에 가려짐) 크기를 잴 다른 글자의 (box, text).
    """
    (bx0, by0, bx1, by1), color = ink_bbox(img, box)
    if measure_with:
        (mx0, my0, mx1, my1), color = ink_bbox(img, measure_with[0])  # 색도 가려지지 않은 글자에서
        font = fit_font(measure_with[1], weight, mx1 - mx0)
    else:
        font = fit_font(old, weight, bx1 - bx0)
    ob = font.getbbox(old)
    origin = (bx0 - ob[0], by0 - ob[1])
    d = ImageDraw.Draw(img)
    if bg is None:
        bg = img.getpixel((box[0] - 6, box[1] + 2))[:3]
    if keep_orange:
        # 버튼(주황)과 그림자는 남기고 글자 픽셀만 바탕색으로
        px = img.load()
        # 버튼 윗변(주황이 처음 나오는 줄)에서 그림자 몇 줄 위까지는 모두 바탕색으로
        fab_top = min((y for y in range(by0, by1 + 40) for x in range(bx0, bx1)
                       if px[x, y][0] - px[x, y][2] > 60), default=by1 + 40)
        for y in range(by0 - 3, by1 + 3):
            for x in range(bx0 - 3, bx1 + 3):
                r, g, b = px[x, y][:3]
                if r - b > 60:
                    continue
                if y < fab_top - 12 or (r + g + b) / 3 < 235:
                    px[x, y] = bg
    else:
        d.rectangle((bx0 - 4, by0 - 4, bx1 + 4, by1 + 4), fill=bg)
    if new:
        if keep_orange:
            # 버튼 위로는 쓰지 않도록, 따로 그려서 버튼이 아닌 곳에만 붙이기
            layer = Image.new("RGBA", img.size, (0, 0, 0, 0))
            ImageDraw.Draw(layer).text(origin, new, font=font, fill=color + (255,))
            px, lp = img.load(), layer.load()
            for y in range(by0 - 10, by1 + 30):
                for x in range(max(0, bx0 - 10), min(img.width, bx0 + 700)):
                    a = lp[x, y][3]
                    if not a:
                        continue
                    r, g, b = px[x, y][:3]
                    if r - b > 60:
                        continue  # 버튼 위에는 쓰지 않음
                    k = a / 255
                    px[x, y] = tuple(round(c * k + o * (1 - k)) for c, o in zip(color, (r, g, b)))
        else:
            d.text(origin, new, font=font, fill=color)


def nearby():
    img = Image.open(SRC / "Screenshot_20261204_155301.jpg").convert("RGB")
    rows = [  # (이름 칸 y, 주소 칸 y, 원래 이름, 가짜 이름, 가짜 주소)
        (680, 815, "대신IT타워 구내식당", "행복빌딩 구내식당", "서울 행복구 맛나로 12"),
        (960, 1095, "448돈까스", "바삭돈까스", "서울 행복구 맛나로 24"),
        (1240, 1375, "본가찌개마을 2호점", "엄마손 찌개마을", "서울 행복구 맛나로 31"),
        (1515, 1655, "우리집식당", "든든한 밥집", "서울 행복구 맛나로 38"),
    ]
    for ny, ay, old, new, addr in rows:
        replace(img, (200, ny, 900, ny + 70), old, new, "bold")
        old_addr = "서울 금천구 가산디지털1로 205-28" if ny == 680 else "서울 금천구 가산디지털1로 219"
        replace(img, (200, ay, 900, ay + 60), old_addr, addr, "regular")
    # 다섯째 줄 이름은 「오늘의 추천 받기」 버튼에 아래가 가려 있음 → 버튼은 남기고 글자만 바꿈
    replace(img, (200, 1795, 900, 1862), "벽산다온푸드", "맛나분식", "bold", bg=(255, 255, 255),
            keep_orange=True, measure_with=((200, 1515, 900, 1585), "우리집식당"))
    return img


def recommend():
    img = Image.open(SRC / "Screenshot_20261204_155333.jpg").convert("RGB")
    # 「최근 저녁」 줄의 「우리 / 집식당」 → 「든든한 / 밥집」
    replace(img, (880, 540, 1000, 590), "우리", "든든한", "regular")
    replace(img, (90, 600, 260, 655), "집식당", "밥집", "regular")
    return img


if __name__ == "__main__":
    OUT.mkdir(exist_ok=True)
    nearby().save(OUT / "nearby.jpg", quality=95)
    recommend().save(OUT / "recommend.jpg", quality=95)
    print("→", OUT)
