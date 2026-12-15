"""Значок приложения «Обмер»: квартира в разрезе, тёплый свет из окна, голубая линия сканера.

  blender -b --factory-startup -P make_icon.py -- icon.png
"""
import math
import sys

import bpy

out = sys.argv[sys.argv.index("--") + 1]

for o in list(bpy.data.objects):
    bpy.data.objects.remove(o, do_unlink=True)
scene = bpy.context.scene


def mat(name, color, emit=0.0, rough=0.6):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    b = m.node_tree.nodes["Principled BSDF"]
    b.inputs["Base Color"].default_value = (*color, 1)
    b.inputs["Roughness"].default_value = rough
    if emit:
        b.inputs["Emission Color"].default_value = (*color, 1)
        b.inputs["Emission Strength"].default_value = emit
    return m


WALL = mat("стена", (0.93, 0.91, 0.87))
FLOOR = mat("пол", (0.62, 0.42, 0.24), rough=0.45)
SLAB = mat("плита", (0.30, 0.31, 0.36))
SCAN = mat("скан", (0.15, 0.85, 1.0), emit=9)
GLOW = mat("окно", (1.0, 0.72, 0.38), emit=14)
SOFA = mat("диван", (0.22, 0.42, 0.55))
BED = mat("кровать", (0.85, 0.83, 0.80))


def box(x0, y0, z0, x1, y1, z1, m):
    bpy.ops.mesh.primitive_cube_add(location=((x0 + x1) / 2, (y0 + y1) / 2, (z0 + z1) / 2))
    o = bpy.context.object
    o.scale = ((x1 - x0) / 2, (y1 - y0) / 2, (z1 - z0) / 2)
    o.data.materials.append(m)
    bpy.ops.object.transform_apply(scale=True)
    return o


T, H = 0.16, 1.15  # толщина и высота стен (стены «срезаны» для вида внутрь)
W, D = 4.0, 3.2
box(-0.3, -0.3, -0.25, W + 0.3, D + 0.3, -0.02, SLAB)
box(0, 0, -0.02, W, D, 0.0, FLOOR)
# дальние стены (север и запад) целиком, с окном на севере
box(0, D, 0, 1.1, D + T, H, WALL)
box(2.3, D, 0, W + T, D + T, H, WALL)
box(1.1, D, 0, 2.3, D + T, 0.35, WALL)
box(1.1, D + T * 0.5, 0.35, 2.3, D + T * 0.6, H, GLOW)
box(-T, -T, 0, 0, D + T, H, WALL)
# ближние стены низкие — видно внутрь
box(0, -T, 0, W + T, 0, 0.30, WALL)
box(W, 0, 0, W + T, D, 0.30, WALL)
# перегородка с дверным проёмом
box(2.45, 0, 0, 2.55, 1.6, H, WALL)
box(2.45, 2.4, 0, 2.55, D, H, WALL)
# мебель
box(0.25, 2.3, 0, 2.1, 3.0, 0.42, SOFA)
box(2.85, 1.2, 0, 3.85, 3.0, 0.38, BED)
# линия сканера: светящийся контур по стенам на одной высоте
z, s = 0.78, 0.022
for seg in ((0.002, D - 0.002, W - 0.002, D - 0.002), (0.002, 0.002, 0.002, D - 0.002),
            (2.44, 0.0, 2.44, 1.6), (2.56, 2.4, 2.56, D)):
    x0, y0, x1, y1 = seg
    box(min(x0, x1) - s, min(y0, y1) - s, z - s, max(x0, x1) + s, max(y0, y1) + s, z + s, SCAN)
# точки облака LiDAR на полу
import random
random.seed(7)
for _ in range(70):
    x, y = random.uniform(0.2, 2.3), random.uniform(0.2, 2.1)
    box(x - 0.018, y - 0.018, 0.0, x + 0.018, y + 0.018, 0.012, SCAN)

# свет: тёплое солнце из окна + холодное небо
bpy.ops.object.light_add(type="SUN", rotation=(math.radians(55), 0, math.radians(200)))
sun = bpy.context.object.data
sun.energy = 7.5
sun.color = (1.0, 0.74, 0.48)
sun.angle = math.radians(4)
world = bpy.data.worlds.new("мир")
scene.world = world
world.use_nodes = True
bg = world.node_tree.nodes["Background"]
bg.inputs["Color"].default_value = (0.02, 0.045, 0.11, 1)
bg.inputs["Strength"].default_value = 0.9

# камера: изометрия
bpy.ops.object.camera_add(location=(W / 2 + 7.2, D / 2 - 7.2, 7.4),
                          rotation=(math.radians(54), 0, math.radians(45)))
cam = bpy.context.object
cam.data.type = "ORTHO"
cam.data.ortho_scale = 6.0
cam.data.shift_y = 0.06
scene.camera = cam

scene.render.engine = "CYCLES"
scene.cycles.samples = 128
scene.cycles.use_denoising = True
scene.render.resolution_x = scene.render.resolution_y = 1024
scene.render.film_transparent = False
scene.view_settings.view_transform = "AgX"
scene.view_settings.look = "AgX - Punchy"
scene.render.image_settings.file_format = "PNG"
scene.render.image_settings.color_mode = "RGB"  # значок iOS — без прозрачности
scene.render.filepath = out
bpy.ops.render.render(write_still=True)
print("ICON_OK")
