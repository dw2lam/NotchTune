# Converts the AirPods Pro 3 glTF model (a .glb from a model download) into
# the USDZ NotchTune's Gadgets card loads, with the parts it animates named:
# LidHinge (+ LidClosed), LeftBud/RightBud (+ <Bud>Seat, <Bud>Worn).
#
#   /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
#     --python scripts/airpods-model/convert.py -- "AirPods Pro 3.glb" AirPodsPro.usdz
#
# Then put AirPodsPro.usdz in ~/Library/Application Support/NotchTune/AirPods/
# (every AirPods Pro uses it). The model itself is NOT in the repo: only
# bundle one whose licence allows redistribution.
#
# The node names below are the ones in that particular download.
import bpy, sys, math
import numpy as np
from mathutils import Vector, Matrix, Quaternion
argv = sys.argv[sys.argv.index("--") + 1:]
src, out = argv[0], argv[1]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
O = bpy.data.objects
dg = bpy.context.evaluated_depsgraph_get()
def verts(root):
    pts = []
    for o in [root] + list(root.children_recursive):
        if o.type == 'MESH':
            ev = o.evaluated_get(dg); me = ev.to_mesh()
            pts += [tuple(o.matrix_world @ v.co) for v in me.vertices]
            ev.to_mesh_clear()
    return np.array(pts)
def empty(name, parent, world):
    e = bpy.data.objects.new(name, None)
    bpy.context.scene.collection.objects.link(e)
    e.parent = parent
    e.matrix_world = world
    return e

names = {'AirPods Pro 3': 'AirPodsPro', 'IvbAUpgLKGKfWua': 'Case', 'ZnPUFrNzvqVdFKc': 'CaseBase',
         'kpaqGvvhsGowTJD': 'Lid', 'YamPaavUOjSVJHE': 'Buds',
         # In the open case, seen from the front, the left bud sits on the left.
         'BLvfImZvTRtJYtd': 'LeftBud', 'bqtvQbjelRVbbzz': 'RightBud'}
for old, new in names.items():
    O[old].name = new
if 'rOZGjtJwjWxEhGv' in O: bpy.data.objects.remove(O['rOZGjtJwjWxEhGv'], do_unlink=True)
bpy.context.view_layer.update()

base = O['CaseBase']; lid = O['Lid']
b = verts(base); deck = b[:, 2].max()
# --- Lid: closed = its own rotation removed, sat flush on the deck.
open_world = lid.matrix_world.copy()
saved = lid.rotation_quaternion.copy()
lid.rotation_quaternion = Quaternion((1, 0, 0, 0)); bpy.context.view_layer.update()
l = verts(lid)
shift = Vector((0, -(l[:, 1].min() + l[:, 1].max()) / 2, deck - l[:, 2].min() + 0.0002))
closed_world = Matrix.Translation(shift) @ lid.matrix_world
lid.rotation_quaternion = saved; bpy.context.view_layer.update()
D = closed_world @ open_world.inverted()          # rigid move, open -> closed (world)
R = D.to_3x3(); d = D.translation
angle = math.atan2(R[2][1], R[1][1])               # about +x
A = np.array([[1 - R[1][1], -R[1][2]], [-R[2][1], 1 - R[2][2]]])
py, pz = np.linalg.solve(A, np.array([d.y, d.z]))
print(f"LID closes by {math.degrees(angle):.1f} deg about x through y={py:.4f} z={pz:.4f}; dx={d.x:.5f}")
hinge = empty('LidHinge', lid.parent, Matrix.Translation(Vector((0, py, pz))))
w = lid.matrix_world.copy(); lid.parent = hinge; lid.matrix_world = w
# The closing angle, stored on an empty's custom transform: rotation about x.
empty('LidClosed', hinge.parent, Matrix.Translation(Vector((0, py, pz))) @ Matrix.Rotation(angle, 4, 'X'))

# --- Buds: seated (stem down in its well), and worn (floating above the closed case).
for name, sx in (('LeftBud', -1), ('RightBud', 1)):
    bud = O[name]
    v = verts(bud); c = Vector(v.mean(0))
    u, s, vt = np.linalg.svd(v - v.mean(0), full_matrices=False)
    a = Vector(vt[0]); proj = (v - v.mean(0)) @ vt[0]
    if abs(proj.min()) > abs(proj.max()): a = -a
    reach = max(abs(proj.min()), abs(proj.max()))
    target_axis = Vector((0, 0.22, -1)).normalized()
    rot = a.rotation_difference(target_axis).to_matrix().to_4x4()
    # Twist about the stem so the head leans (its ear tip) in toward the
    # other well and a little back, as buds sit in the real case.
    top = v[proj < np.percentile(proj, 35)]
    lean = Vector(top.mean(0)) - c
    lean = rot.to_3x3() @ lean
    lean = lean - target_axis * lean.dot(target_axis)
    want = Vector((-sx, 0.35, 0))
    want = want - target_axis * want.dot(target_axis)
    twist = math.atan2(target_axis.dot(lean.cross(want)), lean.dot(want))
    rot = Matrix.Rotation(twist, 4, target_axis) @ rot
    foot = Vector((sx * 0.018, -0.0026, -0.0245))
    centre = foot - target_axis * reach
    seat = Matrix.Translation(centre) @ rot @ Matrix.Translation(-c) @ bud.matrix_world
    empty(name + 'Seat', bud.parent, seat)
    worn = Matrix.Translation(Vector((0, -0.006, 0.017))) @ bud.matrix_world
    empty(name + 'Worn', bud.parent, worn)
bpy.context.view_layer.update()
# Check the seated buds clear nothing above the deck too far, and print bounds.
for n in ('LeftBudSeat', 'RightBudSeat', 'LeftBudWorn', 'RightBudWorn', 'LidClosed'):
    print(n, [round(x, 4) for x in O[n].matrix_world.translation])
bpy.ops.wm.usd_export(filepath=out, export_materials=True, selected_objects_only=False,
                      export_animation=False, generate_preview_surface=True)
print("EXPORTED", out)
