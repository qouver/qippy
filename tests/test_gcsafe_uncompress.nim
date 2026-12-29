## `uncompress` must be callable from a gcsafe proc, the way a worker thread
## reaches it. Before the decoder prototype carried `gcsafe`, this file does not
## compile: the compiler rejects the gcsafe caller.

import qippy

proc inflateInGcsafeContext(data: string): string {.gcsafe, raises: [QippyError].} =
  result = uncompress(data)

# zlib stream of "hello" (RFC 1950), default compression level.
let zlibHello = "\x78\x9c\xcb\x48\xcd\xc9\xc9\x07\x00\x06\x2c\x02\x15"
doAssert inflateInGcsafeContext(zlibHello) == "hello"
