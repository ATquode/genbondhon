# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

import
  std/[
    algorithm, dirs, intsets, options, paths, sequtils, strformat, strutils, sugar,
    tables, terminal,
  ]
import compiler/ast
import convertutil, currentconfig, store, util, langs/base

proc relativeModulePath(): string =
  let relModFilePath = origFile.relativePath(bindingDirPath, '/')
  let relModPath = relModFilePath.changeFileExt("")
  result = relModPath.string

func handleCppEnums(enumASTs: seq[PNode]): (string, string) =
  var cppEnums, altEnums: seq[string]
  for enumNode in enumASTs:
    let enumName = enumNode.itemName
    let enumValParent = enumNode[2]
    var enumVals: seq[string]
    for i in 1 ..< enumValParent.safeLen:
      let (enumValName, enumValVal) = enumValParent[i].enumNameValue
      var val = enumValName
      if enumValVal.isSome:
        val = &"{val} = {enumValVal.unsafeGet}"
      enumVals.add(val)
    let cppEnum =
      &"""type {enumName}WrapEnum {{.
    importcpp: "{enumName}", header: "helper_types.h", nodecl, pure
  .}} = enum
    {enumVals.join("\n    ")}

  genConverter(to{enumName}, {enumName}WrapEnum, {enumName})"""
    let altEnum = &"""type {enumName}WrapEnum = {enumName}"""
    cppEnums.add(cppEnum)
    altEnums.add(altEnum)
  result = (cppEnums.join("\n\n  "), altEnums.join("\n  "))

func handleAnonymousTuples(
    anonymousTupleTbl: Table[string, string]
): (Table[string, string], Table[string, string]) =
  var jsTupleTbl, tupleTbl: Table[string, string]
  for key, val in anonymousTupleTbl.pairs:
    let memberTypes = val.split(",")
    let tupleDefJs = &"type {key} = seq[JsObject]"
    let tupleDef =
      &"""type {key}* {{.importc, header: "helper_types.h".}} = object
      {generateValNames(memberTypes.len).zip(memberTypes).map(x => x[0] & "*: " & x[1]).join("\n      ")}"""
    jsTupleTbl[key] = tupleDefJs
    tupleTbl[key] = tupleDef
  result = (jsTupleTbl, tupleTbl)

proc handleAnonymousCppTuples(
    tupleNames: seq[string], anonymousTupleSigTbl: Table[string, string]
): string =
  var cppTuples: seq[string]
  for tupleTypeName in tupleNames:
    let tupleSignature = anonymousTupleSigTbl[tupleTypeName]
    var memberTypes = tupleSignature.split(",")
    if memberTypes.len == 2:
      containsPair = true
    if memberTypes.len > 2:
      containsTuple = true
    memberTypes.applyIt(if it == "cstring": "ConstCString" else: it)
    let tupleType =
      if memberTypes.len == 2:
        "CppPair"
      elif memberTypes.len == 3:
        "CppTuple"
      else:
        "CppTuple$#" % $memberTypes.len
    let cppTuple = &"""type {tupleTypeName} = {tupleType}[{memberTypes.join(", ")}]"""
    cppTuples.add(cppTuple)
  result = cppTuples.join("\n  ")

func createGenericCppTupleType(len: int): string =
  var tupleName = "CppTuple"
  if len > 3:
    tupleName = tupleName & $len
  let genericTypes = (1 .. len).toSeq.mapIt("T$#" % $it).join(", ")
  result =
    &"""type {tupleName}[{genericTypes}] {{.importcpp: "std::tuple", header: "<tuple>".}} = object

  genTupleGetters({tupleName})
  genTupleConstructor({tupleName})"""

func generateGenericCppTupleTypes(
    anonymousTuplesNameToSig: Table[string, string]
): string =
  var genericTupleLengths = initIntSet()
  for _, val in anonymousTuplesNameToSig.pairs:
    let memberLen = val.split(",").len
    genericTupleLengths.incl(memberLen)
  genericTupleLengths.excl(2)
  result =
    genericTupleLengths.toSeq.sorted.mapIt(createGenericCppTupleType(it)).join("\n\n  ")

proc getCppDefs(
    unwrappableAST: seq[PNode],
    anonymousTupleTblJs: Table[string, string],
    anonymousTupleTbl: Table[string, string],
): string =
  var cppTypes, altTypes: seq[string]

  if containsStringRet and useConstCStrType:
    let constCStrTypeCpp =
      &"""type ConstCString {{.importc: "const char*".}} = object

  converter toCString(
    self: ConstCString
  ): cstring {{.importc: "(char*)", noconv, nodecl.}}

  proc `$`(self: ConstCString): string =
    $(self.toCString)"""

    let constCStrTypeAlt = "type ConstCString = cstring"

    cppTypes.add(constCStrTypeCpp)
    altTypes.add(constCStrTypeAlt)

  if containsEnum and useCppEnumWrappers:
    let converterTemplate =
      &"""template genConverter(name: untyped, fromTyp, toTyp: typedesc) =
    converter `name`(
      self: fromTyp
    ): toTyp {{.importcpp: "static_cast<int>(@)", noconv, nodecl.}}"""

    let enumNodes =
      unwrappableAST.filterIt(it.kind == nkTypeDef).filterIt(it.subType == nkEnumTy)
    let (cppEnumWrappers, altEnumWrappers) = handleCppEnums(enumNodes)

    cppTypes.add(converterTemplate)
    cppTypes.add(cppEnumWrappers)
    altTypes.add(altEnumWrappers)

  if anonymousTupleTbl.len > 0 and useCppPairTuple:
    let q3 = "\"\"\""
    let cppPairType =
      &"""type CppPair[T1, T2] {{.importcpp: "std::pair", header: "<utility>".}} = object

  proc val1[T1, T2](
    this: CppPair[T1, T2]
  ): T1 {{.importcpp: "#.first", header: "<utility>".}}

  proc val2[T1, T2](
    this: CppPair[T1, T2]
  ): T1 {{.importcpp: "#.second", header: "<utility>".}}

  proc makePair[T1, T2](
    a: T1, b: T2
  ): CppPair[T1, T2] {{.importcpp: "std::make_pair(@)", header: "<utility>".}}"""

    let cppTupleType =
      &"""macro genTupleGetters(T: typedesc): untyped =
    let typeSym = T.getTypeInst()[1]
    let typeImpl = typeSym.getImpl()
    let typeName = typeImpl[0][0]
    let genericParams = typeImpl[1]
    var genericList = genericParams.mapIt($it).join(", ")
    result = newStmtList()
    for i in 0 ..< genericParams.len:
      let procName = "val" & $(i + 1)
      let returnType = $genericParams[i]
      let procDef =
        &{q3}
        proc {{procName}}[{{genericList}}](
          this: {{typeName}}[{{genericList}}]
        ): {{returnType}} {{{{.importcpp: "std::get<{{$i}}>(#)", header: "<tuple>".}}}}{q3}
      result.add(procDef.parseStmt)

  macro genTupleConstructor(T: typedesc): untyped =
    let typeSym = T.getTypeInst()[1]
    let typeImpl = typeSym.getImpl()
    let typeName = typeImpl[0][0]
    let genericParams = typeImpl[1]
    var genericList = genericParams.mapIt($it).join(", ")
    let varNames = LowercaseLetters.toSeq
    var paramList: seq[string]
    for i in 0 ..< genericParams.len:
      let paramName = varNames[i]
      let paramType = $genericParams[i]
      let param = &"{{paramName}}: {{paramType}}"
      paramList.add(param)
    let procDef =
      &{q3}
    proc makeTuple[{{genericList}}](
      {{paramList.join(", ")}}
    ): {{typeName}}[{{genericList}}] {{{{.importcpp: "std::make_tuple(@)", header: "<tuple>".}}}}{q3}
    result = procDef.parseStmt"""
    let cppGenericTuples = generateGenericCppTupleTypes(anonymousTuplesNameToSig)
    let cppTuples =
      handleAnonymousCppTuples(anonymousTupleTbl.keys.toSeq, anonymousTuplesNameToSig)

    if containsPair:
      cppTypes.add(cppPairType)
    if containsTuple:
      cppTypes.add(cppTupleType)
    cppTypes.add([cppGenericTuples, cppTuples].filterIt(it != ""))

  if cppTypes.len > 0:
    let cppPart =
      &"""when defined(cpp):
  {cppTypes.join("\n\n  ")}"""
    result.add(cppPart)

  if altTypes.len > 0:
    let altPart =
      &"""else:
  {altTypes.join("\n  ")}"""
    result.add("\n\n" & altPart)

  if anonymousTupleTblJs.len > 0:
    let anonTupleJsPart =
      &"""
  when defined(js):
    {anonymousTupleTblJs.values.toSeq.join("\n    ")}
  else:
    {anonymousTupleTbl.values.toSeq.join("\n    ")}"""
    result.add("\n" & anonTupleJsPart)

func getCommonDefs(retArrTbl: Table[string, (string, string)]): string =
  var cArrays, jsArrays: seq[string]
  for retType, (arrayType, size) in retArrTbl:
    let cArrayDef =
      &"""type {retType}* {{.importc, header: "helper_types.h".}} = object
    values*: array[{size}, {arrayType}]"""
    let jsArrayDef = &"type {retType}* = array[{size}, {arrayType}]"
    cArrays.add(cArrayDef)
    jsArrays.add(jsArrayDef)
  result =
    &"""when defined(js):
  {jsArrays.join("\n\n  ")}
else:
  {cArrays.join("\n\n  ")}"""

func wrapImportStdLibs(libs: seq[string]): string =
  if libs.len == 0:
    return ""
  if libs.len > 1:
    return &"""import std/[{libs.join(", ")}]"""
  else:
    return &"""import std/{libs[0]}"""

proc generateWrapperFileContent(
    wrappedApis: string, unwrappableAST: seq[PNode], typeDefs, apiNames: seq[string]
): string =
  let modulePath = relativeModulePath()
  var stdLibCpp, stdLibJs, stdLibNonJs: seq[string]

  if flagEnums.len > 0:
    stdLibJs.add("bitops")
    stdLibNonJs.add("sequtils")
  if anonymousTuplesNameToSig.len > 0:
    stdLibJs.add("jsffi")
    if useCppPairTuple:
      stdLibCpp.add(["macros", "strformat", "strutils"])

  let stdImportCpp =
    if stdLibCpp.len > 0:
      &"""when defined(cpp):
  {stdLibCpp.wrapImportStdLibs}"""
    else:
      ""

  let stdImportJs =
    if stdLibJs.len > 0 and stdLibNonJs.len > 0:
      &"""when defined(js):
  {stdLibJs.wrapImportStdLibs}
else:
  {stdLibNonJs.wrapImportStdLibs}"""
    elif stdLibJs.len > 0:
      &"""when defined(js):
  {stdLibJs.wrapImportStdLibs}"""
    elif stdLibNonJs.len > 0:
      &"""when not defined(js):
  {stdLibNonJs.wrapImportStdLibs}"""
    else:
      ""

  let importSection =
    [stdImportCpp, stdImportJs, &"import {modulePath}"].filterIt(it != "").join("\n")

  let q3 = "\"\"\""

  let helperPragma =
    &"""when defined(cpp):
  when defined(windows):
    {{.
      pragma: ffiexport,
      raises: [],
      exportcpp,
      codegenDecl: "__declspec(dllexport) $# $#$#"
    .}}
  else:
    {{.
      pragma: ffiexport,
      raises: [],
      exportcpp,
      codegenDecl: {q3}__attribute__((visibility("default"))) $# $#$#{q3}
    .}}
else:
  {{.pragma: ffiexport, raises: [], exportc, cdecl, dynlib.}}"""

  let vccCondImport =
    if containsStringRet and shouldUseVCCStr:
      &"""when defined(vcc):
  proc CoTaskMemAlloc(cb: int): cstring {{.cdecl, dynlib: "ole32.dll", importc.}}"""
    else:
      ""

  let (jsTupleTbl, tupleTbl) = handleAnonymousTuples(anonymousTuplesNameToSig)
  let cppDefs = getCppDefs(unwrappableAST, jsTupleTbl, tupleTbl)
  let commonDefs = getCommonDefs(returnArrayTbl)

  # extern "C" is hardcoded for NimMain for cpp dynamic lib compilation, so workaround applied.
  let nimMainStr =
    &"""when defined(cpp):
  proc NimMain*() {{.raises: [], exportcpp, cdecl, dynlib, importc.}}
else:
  proc NimMain*() {{.ffiexport, importc.}}"""

  let startingParts = [
      importSection, helperPragma, vccCondImport, cppDefs, commonDefs, nimMainStr
    ]
    .filterIt(it != "")
    .join("\n\n")

  var exportedApiNames = &"""{{ {apiNames.join(", ")} }}"""
  if exportedApiNames.len > (80 - 8):
    exportedApiNames =
      &"""
{{
  {apiNames.join(",\n  ")}
}}"""

  let typeDefPart =
    if typeDefs.len > 0:
      &"""{"\n" & typeDefs.join("\n\n")}"""
    else:
      ""
  let exportPart =
    if apiNames.len > 0:
      &"""export {exportedApiNames};"""
    else:
      ""
  let jsPart = [typeDefPart, exportPart].filterIt(it != "").join("\n\n")
  let endingParts =
    if jsPart != "":
      &"""when defined(js):
  {{.
    emit: {q3}
{jsPart}
{q3}
  .}}"""
    else:
      ""

  result =
    [startingParts, wrappedApis, endingParts].filterIt(it != "").join("\n\n") & "\n"

func translateEnum(jsLangGen: BaseLangGen, node: PNode): (BaseLangGen, string) =
  let enumName = node.itemName
  jsLangGen.storeNamedType(enumName, NamedTypeCategory.enumType)
  let enumValsParent = node[2]
  var enumVals: seq[string]
  var incVal = 0
  for i in 1 ..< enumValsParent.safeLen:
    let (enumValName, enumValVal) = enumValsParent[i].enumNameValue
    let enumValValue =
      if enumValVal.isSome:
        enumValVal.unsafeGet
      else:
        if i != 1:
          incVal + 1
        else:
          i - 1
    incVal = enumValValue

    let val =
      &"""
{enumValName.capitalizeAscii}: {enumValValue},"""
    enumVals.add(val)
  let trResult =
    &"""
const {enumName} = {{
  {enumVals.join("\n  ")}
}};"""
  result = (jsLangGen, trResult)

func translateContainer(jsLangGen: BaseLangGen, node: PNode): (BaseLangGen, string) =
  let containerType = node[2][0].ident.s
  let memberType = node[2][1].ident.s
  case containerType
  of "set":
    jsLangGen.ignoreApiList.add(node.itemName)
    if jsLangGen.typeCategory(memberType) == NamedTypeCategory.enumType:
      jsLangGen.flagEnums.add(memberType)
      result = (jsLangGen, "")
    else:
      result = (jsLangGen, "Api not supported: set")
  else:
    result = (jsLangGen, "Cannot translate Api")

func translateType(jsLangGen: BaseLangGen, node: PNode): (BaseLangGen, string) =
  case node.subType
  of nkEnumTy:
    result = jsLangGen.translateEnum(node)
  of nkBracketExpr:
    result = jsLangGen.translateContainer(node)
  else:
    result = (jsLangGen, "Cannot translate Api")

func convertEnumToEnumFlag(enumBody: string): string =
  let enumBodyLines = enumBody.splitLines
  let itemLines = enumBodyLines[1 .. ^2]
  # add NONE enum item
  let spaceCount =
    itemLines[0].len - itemLines[0].strip(trailing = false, chars = {' '}).len
  let noneLine = " ".repeat(spaceCount) & "None: 0,"
  var flagLines: seq[string] = @[noneLine]
  for i in 0 ..< itemLines.len:
    let enumVal = &"1 << {i},"
    var item = itemLines[i]
    item = item[0 .. item.rfind(" ")] & enumVal
    flagLines.add(item)
  result = concat(@[enumBodyLines[0]], flagLines, @[enumBodyLines[^1]]).join("\n")

func handleEnumFlags(
    jsLangGen: BaseLangGen, jsTypes: OrderedTable[string, string]
): OrderedTable[string, string] =
  if jsLangGen.flagEnums.len == 0:
    return jsTypes

  result = jsTypes
  for flagEnum in jsLangGen.flagEnums:
    if flagEnum notin jsTypes:
      # echo &"Error!!! {flagEnum} not found in JS Api keys"
      continue
    let flagEnumBody = result[flagEnum].convertEnumToEnumFlag()
    result[flagEnum] = flagEnumBody

func typeDefinitions(jsBaseLangGen: BaseLangGen, apis: seq[PNode]): seq[string] =
  var jsLangGen = jsBaseLangGen
  var jsTypes: OrderedTable[string, string]
  var typeDefin = ""
  for api in apis:
    let typeName = api.itemName
    case api.kind
    of nkTypeDef:
      (jsLangGen, typeDefin) = jsLangGen.translateType(api)
      jsTypes[typeName] = typeDefin
    else:
      jsTypes[typeName] = "Cannot translate Api"
  jsTypes = jsLangGen.handleEnumFlags(jsTypes)
  jsTypes = collect(initOrderedTable):
    for k, v in jsTypes.pairs:
      if v != "":
        {k: v}
  result = jsTypes.values.toseq

proc generateWrapperFile*(
    wrappedApis: string, wrapperName: string, wrappableAST, unwrappableAST: seq[PNode]
): Path =
  ## Generates wrapper file in `bindingDir` with `wrapperName`.
  ## Returns wrapper file path.
  let fileName = wrapperName.Path.addFileExt("nim")
  if not bindingDirPath.dirExists:
    try:
      bindingDirPath.createDir()
    except:
      let exceptionMsg = getCurrentExceptionMsg()
      styledEcho fgRed,
        "Error: Failed to create binding directory. Reason: ", exceptionMsg
      return
  let filePath = bindingDirPath / fileName

  let jsLangGen = BaseLangGen()
  let typeDefs = jsLangGen.typeDefinitions(unwrappableAST)
  let apiNames = concat(unwrappableAST, wrappableAST).map(x => x.itemName).filter(
      x => x notin jsLangGen.ignoreApiList
    )
  let fileContent =
    generateWrapperFileContent(wrappedApis, unwrappableAST, typeDefs, apiNames)
  if showVerboseOutput:
    styledEcho fgYellow, "Wrapper File Content:"
    echo fileContent
  filePath.string.writeFile(fileContent)
  return filePath

proc generateBindableModule*(bindingDir: Path, wrapperName: string) =
  let moduleFileName = moduleName.Path.addFileExt("nim")
  let moduleFilePath = bindingDir / moduleFileName
    # assume the directory already exists, because wrapper file has been created.
  let content =
    &"""
include {wrapperName}
"""
  moduleFilePath.string.writeFile(content)
