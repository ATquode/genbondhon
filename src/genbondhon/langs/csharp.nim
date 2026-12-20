# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

import
  std/[math, options, paths, sequtils, strformat, strutils, sugar, tables, terminal]
import compiler/ast
import base
import ../[convertutil, currentconfig, store, util]

type CSharpLangGen = ref object of BaseLangGen
  wrapperFileName: Path
  dllName: string
  enumDataTypes: Table[string, string]

proc newCSharpLangGen*(bindingDir: Path): CSharpLangGen =
  ## `CSharpLangGen` constructor
  result = CSharpLangGen(
    langDir: bindingDir / "C#".Path,
    wrapperFileName: moduleName.Path.addFileExt("cs"),
    dllName: moduleName & ".dll",
  )
  initBaseLangGen(result)

func replaceType(nimCType: string): string =
  ## Replaces Nim Compat Types to C# Types
  nimCompatToCSharpTypeTbl.getOrDefault(nimCType, nimCType)

func wrapperFuncName(funcName: string): string =
  funcName.capitalizeAscii & "Val"

func getEnumDataType(enumMaxVal: int, enumItemCount: int = 0): string =
  ## Returns underlying data type of enum based on the provided maximum value.
  ## If the provided value is 0 (no explicit value in enum), then provide item count of the enum.
  ## Based on item count, data type will be calculated and returned.
  var maxEnumVal = enumMaxVal
  if maxEnumVal == 0:
    maxEnumVal = enumItemCount - 1

  result = "byte" # For upto value 255
  if maxEnumVal > 2 ^ 32 - 1:
    result = "ulong"
  elif maxEnumVal > 2 ^ 16 - 1:
    result = "uint"
  elif maxEnumVal > 255:
    result = "ushort"

method translateEnum(self: CSharpLangGen, node: PNode): (string, string) =
  let enumName = node.itemName
  self.storeNamedType(enumName, NamedTypeCategory.enumType)
  let enumValsParent = node[2]
  var enumVals: seq[string]
  var maxEnumVal = 0
  for i in 1 ..< enumValsParent.safeLen:
    let (enumValName, enumValVal) = enumValsParent[i].enumNameValue
    if enumValVal.get(0) > maxEnumVal:
      maxEnumVal = enumValVal.get(0)
    var val =
      &"""
{enumValName.capitalizeAscii}"""
    if enumValVal.isSome:
      val = &"{val} = {enumValVal.unsafeGet}"
    enumVals.add(val)

  let enumDataType = getEnumDataType(maxEnumVal, enumVals.len)
  self.enumDataTypes[enumName] = enumDataType

  let trResult =
    &"""
        public enum {enumName}: {enumDataType}
        {{
            {enumVals.join(",\n            ")}
        }}"""
  result = (enumName, trResult)

method translateAnonymousTuple(self: CSharpLangGen, node: PNode): (string, string) =
  let tupleName = node.itemName
  let signature = anonymousTuplesNameToSig[tupleName]
  let memberTypes = signature.split(",")
  let valNames = generateValNames(memberTypes.len)
  let tupleDef =
    &"""
        [StructLayout(LayoutKind.Sequential)]
        private struct {tupleName}
        {{
            {memberTypes.zip(valNames).map(x =>
              (if x[0] == "cstring": "[MarshalAs(UnmanagedType.LPUTF8Str)]\n            " else: "") &
              "public $# $#;" % [x[0].replaceType, x[1]]).join("\n            ")}
        }}"""
  result = (tupleName, tupleDef)

func convertTypeToStdType(
    paramType: string, tupleNameSigTbl: Table[string, string]
): string =
  # pair/tuple
  if tupleNameSigTbl.contains(paramType):
    let signature = tupleNameSigTbl[paramType]
    let memberTypes = signature.split(",")
    let memberList = memberTypes.mapIt(it.replaceType).join(", ")
    result = &"({memberList})"
  else:
    result = paramType

func translateProc(
    self: CSharpLangGen,
    node: PNode,
    flagLookupTbl: Table[string, Table[string, string]],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrayTbl: Table[string, (string, string)],
): (string, string) =
  var shouldWrap = false
  let funcName = node.itemName
  let hasFlagEnum = flagLookupTbl.contains(funcName)
  let paramNode = procParamNode(node)
  var retType = "void"
  var trParamList, wrParamList, callableParamList: seq[string]
  var marshalledIndexList: seq[int]
  var csTupleTbl: Table[string, (string, string)]
  if paramNode.isSome:
    let formalParamNode = paramNode.get()
    for i in 1 ..< formalParamNode.safeLen:
      let paramNames = formalParamNode[i].paramNames
      var paramType = formalParamNode[i].paramType
      paramType = paramType.revertParamTypeToNimNativeType(namedTypeTbl)
      let origParamType =
        if hasFlagEnum:
          checkRestoreFlagEnumType(paramNames[0], paramType, flagLookupTbl[funcName])
        else:
          paramType.convertTypeToStdType(tupleNameSigTbl)
      for paramName in paramNames:
        var trParam =
          if origParamType.contains("|"):
            let containerTypeInfo = origParamType.split("|")
            case containerTypeInfo[0]
            of "array":
              if containerTypeInfo[1] == "cstring":
                # Unicode not supported: ArraySubType does not support LPUTF8Str
                &"[MarshalAs(UnmanagedType.LPArray, ArraySubType = UnmanagedType.LPStr, SizeConst={containerTypeInfo[2]})] {containerTypeInfo[1].replaceType}[] {paramName}"
              else:
                &"[MarshalAs(UnmanagedType.LPArray, SizeConst={containerTypeInfo[2]})] {containerTypeInfo[1].replaceType}[] {paramName}"
            else:
              &"{origParamType.replaceType} {paramName}"
          else:
            &"{origParamType.replaceType} {paramName}"
        var callableParam = paramName
        if self.typeCategory(origParamType) == NamedTypeCategory.enumType:
          shouldWrap = true
          if wrParamList.len == 0:
            wrParamList = trParamList
          let wrapType = self.enumDataTypes[origParamType]
          let wrParam = &"{wrapType} {paramName}"
          wrParamList.add(wrParam)
          callableParam = &"({wrapType}){paramName}"
        elif tupleNameSigTbl.contains(paramType):
          shouldWrap = true
          if wrParamList.len == 0:
            wrParamList = trParamList
          let wrParam = &"{paramType} {paramName}"
          wrParamList.add(wrParam)
          csTupleTbl[paramType] = (paramName, "s" & paramName.capitalizeAscii)
          callableParam = csTupleTbl[paramType][1]
        elif shouldWrap:
          let wrParam = trParam
          wrParamList.add(wrParam)
        if origParamType.replaceType == "string":
          trParam = &"[MarshalAs(UnmanagedType.LPUTF8Str)] {trParam}"
          marshalledIndexList.add(i - 1)
        elif origParamType.replaceType == "bool":
          trParam = &"[MarshalAs(UnmanagedType.U1)] {trParam}"
          marshalledIndexList.add(i - 1)
        trParamList.add(trParam)
        callableParamList.add(callableParam)
    if shouldWrap:
      for i in marshalledIndexList:
        let marshalPartEnd = trParamList[i].find("] ")
        let marshalPart = trParamList[i][0 .. marshalPartEnd]
        let nonMarshalPart = trParamList[i][marshalPartEnd + 2 ..^ 1]
        trParamList[i] = nonMarshalPart
        wrParamList[i] = &"{marshalPart} {nonMarshalPart}"
    if formalParamNode[0].kind != nkEmpty:
      retType = formalParamNode[0].paramType
  let origRetType =
    if hasFlagEnum:
      checkRestoreFlagEnumType(retTypeLookupKey, retType, flagLookupTbl[funcName])
    elif tupleNameSigTbl.contains(retType):
      convertTypeToStdType(retType, tupleNameSigTbl)
    elif retArrayTbl.contains(retType):
      &"{retArrayTbl[retType][0].replaceType}[]"
    else:
      retType
  var wrRetType = origRetType.replaceType
  if tupleNameSigTbl.contains(retType) or
      self.typeCategory(origRetType) == NamedTypeCategory.enumType:
    shouldWrap = true
    if wrParamList.len == 0:
      wrParamList = trParamList
      for i in marshalledIndexList:
        let marshalPartEnd = trParamList[i].find("] ")
        let nonMarshalPart = trParamList[i][marshalPartEnd + 2 ..^ 1]
        trParamList[i] = nonMarshalPart
    if self.typeCategory(origRetType) == NamedTypeCategory.enumType:
      wrRetType = self.enumDataTypes[origRetType]
    elif tupleNameSigTbl.contains(retType):
      wrRetType = retType
  elif retArrayTbl.contains(retType):
    shouldWrap = true
    if wrParamList.len == 0:
      wrParamList = trParamList
      for i in marshalledIndexList:
        let marshalPartEnd = trParamList[i].find("] ")
        let nonMarshalPart = trParamList[i][marshalPartEnd + 2 ..^ 1]
        trParamList[i] = nonMarshalPart
    wrRetType = retType
  let trProc =
    &"""{origRetType.replaceType} {funcName.capitalizeAscii}({trParamList.join(", ")})"""
  let wrProc = &"""{wrRetType} {funcName.wrapperFuncName}({wrParamList.join(", ")})"""
  let procCallStmt = &"""{funcName.wrapperFuncName}({callableParamList.join(", ")})"""
  var retBody =
    if wrRetType == "void":
      &"""
            {procCallStmt};"""
    elif self.typeCategory(origRetType) == NamedTypeCategory.enumType:
      &"""
            var data = {procCallStmt};
            return ({origRetType})data;"""
    elif tupleNameSigTbl.contains(retType):
      &"""
            var data = {procCallStmt};
            return ({tupleNameSigTbl[retType].split(",").len.generateValNames().map(x => "data.$#".format(x)).join(", ")});"""
    elif retArrayTbl.contains(retType):
      &"""
            var data = {procCallStmt};
            return data.values;"""
    else:
      &"""
            var data = {procCallStmt};
            return data;"""
  if csTupleTbl.len > 0:
    var tupleSetups: seq[string]
    for key, value in csTupleTbl:
      let typeName = key
      let paramName = value[0]
      let varName = value[1]
      let memberCount = tupleNameSigTbl[key].split(",").len
      let tupleSetup =
        &"""
            {typeName} {varName} = new()
            {{
                {(1..memberCount).toSeq.map(i => "val$# = $#.Item$#" % [$i, paramName, $i]).join(",\n" & "    ".repeat(4))}
            }};"""
      tupleSetups.add(tupleSetup)
    retBody =
      &"""{tupleSetups.join("    ".repeat(3))}
{retBody}"""
  let externProc = if shouldWrap: wrProc else: trProc
  let accessor = if shouldWrap: "private" else: "public"
  var trResult =
    &"""
        [DllImport("{self.dllName}", CallingConvention = CallingConvention.Cdecl, CharSet = CharSet.Unicode, EntryPoint = "{funcName}")]
        {accessor} static extern {externProc};"""
  if origRetType.replaceType == "string":
    trResult =
      &"""
        [return: MarshalAs(UnmanagedType.LPUTF8Str)]
{trResult}"""
  elif origRetType.replaceType in ["bool", "char"]: # C char is 1 byte
    trResult =
      &"""
        [return: MarshalAs(UnmanagedType.U1)]
{trResult}"""
  if shouldWrap:
    trResult =
      &"""
        public static {trProc}
        {{
{retBody}
        }}

{trResult}"""
  result = (funcName, trResult)

func translateApi(
    self: CSharpLangGen,
    api: PNode,
    flagTbl: Table[string, Table[string, string]],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): (string, string) =
  case api.kind
  of nkTypeDef:
    result = self.translateType(api)
  of nkProcDef, nkFuncDef, nkMethodDef:
    result = self.translateProc(api, flagTbl, namedTypeTbl, tupleNameSigTbl, retArrTbl)
  else:
    result = (api.itemName, "Cannot translate Api to C#")

method convertEnumToEnumFlag(self: CSharpLangGen, enumBody: string): string =
  let enumBodyLines = enumBody.splitLines
  let itemLines = enumBodyLines[2 ..^ 2]
  # add Flags attribute
  var spaceCount =
    enumBodyLines[0].len - enumBodyLines[0].strip(trailing = false, chars = {' '}).len
  let flagAttributeLine = " ".repeat(spaceCount) & "[Flags]"
  # add NONE enum item
  spaceCount =
    itemLines[0].len - itemLines[0].strip(trailing = false, chars = {' '}).len
  let noneLine = " ".repeat(spaceCount) & "None = 0,"
  var flagLines: seq[string] = @[noneLine]
  for i in 0 ..< itemLines.len:
    let enumVal = &"1 << {i}"
    var item = itemLines[i]
    if i == itemLines.len - 1:
      item.add(&" = {enumVal}")
    else:
      item.insert(&" = {enumVal}", item.len - 1)
    flagLines.add(item)
  let enumNameDeclaration = enumBodyLines[0].split(": ")[0]
  let maxEnumVal = 1 shl (itemLines.len - 1)
  let enumDataType = getEnumDataType(maxEnumVal)
  let enumDeclaration = enumNameDeclaration & ": " & enumDataType
  result = concat(
      @[flagAttributeLine, enumDeclaration, enumBodyLines[1]],
      flagLines,
      @[enumBodyLines[^1]],
    )
    .join("\n")

func translateReturnArrayType(
    retType: string, arrayType: string, size: string
): (string, string) =
  let arrayDef = &"""
        [StructLayout(LayoutKind.Sequential)]
        private struct {retType}
        {{
            [MarshalAs(UnmanagedType.ByValArray, SizeConst = {size})]
            public {arrayType.replaceType}[] values;
        }}"""
  result = (retType, arrayDef)

func generateDllWrapperContent(
    self: CSharpLangGen,
    bindingAST: seq[PNode],
    modName: string,
    flagLookupTbl: Table[string, Table[string, string]],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): string =
  var cSharpApis: OrderedTable[string, string]
  for api in bindingAST:
    let (apiId, trApi) =
      self.translateApi(api, flagLookupTbl, namedTypeTbl, tupleNameSigTbl, retArrTbl)
    if apiId == "NimMain":
      for retType, (arrayType, size) in retArrTbl:
        let (apiId, trApi) = translateReturnArrayType(retType, arrayType, size)
        cSharpApis[apiId] = trApi
    cSharpApis[apiId] = trApi
  cSharpApis = self.handleEnumFlags(cSharpApis)
  cSharpApis = collect(initOrderedTable):
    for k, v in cSharpApis.pairs:
      if v != "":
        {k: v}
  result =
    &"""
using System.Runtime.InteropServices;

namespace {modName.capitalizeAscii}Lib
{{
    public class {modName.capitalizeAscii}
    {{
{cSharpApis.values.toseq.join("\n\n")}
    }}
}}
"""

proc generateCSharpDllWrapper(self: CSharpLangGen, bindingAST: seq[PNode]) =
  let content = self.generateDllWrapperContent(
    bindingAST, moduleName, flagEnumRevrsLookupTbl, namedTypes,
    anonymousTuplesNameToSig, returnArrayTbl,
  )
  if showVerboseOutput:
    styledEcho fgGreen, "CSharp Dll Wrapper Content:"
    echo content
  let wrapperFilePath = self.langDir / self.wrapperFileName
  self.ensureDir()
  wrapperFilePath.string.writeFile(content)

method getReadMeContent(self: CSharpLangGen): string =
  let common = procCall self.BaseLangGen.getReadMeContent()
  let realTestDir = testDirPath / "C#".Path
  result =
    &"""
{common}

### Note
This binding is tested only on Windows.

#### Static Library
Not supported

#### Dynamic Library

    nim c --cc:vcc -d:release --noMain:on --app:lib --outdir:{self.langDir.string} {self.bindingModuleFile.string}

### Usage
Copy the wrapper file and lib binary to your project.

    cp {string self.langDir / self.wrapperFileName} {realTestDir.string}
    cp {string self.langDir / self.dllName.Path} {realTestDir.string}

In Solution Explorer, right click on Project File > Add > Existing Item > Change filter and select the Dll.

Select the Dll file in Solution Explorer, Change Settings of Copy to Output Directory to Copy If Newer.

Add the wrapper file as an existing item to the project.

Use the wrapper file in your code and call wrapper APIs.
"""

method generateBinding*(self: CSharpLangGen, bindingAST: seq[PNode]) =
  ## Generates binding & documentation for C#
  self.generateCSharpDllWrapper(bindingAST)
  self.generateReadMe()
