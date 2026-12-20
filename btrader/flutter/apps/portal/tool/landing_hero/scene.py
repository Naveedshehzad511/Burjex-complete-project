"""Burjex Prime landing hero: a looping 3D scene rendered with Blender (bpy).

Usage (needs `pip install bpy`): python scene.py OUT_DIR [--still FRAME] [--scale PCT] [--samples N]
Then: ffmpeg -framerate 30 -i OUT_DIR/f_%04d.png -c:v libwebp_anim -loop 0 -quality 80 -pix_fmt yuva420p hero.webp
White-friendly: transparent film + shadow catcher, so it sits on the app's white background.
"""
import math
import os
import sys

import bpy

args = sys.argv[1:]
OUT = args[0]
STILL = int(args[args.index('--still') + 1]) if '--still' in args else None
SCALE = int(args[args.index('--scale') + 1]) if '--scale' in args else 100
SAMPLES = int(args[args.index('--samples') + 1]) if '--samples' in args else 40
FRAMES = 90  # 3 s at 30 fps, seamless loop

bpy.ops.wm.read_factory_settings(use_empty=True)
sc = bpy.context.scene
sc.frame_start, sc.frame_end = 1, FRAMES
sc.render.fps = 30
sc.render.engine = 'CYCLES'
sc.cycles.device = 'CPU'
sc.cycles.samples = SAMPLES
sc.cycles.use_denoising = True
sc.cycles.max_bounces = 6
sc.render.film_transparent = True
sc.render.resolution_x, sc.render.resolution_y = 720, 740
sc.render.resolution_percentage = SCALE
sc.render.image_settings.file_format = 'PNG'
sc.render.image_settings.color_mode = 'RGBA'
sc.view_settings.view_transform = 'AgX'
sc.view_settings.look = 'AgX - Punchy'

world = bpy.data.worlds.new('w')
sc.world = world
world.use_nodes = True
bg = world.node_tree.nodes['Background']
# A soft studio gradient (bright top, cooler bottom) for nicer metal reflections.
nt = world.node_tree
grad = nt.nodes.new('ShaderNodeTexGradient')
coord = nt.nodes.new('ShaderNodeTexCoord')
mapn = nt.nodes.new('ShaderNodeMapping')
mapn.inputs['Rotation'].default_value = (0, math.radians(-90), 0)
ramp = nt.nodes.new('ShaderNodeValToRGB')
ramp.color_ramp.elements[0].color = (0.30, 0.34, 0.42, 1)
ramp.color_ramp.elements[1].color = (1.0, 1.0, 1.0, 1)
nt.links.new(coord.outputs['Generated'], mapn.inputs['Vector'])
nt.links.new(mapn.outputs['Vector'], grad.inputs['Vector'])
nt.links.new(grad.outputs['Fac'], ramp.inputs['Fac'])
nt.links.new(ramp.outputs['Color'], bg.inputs['Color'])
bg.inputs['Strength'].default_value = 0.75


def srgb(h):
    h = h.lstrip('#')
    c = [int(h[i:i + 2], 16) / 255 for i in (0, 2, 4)]
    return tuple(((x + 0.055) / 1.055) ** 2.4 if x > 0.04045 else x / 12.92 for x in c) + (1,)


def mat(name, color, metallic=0.0, rough=0.3, coat=0.0):
    m = bpy.data.materials.new(name)
    m.use_nodes = True
    p = m.node_tree.nodes['Principled BSDF']
    p.inputs['Base Color'].default_value = color
    p.inputs['Metallic'].default_value = metallic
    p.inputs['Roughness'].default_value = rough
    p.inputs['Coat Weight'].default_value = coat
    p.inputs['Coat Roughness'].default_value = 0.05
    return m


M_SILVER = mat('candle', srgb('#F3F5F8'), metallic=0.15, rough=0.1, coat=1.0)
M_WICK = mat('wick', srgb('#9AA3AE'), metallic=0.8, rough=0.25)
M_UP = mat('up', srgb('#22C55E'), metallic=0.2, rough=0.2, coat=1)
M_NAVY = mat('navy', srgb('#00306A'), metallic=0.45, rough=0.18, coat=1)
M_CYAN = mat('cyan', srgb('#29B6F6'), metallic=0.3, rough=0.18, coat=1)
M_GOLD = mat('gold', srgb('#FFD36B'), metallic=1.0, rough=0.22)
M_GOLD_D = mat('gold_d', srgb('#D9A030'), metallic=1.0, rough=0.3)
M_SILV = mat('silver', srgb('#EDEFF2'), metallic=1.0, rough=0.16)
M_SILV_D = mat('silver_d', srgb('#A7AEB8'), metallic=1.0, rough=0.26)

# Arrow: cyan tail fading into brand navy at the head (along the object's X).
M_ARROW = mat('arrow', srgb('#0B3D7A'), metallic=0.45, rough=0.16, coat=1)
_n = M_ARROW.node_tree
_tc = _n.nodes.new('ShaderNodeTexCoord')
_sep = _n.nodes.new('ShaderNodeSeparateXYZ')
_rp = _n.nodes.new('ShaderNodeValToRGB')
_rp.color_ramp.elements[0].color = srgb('#03A9F4')
_rp.color_ramp.elements[0].position = 0.05
_rp.color_ramp.elements[1].color = srgb('#002D58')
_rp.color_ramp.elements[1].position = 0.8
_n.links.new(_tc.outputs['Generated'], _sep.inputs['Vector'])
_n.links.new(_sep.outputs['X'], _rp.inputs['Fac'])
_n.links.new(_rp.outputs['Color'], _n.nodes['Principled BSDF'].inputs['Base Color'])


def drive(obj, path, idx, expr):
    fc = obj.driver_add(path, idx)
    fc.driver.type = 'SCRIPTED'
    fc.driver.expression = expr


def bevel(obj, w, seg=6):
    m = obj.modifiers.new('bev', 'BEVEL')
    m.width = w
    m.segments = seg
    obj.modifiers.new('ws', 'WEIGHTED_NORMAL')
    bpy.ops.object.shade_smooth()


LOOP = f'2*pi*frame/{FRAMES}'

# ---------- candles (rising trend, in depth) ----------
candles = [
    # x, y(depth), z centre, body height, up?
    (-3.3, 1.2, -0.9, 1.3, True),
    (-2.2, 0.2, -0.3, 2.0, False),
    (-1.1, 1.6, -0.2, 1.1, True),
    (0.0, 0.4, 0.4, 1.9, True),
    (1.1, 1.5, 0.9, 1.4, False),
    (2.2, 0.3, 1.2, 2.3, True),
    (3.3, 1.3, 1.9, 1.5, True),
]
for i, (x, y, z, hgt, up) in enumerate(candles):
    bpy.ops.mesh.primitive_cylinder_add(vertices=48, radius=0.4, depth=hgt, location=(x, y, z))
    body = bpy.context.object
    body.data.materials.append(M_SILVER)
    bevel(body, 0.12)
    # wick through the body
    bpy.ops.mesh.primitive_cylinder_add(vertices=16, radius=0.035, depth=hgt + 1.1, location=(0, 0, 0))
    wick = bpy.context.object
    wick.data.materials.append(M_WICK)
    bpy.ops.object.shade_smooth()
    wick.parent = body
    # thin coloured band on top (green = up, navy = down)
    bpy.ops.mesh.primitive_cylinder_add(vertices=48, radius=0.405, depth=0.12, location=(0, 0, hgt / 2 - 0.16))
    band = bpy.context.object
    band.data.materials.append(M_UP if up else M_NAVY)
    bevel(band, 0.03, 3)
    band.parent = body
    ph = i * 0.9
    drive(body, 'location', 2, f'{z}+0.12*sin({LOOP}+{ph})')

# ---------- trend arrow ----------
curve = bpy.data.curves.new('arrow', 'CURVE')
curve.dimensions = '3D'
curve.bevel_depth = 0.2
curve.bevel_resolution = 8
curve.resolution_u = 48
sp = curve.splines.new('BEZIER')
pts = [(-4.3, -1.0, -2.3), (-1.2, -1.0, -1.5), (0.9, -1.0, 0.9), (3.2, -1.0, 2.6)]
sp.bezier_points.add(len(pts) - 1)
import mathutils  # noqa: E402
V = [mathutils.Vector(p) for p in pts]
for k, (bp, p) in enumerate(zip(sp.bezier_points, V)):
    bp.co = p
    prev = V[max(0, k - 1)]
    nxt = V[min(len(V) - 1, k + 1)]
    tan = (nxt - prev) * (0.33 if 0 < k < len(V) - 1 else 0.5)
    if k == 0:
        tan = mathutils.Vector((1.6, 0, 0.0))  # flat start
    bp.handle_left_type = bp.handle_right_type = 'FREE'
    bp.handle_left = p - tan * 0.6
    bp.handle_right = p + tan * 0.6
arrow = bpy.data.objects.new('arrow', curve)
sc.collection.objects.link(arrow)
arrow.data.materials.append(M_ARROW)
# Cone head along the final direction.
last, prev = sp.bezier_points[-1], sp.bezier_points[-2]
end = mathutils.Vector(pts[-1])
d = (end - mathutils.Vector(last.handle_left)).normalized()
bpy.ops.mesh.primitive_cone_add(vertices=4, radius1=0.85, radius2=0, depth=1.3, location=end + d * 0.55)
head = bpy.context.object
head.rotation_mode = 'QUATERNION'
head.rotation_quaternion = d.to_track_quat('Z', 'Y')
head.data.materials.append(M_NAVY)
head.rotation_quaternion = head.rotation_quaternion @ mathutils.Quaternion((0, 0, 1), math.radians(45))
bevel(head, 0.04, 3)
drive(arrow, 'location', 2, f'0.08*sin({LOOP}+1.0)')
drive(head, 'location', 2, f'{head.location.z}+0.08*sin({LOOP}+1.0)')

# ---------- coins ----------
coins = [
    # x, y, z, radius, symbol, gold?, spins per loop, phase
    (-2.9, -2.2, 1.6, 0.85, '$', True, 1, 0.0),
    (2.9, -2.6, -1.0, 0.95, '₿', False, 1, 1.7),
    (-0.6, -3.0, -2.2, 0.55, '€', False, 1, 3.1),
    (0.3, 0.6, 3.3, 0.6, '£', True, 1, 4.3),
    (-1.6, 2.0, 3.4, 0.42, '$', False, 1, 2.2),
    (3.9, 1.5, 3.2, 0.38, '€', True, 1, 5.2),
]
font = None
for path in (os.path.join(os.path.dirname(os.path.abspath(__file__)), '../../../../packages/btrader_core/fonts/Roboto-Bold.ttf'),):
    try:
        font = bpy.data.fonts.load(path)
    except Exception:
        pass

for i, (x, y, z, r, sym, gold, spins, ph) in enumerate(coins):
    bpy.ops.mesh.primitive_cylinder_add(vertices=96, radius=r, depth=r * 0.2, location=(x, y, z))
    coin = bpy.context.object
    coin.data.materials.append(M_GOLD if gold else M_SILV)
    bevel(coin, r * 0.05, 4)
    # raised rim ring on each face
    for side in (1, -1):
        bpy.ops.mesh.primitive_torus_add(major_radius=r * 0.84, minor_radius=r * 0.035, location=(0, 0, side * r * 0.1))
        ring = bpy.context.object
        ring.data.materials.append(M_GOLD_D if gold else M_SILV_D)
        bpy.ops.object.shade_smooth()
        ring.parent = coin
        # embossed symbol
        bpy.ops.object.text_add(location=(0, 0, side * r * 0.1))
        t = bpy.context.object
        t.data.body = sym
        if font:
            t.data.font = font
        t.data.size = r * 1.15
        t.data.extrude = r * 0.035
        t.data.align_x = 'CENTER'
        t.data.align_y = 'CENTER'
        t.data.materials.append(M_GOLD_D if gold else M_SILV_D)
        if side < 0:
            t.rotation_euler = (0, math.pi, 0)
        t.parent = coin
    coin.rotation_mode = 'XYZ'
    coin.rotation_euler = (math.radians(90), 0, 0)
    drive(coin, 'rotation_euler', 2, f'{spins}*{LOOP}+{ph}')
    drive(coin, 'rotation_euler', 1, f'0.18*sin({LOOP}+{ph})')
    drive(coin, 'location', 2, f'{z}+0.22*sin({LOOP}+{ph})')

# ---------- shadow catcher ----------
bpy.ops.mesh.primitive_plane_add(size=40, location=(0, 0, -3.9))
floor = bpy.context.object
floor.is_shadow_catcher = True

# ---------- lights ----------
def area(name, loc, rot, size, power, color=(1, 1, 1)):
    ld = bpy.data.lights.new(name, 'AREA')
    ld.size = size
    ld.energy = power
    ld.color = color
    o = bpy.data.objects.new(name, ld)
    o.location = loc
    o.rotation_euler = [math.radians(a) for a in rot]
    sc.collection.objects.link(o)


area('key', (-3, -6, 10), (30, 0, -20), 12, 2000)
area('fill', (7, -6, 3), (70, 0, 50), 8, 1300, (0.9, 0.95, 1.0))
area('rim', (2, 7, 6), (-50, 0, 170), 5, 1100)
area('top', (0, 0, 10), (0, 0, 0), 10, 700)

# ---------- camera ----------
cam_d = bpy.data.cameras.new('cam')
cam_d.lens = 58
cam = bpy.data.objects.new('cam', cam_d)
sc.collection.objects.link(cam)
cam.location = (1.2, -17.5, 3.4)
target = mathutils.Vector((0.15, 0, 0.45))
cam.rotation_euler = (target - cam.location).to_track_quat('-Z', 'Y').to_euler()
sc.camera = cam

if STILL:
    sc.frame_set(STILL)
    sc.render.filepath = f'{OUT}/still_{STILL:03d}.png'
    bpy.ops.render.render(write_still=True)
else:
    sc.render.filepath = f'{OUT}/f_'
    bpy.ops.render.render(animation=True)
