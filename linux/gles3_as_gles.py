"""Points each shader's OpenGL ES 3 stage at its OpenGL ES 2 one, in the
bundle's built shaders (flutter_assets/shaders/*.frag).

Impeller on the desktop's OpenGL takes a shader's ES 3 stage (`#version 300
es`), as the desktop's GL is past 3, and links it with its own vertex shader,
which is ES 2 (`#version 100`). The two will not link ("all shaders must use
same shading language version"), and every effect drawn by a shader is lost.
The ES 2 stage is the same shader for the version Impeller's own are in.

A built shader is a flatbuffer of its stages (impeller/runtime_stage/
runtime_stage_types.fbs): a table of offsets to them, by backend, in the order
sksl, metal, opengles, opengles3, vulkan. The opengles3 offset is set to the
opengles stage; nothing else is changed.

  python3 gles3_as_gles.py <shader>...
"""
import struct
import sys

OPENGLES, OPENGLES3 = 2, 3


def repoint(path):
    data = bytearray(open(path, 'rb').read())
    if data[4:8] != b'IPLR':
        return 'not a built shader'
    root = struct.unpack_from('<I', data, 0)[0]
    vtable = root - struct.unpack_from('<i', data, root)[0]
    vtable_size = struct.unpack_from('<H', data, vtable)[0]

    def field(index):
        at = vtable + 4 + 2 * index
        if at >= vtable + vtable_size:
            return 0
        return struct.unpack_from('<H', data, at)[0]

    gles, gles3 = field(OPENGLES), field(OPENGLES3)
    if not gles or not gles3:
        return 'no stages to repoint'
    gles_at = root + gles
    stage = gles_at + struct.unpack_from('<I', data, gles_at)[0]
    gles3_at = root + gles3
    # Offsets in a flatbuffer point forward only.
    if stage <= gles3_at:
        return 'stage before its offset'
    struct.pack_into('<I', data, gles3_at, stage - gles3_at)
    open(path, 'wb').write(bytes(data))
    return 'repointed'


if __name__ == '__main__':
    for shader in sys.argv[1:]:
        print(f'{shader}: {repoint(shader)}')
