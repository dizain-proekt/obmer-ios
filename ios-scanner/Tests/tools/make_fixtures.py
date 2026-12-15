# Тестовые планы «как у застройщика» для автотестов «Обмера» (0.7.3).
# Рисуются кодом — все права наши, личных данных нет. Площади на плане = точные площади комнат
# по внутренним граням стен (как у застройщика), округлённые до 0,01 м².
# Запуск: python make_fixtures.py  → ../fixtures/plan_*.png и plan_*.json
#
# В планах есть то, на чём ошибалась «Палочка» в тестах Т6/Т7: толстые наружные стены и тонкие
# перегородки, двери у угла, окна двойной линией между кусками стены, сантехника и столешницы
# тонкими линиями у стен, ниша и выступы 60–100 мм, табличка с чужими цифрами внутри комнаты.
import json, math, os
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'fixtures')
FONT = 'C:/Windows/Fonts/arial.ttf' if os.name == 'nt' else '/System/Library/Fonts/Supplemental/Arial.ttf'

def poly_area(p):
    s = 0.0
    for i in range(len(p)):
        a, b = p[i], p[(i + 1) % len(p)]
        s += a[0] * b[1] - b[0] * a[1]
    return abs(s) / 2

def rect(x0, y0, x1, y1):
    return [(x0, y0), (x1, y0), (x1, y1), (x0, y1)]

def render(name, size_mm, rooms, doors, windows, fixtures, labels, extra_text, mm_per_px, ss=4, comma=False):
    """size_mm — (W, H) листа в мм; rooms — [(имя, тип, полигон мм, точка касания мм)];
    doors — [(x0,y0,x1,y1, (hx,hy), r, a0, a1)] проём в стене + дуга; windows — [(x0,y0,x1,y1)] проём со стеклом."""
    W, H = size_mm
    k = ss / mm_per_px                      # px на мм при отрисовке с запасом
    big = Image.new('L', (int(W * k), int(H * k)), 255)
    d = ImageDraw.Draw(big)
    P = lambda pts: [(x * k, y * k) for x, y in pts]
    # 1. вся квартира чёрная (стены), комнаты — белые
    d.rectangle([0, 0, big.width, big.height], fill=255)
    for poly in labels['shell']:
        d.polygon(P(poly), fill=0)
    for _, _, poly, _ in rooms:
        d.polygon(P(poly), fill=255)
    # 2. двери: белый проём + полотно и дуга тонкой линией
    lw = max(1, int(round(ss * 0.8)))
    for door in doors:
        x0, y0, x1, y1, hinge, r, a0, a1 = door[:8]
        leaf = door[8] if len(door) > 8 else a1     # 9-е значение — угол открытой створки
        d.rectangle([x0 * k, y0 * k, x1 * k, y1 * k], fill=255)
        hx, hy = hinge
        d.arc([(hx - r) * k, (hy - r) * k, (hx + r) * k, (hy + r) * k], a0, a1, fill=90, width=lw)
        t = math.radians(leaf)
        d.line([hx * k, hy * k, (hx + r * math.cos(t)) * k, (hy + r * math.sin(t)) * k], fill=90, width=lw)
    # 3. окна: проём в стене и две-три тонкие линии стекла
    for x0, y0, x1, y1 in windows:
        d.rectangle([x0 * k, y0 * k, x1 * k, y1 * k], fill=255)
        if x1 - x0 > y1 - y0:
            for f in (0.0, 0.45, 1.0):
                y = y0 + (y1 - y0) * f
                d.line([x0 * k, y * k, x1 * k, y * k], fill=60, width=lw)
        else:
            for f in (0.0, 0.45, 1.0):
                x = x0 + (x1 - x0) * f
                d.line([x * k, y0 * k, x * k, y1 * k], fill=60, width=lw)
    # 4. сантехника, столешницы — серые тонкие контуры
    for kind, a in fixtures:
        if kind == 'rect':
            d.rectangle([a[0] * k, a[1] * k, a[2] * k, a[3] * k], outline=110, width=lw)
        elif kind == 'rrect':
            d.rounded_rectangle([a[0] * k, a[1] * k, a[2] * k, a[3] * k], radius=a[4] * k, outline=110, width=lw)
        elif kind == 'ellipse':
            d.ellipse([a[0] * k, a[1] * k, a[2] * k, a[3] * k], outline=110, width=lw)
        elif kind == 'circle':
            x, y, r = a
            d.ellipse([(x - r) * k, (y - r) * k, (x + r) * k, (y + r) * k], outline=110, width=lw)
    # 5. площади в центре комнат
    font = ImageFont.truetype(FONT, int(260 * k))
    info = []
    for nm, typ, poly, seed in rooms:
        area = round(poly_area(poly) / 1e6, 2)
        txt = f'{area:.2f}'
        if comma:
            txt = txt.replace('.', ',')
        cx, cy = labels['at'].get(nm, seed)
        tw = d.textlength(txt, font=font)
        d.text((cx * k - tw / 2, cy * k - 150 * k), txt, fill=40, font=font)
        info.append({'name': nm, 'type': typ, 'planM2': area,
                     'seedPx': [round(seed[0] / mm_per_px, 1), round(seed[1] / mm_per_px, 1)],
                     'labelPx': [round(cx / mm_per_px, 1), round(cy / mm_per_px, 1)],
                     'polygonPx': [[round(x / mm_per_px, 2), round(y / mm_per_px, 2)] for x, y in poly]})
    # 6. табличка с чужими цифрами (как в тесте Т7: номер квартиры и общие площади внутри комнаты)
    small = ImageFont.truetype(FONT, int(190 * k))
    for (x, y), lines in extra_text:
        bw, bh = 1500, 240 * len(lines) + 60
        d.rectangle([x * k, y * k, (x + bw) * k, (y + bh) * k], outline=150, width=lw)
        for i, s in enumerate(lines):
            d.text(((x + 80) * k, (y + 40 + i * 240) * k), s, fill=60, font=small)
    img = big.resize((int(W / mm_per_px), int(H / mm_per_px)), Image.LANCZOS)
    img.save(os.path.join(OUT, name + '.png'), optimize=True)
    with open(os.path.join(OUT, name + '.json'), 'w', encoding='utf-8') as f:
        json.dump({'image': name + '.png', 'mmPerPx': mm_per_px, 'size': [img.width, img.height],
                   'rooms': info}, f, ensure_ascii=False, indent=1)
    print(name, img.size, [(r['name'], r['planM2']) for r in info])

def plan_one_room(name, mm_per_px):
    """Однушка в духе теста Т7: кухня-гостиная, спальня, санузел с нишей, прихожая, гардеробная."""
    T, t = 250, 100        # наружная стена и перегородка, мм
    X0, Y0 = 600, 600      # поле вокруг квартиры
    # внутренние грани комнат
    hall = rect(X0 + T + 2300 + t, Y0 + T, X0 + T + 2300 + t + 1700, Y0 + T + 3300)
    closet = rect(X0 + T, Y0 + T, X0 + T + 2300, Y0 + T + 900)
    bx0, by0 = X0 + T, Y0 + T + 900 + t
    bath = [(bx0 + 300, by0), (bx0 + 2300, by0), (bx0 + 2300, by0 + 2300), (bx0, by0 + 2300),
            (bx0, by0 + 900), (bx0 + 300 - 80, by0 + 900), (bx0 + 300 - 80, by0 + 300), (bx0 + 300, by0 + 300)]
    ky0 = Y0 + T + 3300 + t
    kx1 = X0 + T + 2300 + t + 1700
    kitchen = [(X0 + T, ky0), (kx1, ky0), (kx1, ky0 + 2500), (X0 + T + 2300 + t - 90, ky0 + 2500),
               (X0 + T + 2300 + t - 90, ky0 + 5600), (X0 + T, ky0 + 5600)]
    # спальня с выступом колонны 100 мм у наружной стены
    sx0, sy0 = X0 + T + 2300 + t - 90 + t, ky0 + 2500 + t
    sx1, sy1 = sx0 + 3100, ky0 + 5600
    bedroom = [(sx0, sy0), (sx1, sy0), (sx1, sy1 - 1400), (sx1 - 100, sy1 - 1400), (sx1 - 100, sy1 - 900),
               (sx1, sy1 - 900), (sx1, sy1), (sx0, sy1)]
    shell = [[(X0, Y0), (kx1 + T, Y0), (kx1 + T, ky0 + 2500 - 0), (sx1 + T, ky0 + 2500), (sx1 + T, sy1 + T),
              (X0, sy1 + T)]]
    rooms = [('Кухня-гостиная', 'kitchenLiving', kitchen, (X0 + T + 1200, ky0 + 3800)),
             ('Спальня', 'bedroom', bedroom, (sx0 + 900, sy0 + 2300)),
             ('Санузел', 'combinedBath', bath, (bx0 + 1300, by0 + 1150)),
             ('Прихожая', 'hallway', hall, (hall[0][0] + 850, hall[0][1] + 2400)),
             ('Гардеробная', 'wardrobe', closet, (X0 + T + 500, Y0 + T + 450))]
    hx = hall[0][0]
    doors = [
        # санузел → прихожая (в перегородке), дуга в прихожую
        (hx - t, by0 + 1200, hx, by0 + 1950, (hx, by0 + 1200), 750, 0, 90),
        # гардеробная → прихожая
        (hx - t, Y0 + T + 50, hx, Y0 + T + 850, (hx, Y0 + T + 50), 800, 0, 90),
        # прихожая → кухня (широкий проём без двери 1000 мм)
        (hx + 300, ky0 - t, hx + 1300, ky0, (hx + 300, ky0), 1, 0, 1),
        # кухня → спальня, дверь у самого угла
        (sx0 - t, sy0, sx0, sy0 + 800, (sx0, sy0), 800, 0, 90),
        # входная дверь
        (kx1, Y0 + T + 400, kx1 + T, Y0 + T + 1300, (kx1 + T, Y0 + T + 400), 900, 0, 90),
    ]
    windows = [(X0 + T + 600, ky0 + 5600, X0 + T + 2100, ky0 + 5600 + T),
               (sx0 + 700, sy1, sx0 + 2400, sy1 + T)]
    kx = X0 + T
    fixtures = [
        ('rect', (kx, ky0 + 300, kx + 600, ky0 + 2700)),          # столешница вдоль стены
        ('circle', (kx + 300, ky0 + 800, 90)), ('circle', (kx + 300, ky0 + 1100, 90)),
        ('rect', (kx + 600, ky0, kx + 2000, ky0 + 600)),
        ('rrect', (bx0 + 600, by0 + 1600, bx0 + 2300, by0 + 2300, 120)),   # ванна
        ('rrect', (bx0 + 700, by0 + 1680, bx0 + 2200, by0 + 2220, 200)),
        ('ellipse', (bx0 + 500, by0 + 60, bx0 + 900, by0 + 650)),          # унитаз
        ('rect', (bx0 + 1700, by0, bx0 + 2300, by0 + 500)),                # раковина
    ]
    labels = {'shell': shell, 'at': {'Кухня-гостиная': (X0 + T + 1600, ky0 + 1600),
                                     'Спальня': (sx0 + 1550, sy0 + 2700),
                                     'Гардеробная': (X0 + T + 1150, Y0 + T + 450)}}
    extra = [((sx0 + 800, sy0 + 700), ['1   10.29', '299 41.36'])]
    render(name, (sx1 + T + 600, sy1 + T + 600), rooms, doors, windows, fixtures, labels, extra, mm_per_px)

def plan_two_room(name, mm_per_px, comma=True):
    """Двушка: две спальни, коридор, кухня, ванная (ванна от стены до стены), туалет, кладовая;
    ниши 60–80 мм, двери у углов, окна в наружных стенах."""
    T, t = 300, 120
    X0, Y0 = 500, 500
    W1, W2, Wc, H1, Hk = 3400, 3000, 1500, 4200, 3300
    L = X0 + T                                   # левая внутренняя грань
    r2x = L + W1 + t
    Rin = r2x + W2                               # правая внутренняя грань
    r1 = rect(L, Y0 + T, L + W1, Y0 + T + H1)
    # вторая спальня — ниша 60 мм под шкаф в левой стене
    r2 = [(r2x, Y0 + T), (Rin, Y0 + T), (Rin, Y0 + T + H1), (r2x, Y0 + T + H1),
          (r2x, Y0 + T + 2600), (r2x - 60, Y0 + T + 2600), (r2x - 60, Y0 + T + 1000), (r2x, Y0 + T + 1000)]
    cy = Y0 + T + H1 + t
    corr = rect(L, cy, Rin, cy + Wc)
    ky = cy + Wc + t
    kit = rect(L, ky, L + 3800, ky + Hk)
    bx = L + 3800 + t
    # ванная с нишей 80 мм в левой стене (1,3 м — длиннее двери, иначе её закрыло бы как проём)
    bath = [(bx, ky), (bx + 1600, ky), (bx + 1600, ky + 2000), (bx - 80, ky + 2000), (bx - 80, ky + 700), (bx, ky + 700)]
    wx = bx + 1600 + t
    wc = rect(wx, ky, Rin, ky + 2000)
    sy = ky + 2000 + t
    store = rect(bx, sy, Rin, ky + Hk)
    rooms = [('Спальня', 'bedroom', r1, (L + 900, Y0 + T + 2200)),
             ('Спальня 2', 'bedroom', r2, (r2x + 800, Y0 + T + 2200)),
             ('Коридор', 'corridor', corr, (L + 1500, cy + 750)),
             ('Кухня', 'kitchen', kit, (L + 900, ky + 1600)),
             ('Ванная', 'bathroom', bath, (bx + 800, ky + 700)),
             ('Туалет', 'toilet', wc, (wx + 300, ky + 1700)),
             ('Кладовая', 'storage', store, (bx + 500, sy + 600))]
    R, B = Rin + T, ky + Hk + T
    shell = [rect(X0, Y0, R, B)]
    doors = [(L + W1 - 900, cy - t, L + W1 - 100, cy, (L + W1 - 100, cy), 800, 180, 270),
             (r2x + 100, cy - t, r2x + 900, cy, (r2x + 100, cy), 800, 270, 360),
             (L + 300, ky - t, L + 1200, ky, (L + 300, ky), 900, 0, 90),
             (bx + 200, ky - t, bx + 900, ky, (bx + 900, ky), 700, 90, 180),
             (wx + 100, ky - t, wx + 700, ky, (wx + 100, ky), 600, 0, 90),
             (bx - t, sy + 200, bx, sy + 900, (bx - t, sy + 200), 700, 90, 180),
             (R - T, cy + 300, R, cy + 1260, (R - T, cy + 1260), 960, 180, 270)]
    windows = [(L + 900, Y0, L + 2500, Y0 + T), (r2x + 700, Y0, r2x + 2300, Y0 + T),
               (X0, ky + 900, X0 + T, ky + 2400)]
    fixtures = [('rect', (L, ky + Hk - 600, L + 3000, ky + Hk)),          # столешница
                ('circle', (L + 2400, ky + Hk - 300, 110)),
                ('rrect', (bx - 80, ky + 1300, bx + 1600, ky + 2000, 120)),  # ванна в нише, от стены до стены
                ('rrect', (bx, ky + 1380, bx + 1520, ky + 1920, 200)),
                ('rect', (bx + 1100, ky, bx + 1600, ky + 450)),            # раковина
                ('ellipse', (wx + 230, ky + 1250, wx + 650, ky + 1950))]   # унитаз
    labels = {'shell': shell, 'at': {'Туалет': (wx + 440, ky + 900), 'Ванная': (bx + 800, ky + 900),
                                     'Кладовая': (bx + 1500, sy + 600)}}
    render(name, (R + 500, B + 500), rooms, doors, windows, fixtures, labels, [], mm_per_px, comma=comma)

def plan_hall_doors(name, mm_per_px):
    """Прихожая с тремя открытыми дверями (створка поперёк стены, дуга до проёма — как у застройщиков,
    тест Т7): дуги и створки не должны выглядеть сантехникой. Рядом санузел с ванной, унитазом
    и раковиной и кладовая без рисунка."""
    T, t = 250, 100
    X0, Y0 = 500, 500
    L = X0 + T
    bath = rect(L, Y0 + T, L + 2000, Y0 + T + 2200)
    closet = rect(L, Y0 + T + 2200 + t, L + 2000, Y0 + T + 2200 + t + 1300)
    hx = L + 2000 + t
    hall = rect(hx, Y0 + T, hx + 1800, Y0 + T + 3600)
    R, B = hx + 1800 + T, Y0 + T + 3600 + T
    shell = [rect(X0, Y0, R, B)]
    rooms = [('Санузел', 'combinedBath', bath, (L + 1000, Y0 + T + 1000)),
             ('Кладовая', 'storage', closet, (L + 1000, Y0 + T + 2200 + t + 650)),
             ('Прихожая', 'hallway', hall, (hx + 800, Y0 + T + 1900))]
    by = Y0 + T
    doors = [
        # санузел → прихожая: проём 750, створка открыта в прихожую поперёк стены, дуга до проёма
        (hx - t, by + 600, hx, by + 1350, (hx, by + 600), 750, 0, 90, 0),
        # кладовая → прихожая
        (hx - t, by + 2200 + t + 200, hx, by + 2200 + t + 900, (hx, by + 2200 + t + 900), 700, 270, 360, 0),
        # входная: в правой наружной стене, открывается внутрь прихожей
        (R - T, by + 2400, R, by + 3300, (R - T, by + 2400), 900, 90, 180, 180),
    ]
    fixtures = [('rrect', (L, by + 1500, L + 1700, by + 2200, 120)),        # ванна
                ('rrect', (L + 80, by + 1580, L + 1620, by + 2120, 200)),
                ('ellipse', (L + 200, by + 60, L + 600, by + 650)),           # унитаз
                ('rect', (L + 250, by, L + 550, by + 150)),
                ('rect', (L + 1400, by, L + 2000, by + 450))]               # раковина
    labels = {'shell': shell, 'at': {}}
    render(name, (R + 500, B + 500), rooms, doors, [], fixtures, labels, [], mm_per_px)

if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    plan_one_room('plan_1k_screenshot', 20.0)   # мелкий скриншот: 1 px = 2 см (как в тесте Т7)
    plan_one_room('plan_1k_pdf', 7.0)           # из PDF: 1 px = 7 мм
    plan_two_room('plan_2k_screenshot', 16.0)
    plan_hall_doors('plan_hall_doors', 20.0)    # как скриншот Т7: 1 px = 2 см
