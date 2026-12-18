## Regression tests for unproven zip header accesses (Z-01, Z-02, Z-11, Z-12,
## Z-13). Each crafted archive must raise QippyError, never read or write out
## of bounds.

import std/[os, tables]
import qippy
import qippy/ziparchives

proc get16(s: string, off: int): uint16 =
  uint16(ord(s[off])) or (uint16(ord(s[off + 1])) shl 8)

proc get32(s: string, off: int): uint32 =
  var v: uint32
  for i in 0 ..< 4:
    v = v or (uint32(ord(s[off + i])) shl (8 * i))
  v

proc get64(s: string, off: int): uint64 =
  var v: uint64
  for i in 0 ..< 8:
    v = v or (uint64(ord(s[off + i])) shl (8 * i))
  v

proc put16(s: var string, off: int, v: uint16) =
  s[off] = char(v and 0xff)
  s[off + 1] = char((v shr 8) and 0xff)

proc put32(s: var string, off: int, v: uint32) =
  for i in 0 ..< 4:
    s[off + i] = char((v shr (8 * i)) and 0xff)

proc put64(s: var string, off: int, v: uint64) =
  for i in 0 ..< 8:
    s[off + i] = char((v shr (8 * i)) and 0xff)

template expectQippyError(name: string, body: untyped) =
  var raised = false
  try:
    body
  except QippyError:
    raised = true
  doAssert raised, name & ": expected QippyError"

let workDir = getTempDir() / "qippy_zip_guards"
removeDir(workDir)
createDir(workDir)

proc makeArchive(contents: string): string =
  var entries = initOrderedTable[string, string]()
  entries["a.txt"] = contents
  createZipArchive(entries)

proc zip64Offsets(archive: string): (int, int) =
  let
    eocd = archive.len - 22
    locator = eocd - 20
  doAssert get32(archive, eocd) == 0x06054b50'u32
  doAssert get32(archive, locator) == 0x07064b50'u32
  let zip64Eocd = int(get64(archive, locator + 8))
  doAssert get32(archive, zip64Eocd) == 0x06064b50'u32
  let centralDirectoryStart = int(get64(archive, zip64Eocd + 48))
  (zip64Eocd, centralDirectoryStart)

block z01_z02_negative_header_offset:
  # Forge the zip64 centralDirectoryStart larger than the real central
  # directory start. That makes socdOffset and the record header offset
  # negative.
  var archive = makeArchive("hello")
  let (zip64Eocd, centralDirectoryStart) = zip64Offsets(archive)
  put64(archive, zip64Eocd + 48, uint64(centralDirectoryStart + 100))
  let path = workDir / "negative_header_offset.zip"
  writeFile(path, archive)
  expectQippyError("Z-01/Z-02 negative header offset"):
    let reader = openZipArchive(path)
    reader.close()

block z02_compressed_size_past_eof:
  # Enlarge the zip64 compressed size in the central directory extra field.
  var archive = makeArchive("hello")
  let (_, centralDirectoryStart) = zip64Offsets(archive)
  let
    extraOffset = centralDirectoryStart + 46 +
      int(get16(archive, centralDirectoryStart + 28))
    extraData = extraOffset + 4 # skip field id and length
  put64(archive, extraData + 8, uint64(archive.len + 4096))
  let path = workDir / "compressed_size_past_eof.zip"
  writeFile(path, archive)
  expectQippyError("Z-02 compressed size past EOF"):
    let reader = openZipArchive(path)
    try:
      discard reader.extractFile("a.txt")
    finally:
      reader.close()

block z01_zip64_eocd_offset_high_bit:
  var archive = makeArchive("hello")
  let eocd = archive.len - 22
  put64(archive, eocd - 20 + 8, 0x8000000000000000'u64)
  let path = workDir / "highbit_eocd_offset.zip"
  writeFile(path, archive)
  expectQippyError("Z-01 zip64 EOCD offset high bit"):
    let reader = openZipArchive(path)
    reader.close()

block z01_zip64_offset_high_bit:
  # A zip64 central directory start with bit 63 set must fail closed; a raw
  # .int conversion raises RangeDefect or, with range checks off, wraps to a
  # negative offset.
  var archive = makeArchive("hello")
  let (zip64Eocd, _) = zip64Offsets(archive)
  put64(archive, zip64Eocd + 48, 0x8000000000000000'u64)
  let path = workDir / "highbit_cd_start.zip"
  writeFile(path, archive)
  expectQippyError("Z-01 zip64 central directory start high bit"):
    let reader = openZipArchive(path)
    reader.close()

block z02_zip64_size_high_bit:
  var archive = makeArchive("hello")
  let (_, centralDirectoryStart) = zip64Offsets(archive)
  let
    extraOffset = centralDirectoryStart + 46 +
      int(get16(archive, centralDirectoryStart + 28))
    extraData = extraOffset + 4 # skip field id and length
  put64(archive, extraData + 8, 0x8000000000000000'u64) # compressed size
  let path = workDir / "highbit_compressed_size.zip"
  writeFile(path, archive)
  expectQippyError("Z-02 zip64 compressed size high bit"):
    let reader = openZipArchive(path)
    reader.close()

block z13_zip64_file_offset_high_bit:
  var entries = initOrderedTable[string, string]()
  entries["dir/"] = ""
  var archive = createZipArchive(entries)
  let (_, centralDirectoryStart) = zip64Offsets(archive)
  let
    extraOffset = centralDirectoryStart + 46 +
      int(get16(archive, centralDirectoryStart + 28))
    extraData = extraOffset + 4 # skip field id and length
  put64(archive, extraData + 16, 0x8000000000000000'u64) # fileHeaderOffset
  let path = workDir / "highbit_file_offset.zip"
  writeFile(path, archive)
  expectQippyError("Z-13 zip64 file header offset high bit"):
    extractAll(path, workDir / "extract_highbit")

block z11_empty_file_name:
  var archive = makeArchive("hello")
  let (_, centralDirectoryStart) = zip64Offsets(archive)
  put16(archive, centralDirectoryStart + 28, 0) # central fileNameLen = 0
  let path = workDir / "empty_file_name.zip"
  writeFile(path, archive)
  expectQippyError("Z-11 empty central file name"):
    let reader = openZipArchive(path)
    reader.close()

block z12_truncated_zip64_extra_field:
  # Minimal archive whose central header sits directly before the EOCD. The
  # file name length lands the extra field header in the last 8 bytes of the
  # file, and the zip64 extra field claims 8 bytes of 64-bit size data.
  let
    padding = 16
    size = padding + 68
    eocd = size - 22
  var archive = newString(size)
  let c = padding
  put32(archive, c + 0, 0x02014b50'u32)
  put16(archive, c + 4, 45)
  put16(archive, c + 6, 45)
  put16(archive, c + 8, 0)
  put16(archive, c + 10, 0)
  put16(archive, c + 12, 0)
  put16(archive, c + 14, 0)
  put32(archive, c + 16, 0)
  put32(archive, c + 20, 0) # compressedSize
  put32(archive, c + 24, 0xffffffff'u32) # uncompressedSize -> zip64
  put16(archive, c + 28, 14) # fileNameLen
  put16(archive, c + 30, 4) # extraFieldLen
  put16(archive, c + 32, 0) # fileCommentLen
  put16(archive, c + 34, 0) # fileDiskNumber
  put16(archive, c + 36, 0)
  put32(archive, c + 38, 0)
  put32(archive, c + 42, 0) # fileHeaderOffset

  put32(archive, eocd + 0, 0x06054b50'u32)
  put16(archive, eocd + 4, 0)
  put16(archive, eocd + 6, 0)
  put16(archive, eocd + 8, 1)
  put16(archive, eocd + 10, 1)
  # cdSize bytes at eocd+14..15 are the zip64 extra field id (1); they also
  # double as the high half of the central directory size.
  put32(archive, eocd + 12, 0x00010008'u32)
  # cdStart low 16 bits at eocd+16..17 are the zip64 field length (8) and the
  # central directory start value.
  put32(archive, eocd + 16, 8)
  put16(archive, eocd + 20, 0)

  let path = workDir / "truncated_extra_field.zip"
  writeFile(path, archive)
  expectQippyError("Z-12 truncated zip64 extra field"):
    let reader = openZipArchive(path)
    reader.close()

block z13_invalid_directory_header_offset:
  # Minimal archive with one directory record whose local file header offset
  # leaves fewer than 14 bytes before the end of the file for DOS time/date.
  let size = 72
  var archive = newString(size)
  put32(archive, 0, 0x02014b50'u32)
  put16(archive, 4, 45)
  put16(archive, 6, 45)
  put16(archive, 8, 0)
  put16(archive, 10, 0)
  put16(archive, 12, 0)
  put16(archive, 14, 0)
  put32(archive, 16, 0)
  put32(archive, 20, 0)
  put32(archive, 24, 0)
  put16(archive, 28, 4) # fileNameLen
  put16(archive, 30, 0) # extraFieldLen
  put16(archive, 32, 0) # fileCommentLen
  put16(archive, 34, 0) # fileDiskNumber
  put16(archive, 36, 0)
  put32(archive, 38, 0)
  put32(archive, 42, 62) # header offset past size - 14
  archive[46 ..< 50] = "dir/"

  let eocd = 50
  put32(archive, eocd, 0x06054b50'u32)
  put16(archive, eocd + 4, 0)
  put16(archive, eocd + 6, 0)
  put16(archive, eocd + 8, 1)
  put16(archive, eocd + 10, 1)
  put32(archive, eocd + 12, 50)
  put32(archive, eocd + 16, 0)
  put16(archive, eocd + 20, 0)

  let
    path = workDir / "invalid_directory_offset.zip"
    dest = workDir / "extract_out"
  writeFile(path, archive)
  expectQippyError("Z-13 invalid directory header offset"):
    extractAll(path, dest)
  doAssert not dirExists(dest), "Z-13: extractAll left the destination behind"

removeDir(workDir)
echo "test_zip_guards: OK"
