#!/usr/bin/env python3
"""Exercise the real plugin C ABI without loading credentials or opening UI."""
import ctypes
import json
import sys

library = ctypes.CDLL(sys.argv[1])
command_type = ctypes.CFUNCTYPE(None, ctypes.c_void_p, ctypes.c_char_p, ctypes.c_double)
command = command_type(lambda *_: None)
library.bn_extension_create_v1.argtypes = [ctypes.c_void_p, command_type]
library.bn_extension_create_v1.restype = ctypes.c_void_p
library.bn_extension_tabs_v1.argtypes = [ctypes.c_void_p]
library.bn_extension_tabs_v1.restype = ctypes.c_char_p
library.bn_extension_event_v1.argtypes = [ctypes.c_void_p, ctypes.c_char_p]
library.bn_extension_destroy_v1.argtypes = [ctypes.c_void_p]
pointer = library.bn_extension_create_v1(None, command)
assert pointer, 'plugin instance not created'
try:
    snapshot = json.loads(library.bn_extension_tabs_v1(pointer))
    assert snapshot['tabs'][0]['id'] == 'usage'
    assert snapshot['tabs'][0]['presentations'] == ['regular', 'compact']
    for event in [b'lock', b'sleep', b'wake', b'unlock', b'session-inactive', b'session-active']:
        library.bn_extension_event_v1(pointer, event)
    assert json.loads(library.bn_extension_tabs_v1(pointer)) == snapshot
finally:
    library.bn_extension_destroy_v1(pointer)
print('Plugin create, metadata, lifecycle events and destroy passed.')
