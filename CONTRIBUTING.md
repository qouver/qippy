# Contributing

## Setup

qippy needs Nim 2.2.6 or newer. Install the package dependencies with
`nimble install -y` and run the tests:

    nimble test -y            # debug build, runtime checks on
    nimble test -d:release -y # release build

## Before opening a pull request

Every module must pass the strict style check. CI runs this same command:

    for f in src/qippy.nim src/qippy/*.nim; do
      nim check --hints:off --path:src --styleCheck:error --warningAsError:UnusedImport "$f"
    done

Decompression and extraction changes should also survive the fuzz smoke test,
built with AddressSanitizer (see `.github/workflows/ci.yml` for the exact
commands).

## Code rules

- Public procedures declare `raises`. Errors from untrusted input use
  `QippyError`.
- Archive extraction never writes through a symlink. Adding a path to an
  extractor requires a regression test that fails before the change.
- Keep exported signatures free of raw pointers. Internal modules may use them.

## Commits

Use Conventional Commits (`fix(tarballs): ...`, `feat(inflate): ...`). Sign off
your commits (`git commit -s`).
