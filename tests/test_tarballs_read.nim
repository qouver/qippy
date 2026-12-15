import std/os, std/strformat, qippy/tarballs

let testDir = getTempDir()

block:
  removeDir(testDir / "bad")
  doAssertRaises QippyError:
    extractAll("tests/data/tarballs/bad.tar", testDir / "bad")

block:
  let testFilePaths = [
    "tests/data/tarballs/libressl-3.4.2.tar.gz"
  ]

  for i, testFilePath in testFilePaths:
    let
      goldDir = testDir / "gold" & $i
      qippyDir = testDir / "qippy" & $i

    removeDir(goldDir)
    removeDir(qippyDir)

    extractAll(testFilePath, qippyDir)

    createDir(goldDir)
    let cmd = &"tar -xf {testFilePath} -C " & goldDir
    doAssert execShellCmd(cmd) == 0

    for path in walkDirRec(
      goldDir,
      yieldFilter = {pcFile, pcDir, pcLinkToFile, pcLinkToDir},
      relative = true
    ):
      let
        goldPath = goldDir / path
        qippyPath = qippyDir / path

      if dirExists(goldPath):
        doAssert dirExists(qippyPath)
      else:
        when defined(windows):
          # tar on Windows creates this monster, qippy handles this file correctly
          if path == "Nim-1.6.2\\tests\\misc\\\226\148\156\195\145\226\148\156\195\177\226\148\156\226\149\162.nim":
            continue
        doAssert fileExists(qippyPath)
        doAssert readFile(goldPath) == readFile(qippyPath)
