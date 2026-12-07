# Converts the AirPods Pro 3 glTF model (a .glb from a model download) into
# the USDZ NotchTune's Gadgets card loads: the two buds only (the case is
# dropped), named LeftBud and RightBud so the card can move each one.
#
#   /Applications/Blender.app/Contents/MacOS/Blender -b --factory-startup \
#     --python scripts/airpods-model/convert.py -- "AirPods Pro 3.glb" AirPodsPro.usdz
#
# Then put AirPodsPro.usdz in ~/Library/Application Support/NotchTune/AirPods/
# (every AirPods Pro uses it). The model itself is NOT in the repo: only
# bundle one whose licence allows redistribution.
#
# The node names below are the ones in that particular download.
import bpy, sys

argv = sys.argv[sys.argv.index("--") + 1:]
src, out = argv[0], argv[1]
bpy.ops.wm.read_factory_settings(use_empty=True)
bpy.ops.import_scene.gltf(filepath=src)
O = bpy.data.objects

# The case: its base and its lid, with everything under them.
for name in ('ZnPUFrNzvqVdFKc', 'kpaqGvvhsGowTJD', 'rOZGjtJwjWxEhGv'):
    root = O.get(name)
    if root is None:
        continue
    for o in list(root.children_recursive) + [root]:
        bpy.data.objects.remove(o, do_unlink=True)

names = {'AirPods Pro 3': 'AirPodsPro', 'YamPaavUOjSVJHE': 'Buds',
         # Seen from the front, the wearer's left bud is on the left.
         'BLvfImZvTRtJYtd': 'LeftBud', 'bqtvQbjelRVbbzz': 'RightBud'}
for old, new in names.items():
    O[old].name = new

# Only the buds' meshes should be left.
def under_a_bud(o):
    while o is not None:
        if o.name in ('LeftBud', 'RightBud'):
            return True
        o = o.parent
    return False
meshes = [o for o in O if o.type == 'MESH']
stray = [o.name for o in meshes if not under_a_bud(o)]
assert meshes and not stray, stray
print("MESHES", len(meshes))
bpy.ops.wm.usd_export(filepath=out, export_materials=True, selected_objects_only=False,
                      export_animation=False, generate_preview_surface=True)
print("EXPORTED", out)
