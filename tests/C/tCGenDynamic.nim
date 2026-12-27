# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

#!fmt: off
discard """
  output: '''
1
1, 2, 1
1, 2, 3
1.000000, 2.000000, -2.000000, -1.000000
2
2.300000
25
3, 1
3, 4, 1, 2, order (swapped)
8
8.080000
8.800000
Direction: 2
Game State: 102
Game State: 102
Hello World!
Héllø ñíℳ
Least priviledged permission value: 0x01
No Operation
Opposite of NORTH: expected 2, got 2
Request access result: 0
Status code: 401
Valid email: 'admin@example.com'
Valid email: 'support@company.org'
[Warning] Skipping invalid email: 'invalid-email'
a
a
admin has permission value: 0x02
avg: 3.000000
direction raw value: 2
extra: No Op.
failure
headers: Content-Type, application/json; charset=utf-8
hello ñíℳ
nim
rgb: 255, 87, 51
set Game State result: 400
success
what
প্রোগ্রামিং'''
  sortoutput: true
"""
#!fmt: on

import std/strutils
import ../common

proc testDynamicLib(moduleName: string, outFile: string) =
  # compile nim lib
  let libCompileCmd =
    "nim c -d:release --noMain:on --app:lib --nimcache:cacheCDynamic --outdir:bindings/C bindings/nomuna.nim"
  executeTask("nim library compilation", libCompileCmd)
  # copy C header
  let copyHeaderCmd = "cp bindings/C/nomuna.h tests/C"
  executeTask("Copy header", copyHeaderCmd)
  # copy dynamic lib
  let dynamicLibName =
    if defined(windows):
      "$#.dll".format(moduleName)
    elif defined(macosx):
      "lib$#.dylib".format(moduleName)
    else:
      "lib$#.so".format(moduleName)
  let copyLibCmd = "cp bindings/C/$# tests/C".format(dynamicLibName)
  executeTask("Copy lib binary", copyLibCmd)
  # compile C code, link with dynamic lib
  let compileCCmd =
    "gcc tests/C/testCode.c tests/C/$# -o $#".format(dynamicLibName, outFile)
  executeTask("Compile C code", compileCCmd)
  # copy binary to test dir on windows
  if defined(windows):
    let copyBinCmd = "cp $# tests/C/".format(outFile)
    executeTask("Copy $# to test dir".format(outFile), copyBinCmd)
  # run C code output
  let outBinExec =
    if defined(windows):
      ".\\tests\\C\\$#".format(outFile)
    else:
      "./$#".format(outFile)
  executeTask("Running $#".format(outFile), outBinExec, outputToStd = true)

when isMainModule:
  let moduleName = "nomuna"
  let outName = "aCDyn"
  let outFileName =
    if defined(windows):
      "$#.exe".format(outName)
    else:
      "$#.out".format(outName)

  testDynamicLib(moduleName, outFileName)
