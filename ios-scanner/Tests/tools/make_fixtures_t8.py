# -*- coding: utf-8 -*-
# Перерисовка двух планов, на которых «Обмер» ошибся в тесте Т8 (0.7.4): студия с двумя цифрами
# в одном помещении и однушка со скриншота документа. Рисуются кодом: геометрия, мебель, дуги,
# вентшахта, табличка и окружение — как на настоящих планах, но без адреса и текста документа.
# Запуск: python make_fixtures_t8.py → ../fixtures/t8_*.png и t8_*.json
#
# Единица сцены — «пиксель исходной картинки»; рисуем с запасом SS и уменьшаем, как это делает
# экран/мессенджер (полутона на краях). Площадь полигона каждой комнаты = цифре на плане (≤ 0,3 %):
# одна сторона комнаты подгоняется функцией fit().
import io, json, math, os, random
from PIL import Image, ImageDraw, ImageFont

HERE = os.path.dirname(os.path.abspath(__file__))
OUT = os.path.join(HERE, '..', 'fixtures')
WF = 'C:/Windows/Fonts/'
SS = 4

def area(p):
    return abs(sum(p[i][0] * p[(i + 1) % len(p)][1] - p[(i + 1) % len(p)][0] * p[i][1] for i in range(len(p)))) / 2

class Scene:
    def __init__(self, w, h):
        self.w, self.h = w, h
        self.im = Image.new('RGB', (w * SS, h * SS), 'white')
        self.d = ImageDraw.Draw(self.im)

    def box(self, x0, y0, x1, y1, c=(0, 0, 0)):
        if x1 > x0 and y1 > y0:
            self.d.rectangle([x0 * SS, y0 * SS, x1 * SS - 1, y1 * SS - 1], fill=c)

    def line(self, pts, w=1.0, c=(0, 0, 0)):
        self.d.line([(x * SS, y * SS) for x, y in pts], fill=c, width=max(1, round(w * SS)))

    def frame(self, x0, y0, x1, y1, w=1.0, c=(0, 0, 0), r=0):
        if r:
            self.d.rounded_rectangle([x0 * SS, y0 * SS, x1 * SS, y1 * SS], r * SS, outline=c, width=max(1, round(w * SS)))
        else:
            self.line([(x0, y0), (x1, y0), (x1, y1), (x0, y1), (x0, y0)], w, c)

    def ell(self, x0, y0, x1, y1, w=1.0, c=(0, 0, 0)):
        self.d.ellipse([x0 * SS, y0 * SS, x1 * SS, y1 * SS], outline=c, width=max(1, round(w * SS)))

    def arc(self, cx, cy, r, a0, a1, w=1.0, c=(0, 0, 0)):
        self.d.arc([(cx - r) * SS, (cy - r) * SS, (cx + r) * SS, (cy + r) * SS], a0, a1, fill=c, width=max(1, round(w * SS)))

    def text(self, x, y, s, size, font='Montserrat-Medium.ttf', c=(30, 30, 30)):
        """Надпись с центром в (x, y); size — кегль в px сцены. Возвращает рамку."""
        f = ImageFont.truetype(WF + font, int(size * SS))
        b = self.d.textbbox((0, 0), s, font=f)
        tx, ty = x * SS - (b[0] + b[2]) / 2, y * SS - (b[1] + b[3]) / 2
        self.d.text((tx, ty), s, font=f, fill=c)
        return [round((tx + b[0]) / SS, 1), round((ty + b[1]) / SS, 1), round((tx + b[2]) / SS, 1), round((ty + b[3]) / SS, 1)]

    def done(self):
        return self.im.resize((self.w, self.h), Image.LANCZOS)

# ---------------------------------------------------------------- студия (Т8-Б)

def studio():
    k = 9.15                                   # мм в пикселе
    s = Scene(721, 1280)
    L, R, KB = 278.0, 678.0, 405.0             # левая и правая внутренние грани, низ шахты (верх кухни)
    P, HT = 519.0, 173.0                       # правая грань перегородки санузла; верх прихожей
    px = lambda m2: m2 * 1e6 / k / k
    B = KB + (px(19.29) - (R - P) * (KB - HT)) / (R - L)          # низ комнаты — под 19,29
    room = [(P, HT), (R, HT), (R, B), (L, B), (L, KB), (P, KB)]
    ZY = KB + px(5.06) / (P - L)                                    # зона кухни — под 5,06
    # санузел с нишей душа
    bt, bb, bl, br = 158.0, 322.0, 278.0, 508.0
    nl, nr = 307.0, 441.0
    nt = bt - (px(4.49) - (br - bl) * (bb - bt)) / (nr - nl)
    bath = [(bl, bt), (nl, bt), (nl, nt), (nr, nt), (nr, bt), (br, bt), (br, bb), (bl, bb)]
    # лоджия: верх — низ стены между комнатой и лоджией
    lt = B + 40
    ll, lr, ls, ly = 290.0, 665.0, 357.0, lt + 53
    lb = lt + (px(3.42) - (ls - ll) * 53) / (lr - ls)
    log = [(ll, lt), (lr, lt), (lr, lb), (ls, lb), (ls, ly), (ll, ly)]
    K = (0, 0, 0)
    # --- стены
    s.box(249, 145, L, B)                               # левая
    s.box(249, 145, P, bt); s.box(292, nt - 13, 454, bt); s.box(br, 145, P, KB)
    s.box(nl, nt, nr, bt, 'white')
    s.box(L, bb, P, 345); s.box(L, 392, P, KB)          # шахта сверху и снизу
    s.box(P, 145, 553, HT); s.box(661, 145, 706, HT); s.box(R, 145, 706, B)
    s.box(238, B, 369, lt); s.box(528, B, 717, lt)      # стена к лоджии, проём 369…528
    s.box(238, lt, ll, 985); s.box(169, ly, ls, lb); s.box(169, lb, 396, 1094)
    s.box(lr, lt, 717, 1094); s.box(558, lb, 717, 1094)
    s.box(212, 1028, 315, 1094, 'white')                # малая шахта
    s.line([(212, 1092), (315, 1092)], 1); s.ell(300, 1029, 314, 1043, 1.5)
    for cx in (233, 264, 295, 662, 692):                # декоративные дуги под фасадом
        s.arc(cx, 1112, 14, 180, 360, 5, (90, 90, 90))
    s.box(372, 1094, 390, 1100, (70, 70, 70)); s.box(564, 1094, 582, 1100, (70, 70, 70))
    # --- двери: вход наружу (вверх), санузел внутрь, двойная на лоджию
    s.box(553, 145, 661, HT, 'white')
    s.frame(548, 146, 553, 154, 1); s.box(651, 46, 656, 147, 'white'); s.frame(651, 46, 656, 147, 1.2)
    s.arc(653, 147, 100, 180, 270, 1.2); s.frame(655, 146, 661, 154, 1)
    s.box(br, 188, P, 270, 'white')
    s.frame(br + 4, 183, P - 2, 188, 1); s.frame(br + 4, 264, P - 2, 270, 1)
    s.frame(430, 188, br + 4, 192, 1.2); s.arc(br + 4, 190, 78, 90, 180, 1.2)
    s.frame(366, B + 12, 374, B + 18, 1.2); s.frame(520, B + 12, 528, B + 18, 1.2)
    ya = B + 12
    s.line([(370, ya), (370, ya - 78)], 1.2); s.line([(525, ya), (525, ya - 78)], 1.2)
    s.arc(370, ya, 78, 270, 360, 1.2); s.arc(525, ya, 78, 180, 270, 1.2)
    # --- окно лоджии
    s.box(396, lb, 558, 1094, 'white')
    for y in (lb + 1, 1070, 1080, 1092):
        s.line([(396, y), (558, y)], 1.2)
    s.box(398, 1073, 556, 1077, (20, 20, 20)); s.box(472, 1069, 480, 1081)
    # --- шахта с коробами
    s.ell(282, 348, 295, 361, 1.5)
    for a in ((310, 348, 322, 361), (304, 365, 321, 388), (331, 348, 387, 388), (392, 348, 448, 388),
              (458, 348, 470, 361), (458, 365, 475, 388), (480, 365, 503, 388)):
        s.frame(*a, 1.5)
    # --- мебель и сантехника
    s.frame(nl + 3, nt + 4, nr - 2, bt - 18, 1.2); s.frame(nl + 6, nt + 7, nr - 5, bt - 22, 1.2, r=10)
    s.ell(nl + 15, nt + 15, nl + 25, nt + 25, 1.5); s.line([(nl + 20, nt + 30), (nl + 20, bt - 38)], 1)
    s.line([(nl + 36, nt + 20), (nr - 18, nt + 20)], 1); s.line([(nl + 30, nt + 31), (nr - 32, nt + 68)], 1)
    s.frame(290, 197, 306, 248, 1.2); s.frame(306, 197, 373, 248, 1.2, r=18); s.frame(316, 204, 367, 242, 1.2, r=14)
    s.frame(406, 280, 456, 318, 1.2); s.frame(411, 283, 451, 307, 1.5, r=7); s.line([(431, 298), (431, 312)], 1.5)
    s.line([(L, KB + 68), (P, KB + 68)], 1); s.line([(P, KB), (P, ZY)], 1); s.line([(L, ZY), (P, ZY)], 1)
    s.frame(281, KB + 2, 347, KB + 67, 1.5); s.frame(286, KB + 14, 341, KB + 62, 1.2, r=5); s.ell(310, KB + 22, 316, KB + 28, 1)
    s.frame(390, KB + 2, 434, KB + 67, 1.2); s.ell(400, KB + 8, 423, KB + 31, 1.5); s.ell(403, KB + 44, 420, KB + 61, 1.5)
    s.frame(320, 590, 413, 699, 1)                        # стол
    for a in ((336, 551, 398, 590), (336, 699, 398, 739), (283, 616, 320, 679), (413, 616, 452, 679)):
        s.frame(*a, 1.5, r=10); s.frame(a[0] + 5, a[1] + 5, a[2] - 5, a[3] - 5, 1, r=8)
    s.frame(284, 622, 291, 788, 1.5); s.ell(278, 678, 318, 732, 1)
    s.line([(291, 705), (319, 655)], 1); s.line([(291, 705), (319, 752)], 1)
    s.frame(569, 588, 677, 823, 1.2, r=6); s.line([(596, 589), (596, 607), (648, 607), (648, 803), (596, 803), (596, 822)], 1)
    s.line([(569, 709), (677, 709)], 1)
    # --- знак эвакуации на лоджии
    s.frame(532, lt + 2, 664, lt + 67, 1.2); s.frame(566, lt + 3, 631, lt + 66, 4)
    s.frame(572, lt + 9, 625, lt + 60, 1); s.ell(588, lt + 11, 597, lt + 20, 2)
    s.line([(590, lt + 22), (598, lt + 38), (586, lt + 55)], 5); s.line([(598, lt + 38), (618, lt + 46)], 4)
    s.line([(582, lt + 30), (592, lt + 24), (610, lt + 32)], 3)
    # --- цифры и табличка
    F = 31
    at = {'14.23': (480, 797), '5.06': (444, 505), '4.49': (374, 170), '3.42': (442, lt + 40)}
    boxes = {v: s.text(x, y, v.replace('.', ','), F) for v, (x, y) in at.items()}
    for a in ((4, 155, 86, 311), (86, 155, 221, 207), (86, 207, 221, 259), (86, 259, 221, 311)):
        s.frame(*a, 1.2)
    s.text(44, 233, 'С', 80, 'GOTHICB.TTF', (0, 0, 0))
    tab = {v: s.text(153, y, v.replace('.', ','), F) for v, y in (('14.23', 181), ('23.78', 233), ('27.20', 285))}
    s.text(460, 1250, 'Вид на парк', 38)
    rooms = [dict(name='Кухня-гостиная', type='kitchenLiving', digits=[14.23, 5.06], planM2=19.29, poly=room, seed=(600, 500)),
             dict(name='Санузел', type='combinedBath', digits=[4.49], planM2=4.49, poly=bath, seed=(400, 265)),
             dict(name='Лоджия', type='loggia', digits=[3.42], planM2=3.42, poly=log, seed=(500, lt + 85))]
    # ширина двери — проём в стене (здесь 108 px, створка 100); у прихожей квартиры ниже толстый короб — там по створке
    doors = [dict(kind='door', rooms=['Кухня-гостиная', ''], mm=108 * k, box=(553, 145, 661, HT), swing=(600, 120), hinge=(653, 147)),
             dict(kind='door', rooms=['Кухня-гостиная', 'Санузел'], mm=82 * k, box=(br, 188, P, 270), swing=(480, 220), hinge=(512, 190)),
             dict(kind='double', rooms=['Кухня-гостиная', 'Лоджия'], mm=159 * k, box=(369, B, 528, lt), swing=(448, B - 30), hinge=None),
             dict(kind='window', rooms=['Лоджия', ''], mm=162 * k, box=(396, lb, 558, 1094), swing=None, hinge=None)]
    meta = dict(mmPerPx=k, rooms=rooms, doors=doors, labels=boxes, table=tab, total=23.78, totalSummer=27.20, summer=1.0,
                zone=dict(value=5.06, box=(L, KB, P, ZY)))
    return s.done(), meta

# ---------------------------------------------------------------- однушка на скриншоте документа (Т7, Т8-А)

def flat():
    k = 20.66
    s = Scene(1280, 720)
    px = lambda m2: m2 * 1e6 / k / k
    G = (150, 150, 150); LG = (120, 120, 120)
    # --- окружение: лента редактора, линейка, рамка листа, жёлтые полосы
    s.box(0, 0, 1280, 80, (250, 250, 250)); s.box(0, 80, 268, 720, (238, 240, 243)); s.box(1145, 80, 1280, 720, (238, 240, 243))
    for i in range(14):
        s.text(478 + i * 63, 6, 'АаБбВв', 13, 'times.ttf', (90, 90, 90)); s.text(478 + i * 63, 27, 'Стиль %d' % (i + 1), 10, 'segoeui.ttf', (120, 120, 120))
    for x, t in ((65, 'Ж'), (83, 'К'), (103, 'Ч'), (162, 'х'), (238, 'А')):
        s.text(x, 26, t, 13, 'timesbd.ttf', (70, 70, 70))
    s.text(154, 52, 'Шрифт', 10, 'segoeui.ttf', (120, 120, 120)); s.text(348, 52, 'Абзац', 10, 'segoeui.ttf', (120, 120, 120))
    for i in range(17):
        s.text(54 + i * 41.8, 69, str(i + 1), 9, 'segoeui.ttf', (110, 110, 110))
    s.line([(268, 80), (268, 720)], 1, (200, 200, 200)); s.line([(1145, 80), (1145, 720)], 1, (200, 200, 200))
    s.line([(304.5, 80), (304.5, 720)], 2); s.line([(309.5, 80), (309.5, 720)], 1)
    s.line([(1110, 80), (1110, 720)], 2); s.line([(1105, 80), (1105, 720)], 1)
    Y = (255, 253, 205)
    s.box(573, 91, 916, 108, Y); s.box(738, 108, 747, 128, Y); s.box(881, 128, 889, 700, Y); s.box(393, 700, 402, 720, Y); s.box(402, 716, 505, 720, Y)
    s.text(738, 100, 'ПЛАН КВАРТИРЫ', 14, 'timesbd.ttf', (0, 0, 0))
    # --- комнаты
    TL, TT = 632.0, 136.4
    wr = 723.6                                              # пунктир — по правой грани перегородки
    wb = TT + (px(2.16) + (wr - 719.6) * (157.4 - TT)) / (wr - TL)
    ward = [(TL, TT), (719.6, TT), (719.6, 157.4), (wr, 157.4), (wr, wb), (TL, wb)]
    HR, HB = 795.2, 321.0
    hl = 724.0
    # прихожая до пунктира внизу (y=HB); ступенька стены справа
    h0 = area([(hl, TT), (HR, TT), (HR, 305), (793.2, 305), (793.2, 316.6), (764.6, 316.6), (764.6, HB), (hl, HB)])
    hl -= (px(5.56) - h0) / (HB - TT)
    hall = [(hl, TT), (HR, TT), (HR, 305), (793.2, 305), (793.2, 316.6), (764.6, 316.6), (764.6, HB), (hl, HB)]
    bt, br, bb, bl, sh, sy = wb + 4.4, 719.6, 316.8, 638.0, 648.0, 228.0
    bl = br - (px(4.09) + (sh - 638.0) * (sy - bt)) / (bb - bt)
    bath = [(sh, bt), (br, bt), (br, bb), (bl, bb), (bl, sy), (sh, sy)]
    bl2 = br - (px(4.09) - (br - sh) * (sy - bt)) / (bb - sy); bl = bl2
    bath = [(sh, bt), (br, bt), (br, bb), (bl, bb), (bl, sy), (sh, sy)]
    KL, KB, KS, KM = 603.6, 617.6, 434.4, 732.4
    a0 = (793.2 - KL) * (395 - HB) + (HR - KL) * (KS - 395) + (KM - KL) * (KB - KS)
    KL += (a0 - px(19.26)) / (KB - HB)
    kit = [(KL, HB), (793.2, HB), (793.2, 395), (HR, 395), (HR, KS), (KM, KS), (KM, KB), (KL, KB)]
    BL, BT, BR = 736.8, 439.0, 871.6
    BR = BL + px(10.29) / (KB - BT)
    bed = [(BL, BT), (BR, BT), (BR, KB), (BL, KB)]
    # балкон: до стекла сверху, по наружной линии ограждения; угол занят куском стены
    cl, cr, ct, wx, wy = 620.4, 713.6, 634.0, 705.6, 647.6
    cb = ct + (px(2.46) + (cr - wx) * (wy - ct)) / (cr - cl)
    balc = [(cl, ct), (wx, ct), (wx, wy), (cr, wy), (cr, cb), (cl, cb)]
    # --- стены
    s.box(625.4, 127.6, 803, TT); s.box(625.4, 127.6, TL, HB)
    s.box(HR, 127.6, 803, 182); s.box(HR, 234, 803, KS); s.box(793.2, 305, HR, 395)
    s.box(719.6, TT, 724, 157.4); s.box(TL, wb, 724, bt)
    s.box(br, bt, hl, 235.4); s.box(br, 274, hl, HB)
    s.box(596, 313, TL, HB); s.box(596, bb, 724, HB)
    s.box(764.6, 316.6, HR, HB)
    s.box(646, bt, sh, sy); s.box(bl - 2.4, 226, sh, sy); s.box(bl - 2.4, 226, bl, bb)      # вентшахта тонкой стеной
    s.box(596, 313, KL, 647.6); s.box(608, 640, cl, 700)
    s.box(KM, KS, HR, BT); s.box(KM, KS, BL, 443); s.box(KM, 487.6, BL, KB)
    s.box(HR, 430.8, 880.6, BT); s.box(BR, 430.8, 880.6, 647.6)
    s.box(596, KB, 619, 647.6); s.box(wx, KB, 776, 647.6); s.box(709, KB, 776, 647.6)
    s.box(863, KB, 880.6, 647.6)
    # --- пунктир проёмов без двери
    for y0 in (161, 182):
        s.line([(wr, y0), (wr, min(y0 + 10, wb))], 1, LG)
    for x0 in (hl + 1, 741, 760):
        s.line([(x0, HB - .4), (x0 + (9 if x0 < 760 else 5), HB - .4)], 1, LG)
    # --- двери
    s.frame(799.6, 182, 803, 187, 1, LG); s.frame(799.6, 228, 803, 234, 1, LG)
    s.frame(803, 227, 843, 229.4, 1, LG); s.arc(803, 228, 41, 270, 360, 1, LG)
    s.frame(br, 235.4, hl, 238, 1, LG); s.frame(br, 271.6, hl, 274, 1, LG)
    s.frame(hl, 236.6, 757, 239, 1, LG); s.arc(723, 237.5, 34.5, 0, 90, 1, LG)
    s.frame(KM, 443, BL, 446.5, 1, LG); s.frame(KM, 485, BL, 487.6, 1, LG)
    s.frame(BL, 446, 774.6, 448.4, 1, LG); s.arc(735.6, 447, 39, 0, 90, 1, LG)
    s.line([(619, KB + .4), (709, KB + .4)], 1, LG); s.box(619, 633.6, 708, 636.6, (90, 90, 90))
    s.box(619, 634.6, 670, 635.6, (200, 200, 200)); s.line([(619, 640), (706, 640)], 1, G)
    s.line([(707.4, 636), (707.4, 595)], 1, LG); s.arc(707.4, 635, 37, 180, 270, 1, LG); s.line([(708, KB), (708, 634)], 1, LG)
    # окно спальни
    s.line([(774, KB + .4), (865, KB + .4)], 1, LG); s.box(774, 624.6, 864, 627.4, (60, 60, 60)); s.line([(777, 640.4), (862, 640.4)], 1, LG)
    # --- балкон: ограждение двойной тонкой линией, доски
    s.line([(cl, cb - .5), (cr - .5, cb - .5), (cr - .5, wy)], 1, LG); s.line([(cl, cb - 6), (cr - 6, cb - 6), (cr - 6, wy)], 1, LG)
    for x in (629, 641.6, 683.6, 696):
        for y in range(640, int(cb - 6), 3):
            s.line([(x, y), (x, y + 2)], .6, (175, 175, 175))
    # --- сантехника и кухня
    s.frame(649, 202, 658, 223, 1, LG, 2); s.frame(657, 203.5, 678.6, 221.6, 1, LG, 8); s.frame(660, 206, 677, 219, 1, LG, 6)
    s.line([(675, 200), (697, 200)], 1.6, LG); s.line([(676, 197), (676, 201)], 1, LG); s.line([(695, 197), (695, 201)], 1, LG)
    s.frame(703.6, 197.6, 718.6, 227.4, 1, LG); s.line([(702, 200), (702, 225)], 2, G); s.frame(707, 206, 712.5, 219, 1, LG)
    s.frame(bl + .8, 235.6, 658.4, 265.4, 1, LG, 4); s.ell(640.4, 249, 649, 252.6, 1, LG)
    s.frame(bl + .8, 279, 719, 316, 1, LG); s.frame(641, 280.6, 715, 314.4, 1, LG, 11); s.frame(647, 288, 705, 307.4, 1, LG, 8); s.ell(655.6, 295.6, 659.4, 299.4, 1, LG)
    for x0, x1 in ((632.6, 661), (661, 689.6), (689.6, 718)):
        s.frame(x0, 322.4, x1, 351.4, 1, LG)
    for i in range(3):
        s.ell(639 + i * 4, 328, 646 + i * 4, 334, 1, LG); s.ell(640 + i * 4, 339, 644 + i * 4, 343.6, 1, LG)
    s.frame(664.6, 327.6, 685.4, 346, 1, LG, 3); s.ell(673, 334.6, 676.6, 338, 1, LG); s.line([(674.8, 325), (674.8, 332)], 1.2, LG)
    for a in (0, 60, 120):
        c, q = math.cos(math.radians(a)) * 5, math.sin(math.radians(a)) * 5
        s.line([(703.6 - c, 336 - q), (703.6 + c, 336 + q)], 1, LG)
    s.line([(632.6, 351), (632.6, 426.4), (KL, 426.4)], 1, LG); s.line([(KL, 366.8), (632.6, 366.8)], 1, LG); s.line([(KL, 396.6), (632.6, 396.6)], 1, LG)
    for x, y in ((611.4, 376), (621.6, 376), (611.4, 387.6), (621.6, 387.6)):
        s.ell(x - 4.6, y - 4.6, x + 4.6, y + 4.6, 1, LG); s.ell(x - 1.6, y - 1.6, x + 1.6, y + 1.6, 1, LG)
    # --- цифры и табличка
    F = 14.2
    at = {'2.16': (679, 170), '5.56': (757, 192.6), '4.09': (689, 254), '19.26': (699, 396), '10.29': (804, 563.6), '2.46': (663, 656), '(0.74)': (663, 674)}
    boxes = {v: s.text(x, y, v, F) for v, (x, y) in at.items()}
    for a in ((766, 493, 794.4, 527), (766, 527, 794.4, 544), (794.4, 493, 840, 510), (794.4, 510, 840, 527), (794.4, 527, 840, 544)):
        s.frame(*a, 1, LG)
    s.text(780, 510, '1', 23, 'GOTHICB.TTF', (0, 0, 0)); s.text(780, 535.6, '299', 14, 'GOTHICB.TTF', (0, 0, 0))
    tab = {v: s.text(817, y, v, F, c=(90, 90, 90)) for v, y in (('10.29', 501.6), ('41.36', 518.6), ('42.10', 535.6))}
    R = lambda n, t, d, p, sd: dict(name=n, type=t, digits=[d], planM2=d, poly=p, seed=sd)
    rooms = [R('Кухня-гостиная', 'kitchenLiving', 19.26, kit, (680, 480)), R('Спальня', 'bedroom', 10.29, bed, (770, 590)),
             R('Прихожая', 'hallway', 5.56, hall, (765, 150)), R('Санузел', 'combinedBath', 4.09, bath, (695, 240)),
             R('Гардеробная', 'wardrobe', 2.16, ward, (650, 150)), R('Балкон', 'balcony', 2.46, balc, (662, 684))]
    doors = [dict(kind='door', rooms=['Прихожая', ''], mm=41 * k, box=(HR, 187, 803, 228), swing=(820, 210), hinge=(803, 228)),
             dict(kind='door', rooms=['Санузел', 'Прихожая'], mm=38.6 * k, box=(br, 235.4, hl, 274), swing=(738, 250), hinge=(723, 237)),
             dict(kind='door', rooms=['Кухня-гостиная', 'Спальня'], mm=44.6 * k, box=(KM, 443, BL, 487.6), swing=(752, 460), hinge=(735, 447)),
             dict(kind='opening', rooms=['Гардеробная', 'Прихожая'], mm=(wb - 157.4) * k, box=(719.6, 157.4, 724, wb), swing=None, hinge=None),
             dict(kind='opening', rooms=['Прихожая', 'Кухня-гостиная'], mm=(764.6 - 724) * k, box=(724, 316.6, 764.6, HB), swing=None, hinge=None),
             dict(kind='door', rooms=['Кухня-гостиная', 'Балкон'], mm=37 * k, box=(670.4, KB, 708, 636), swing=(690, 610), hinge=(707.4, 635)),
             dict(kind='window', rooms=['Кухня-гостиная', 'Балкон'], mm=51 * k, box=(619, KB, 670.4, 636), swing=None, hinge=None),
             dict(kind='window', rooms=['Спальня', ''], mm=87 * k, box=(776, KB, 863, 647.6), swing=None, hinge=None)]
    meta = dict(mmPerPx=k, rooms=rooms, doors=doors, labels=boxes, table=tab, total=41.36, totalSummer=42.10, summer=0.3, zone=None)
    return s.done(), meta

# ---------------------------------------------------------------- варианты и запись

def emit(name, img, meta, crop=None, scale=1.0, jpeg=None, rot=0.0):
    """Вырезать → масштаб → поворот → JPEG; все координаты пересчитываются вместе с картинкой."""
    x0, y0, x1, y1 = crop or (0, 0, img.width, img.height)
    im = img.crop((x0, y0, x1, y1))
    if scale != 1.0:
        im = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    w, h = im.size
    if rot:
        im = im.rotate(-rot, Image.BICUBIC, fillcolor='white')       # по часовой на rot градусов
    a = math.radians(rot)
    def T(p):
        x, y = (p[0] - x0) * scale - w / 2, (p[1] - y0) * scale - h / 2
        return [round(x * math.cos(a) - y * math.sin(a) + w / 2, 2), round(x * math.sin(a) + y * math.cos(a) + h / 2, 2)]
    def B(b):
        q = [T((b[i], b[j])) for i in (0, 2) for j in (1, 3)]
        return [min(p[0] for p in q), min(p[1] for p in q), max(p[0] for p in q), max(p[1] for p in q)]
    ext = 'png'
    if jpeg:
        ext = 'jpg'
        im.save(os.path.join(OUT, name + '.jpg'), quality=jpeg)
    else:
        im.save(os.path.join(OUT, name + '.png'), optimize=True)
    js = dict(image=name + '.' + ext, mmPerPx=round(meta['mmPerPx'] / scale, 5), size=list(im.size), total=meta['total'],
              totalSummer=meta['totalSummer'], summer=meta['summer'],
              rooms=[dict(name=r['name'], type=r['type'], planM2=r['planM2'], digits=r['digits'], seedPx=T(r['seed']),
                          labelPx=T([(meta['labels'][f"{r['digits'][0]:.2f}"][i] + meta['labels'][f"{r['digits'][0]:.2f}"][i + 2]) / 2 for i in (0, 1)]),
                          polygonPx=[T(p) for p in r['poly']]) for r in meta['rooms']],
              doors=[dict(kind=d['kind'], rooms=d['rooms'], mm=round(d['mm']), boxPx=B(d['box']),
                          swingPx=T(d['swing']) if d['swing'] else None, hingePx=T(d['hinge']) if d['hinge'] else None) for d in meta['doors']],
              labels=[dict(text=v, boxPx=B(b)) for v, b in meta['labels'].items()],
              table=[dict(text=v, boxPx=B(b)) for v, b in meta['table'].items() if b[0] >= x0 and b[1] >= y0],
              zone=dict(value=meta['zone']['value'], boxPx=B(meta['zone']['box'])) if meta['zone'] else None)
    with open(os.path.join(OUT, name + '.json'), 'w', encoding='utf-8') as f:
        json.dump(js, f, ensure_ascii=False, indent=1)
    errs = [(r['name'], round((area(r['poly']) * meta['mmPerPx'] ** 2 / 1e6 / r['planM2'] - 1) * 100, 2)) for r in meta['rooms']]
    print(name, im.size, os.path.getsize(os.path.join(OUT, js['image'])) // 1024, 'КБ', errs)

if __name__ == '__main__':
    os.makedirs(OUT, exist_ok=True)
    si, sm = studio()
    fi, fm = flat()
    emit('t8_studio', si, sm)
    emit('t8_studio_small', si, sm, crop=(160, 10, 721, 1130), scale=0.6)
    emit('t8_studio_jpeg', si, sm, crop=(0, 0, 721, 1180), jpeg=35)
    emit('t8_studio_rot3', si, sm, rot=3.0)
    emit('t8_flat', fi, fm)                                               # весь скриншот вместе с окном редактора
    emit('t8_flat_crop', fi, fm, crop=(560, 112, 915, 715))               # как обрезал хозяин
    emit('t8_flat_big', fi, fm, crop=(540, 84, 960, 720), scale=1.8, jpeg=60)
    emit('t8_flat_rot', fi, fm, crop=(540, 84, 960, 720), rot=-1.5)
