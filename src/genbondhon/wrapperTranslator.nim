# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

import std/[options, sequtils, strformat, strutils, sugar, tables, terminal]
import compiler/[ast, astalgo]
import convertutil, currentconfig, store, util

func replaceType(nimType: string): string =
  nimAndCompatTypeTbl.getOrDefault(nimType, nimType)

func toCLikeType(compatType: string): string =
  if compatType == "cstring":
    "string"
  else:
    nimCompatToCTypeTbl.getOrDefault(compatType, compatType)

proc convertType(
    code: string,
    origType: string,
    convertDirection: ConvertDirection,
    isFlagEnum: bool = false,
): string =
  let oType =
    if isFlagEnum:
      flagEnumSets[origType]
    else:
      origType
  convertNimAndCompatType(oType, code, isFlagEnum, convertDirection)

proc getRegAnonymousTupleType(node: PNode): string =
  ## get registered anonymous tuple type name matching the signature if available
  ## or create, register and return new anonymous tuple type name
  let memberTypes = node.sons.map(x => x.ident.s.replaceType)
  let signature = memberTypes.join(",")
  if signature in anonymousTuplesSigToName:
    return anonymousTuplesSigToName[signature]
  var isHomogenous = true
  let firstType = memberTypes[0]
  for i in 1 ..< memberTypes.len:
    if memberTypes[i] != firstType:
      isHomogenous = false
      break
  if isHomogenous:
    result = &"{firstType.toCLikeType.capitalizeAscii}{memberTypes.len}Tuple"
  else:
    result = memberTypes[0].toCLikeType.capitalizeAscii
    var count = 1
    for i in 1 ..< memberTypes.len:
      if memberTypes[i - 1] == memberTypes[i]:
        count = count + 1
        if count > 2:
          let numIndex = result.rfind($(count - 1))
          result = result[0 ..< numIndex] & $count
        else:
          result = result & $count
      else:
        count = 1
        result = result & memberTypes[i].toCLikeType.capitalizeAscii
    result = result & "Tuple"
  anonymousTuplesSigToName[signature] = result
  anonymousTuplesNameToSig[result] = signature

func convertProcParamTypeForCppCompilation(
    paramType: string, namedTypeTbl: Table[string, NamedTypeCategory]
): string =
  if paramType == "cstring":
    result = "ConstCString"
  elif paramType.startsWith("array") and paramType.endsWith("cstring]"):
    result = paramType.replace("cstring", "ConstCString")
  elif namedTypeTbl.getOrDefault(paramType, NamedTypeCategory.noneType) ==
      NamedTypeCategory.enumType:
    result = paramType & "WrapEnum"
  else:
    result = paramType

func handleAnonymousTuplesVccStr(
    strTypeIndices: seq[int], valNames: seq[string]
): string =
  if strTypeIndices.len == 1:
    result =
      &"""
    let nimstr = {valNames[strTypeIndices[0]]}
    let cstr = CoTaskMemAlloc(nimstr.len + 1)
    {{.emit: ["strcpy(", cstr, ", ", nimstr.cstring, ");"].}}"""
  else:
    for index in strTypeIndices:
      result.add(
        &"""
    let nimstr{index+1} = {valNames[index]}
    let cstr{index+1} = CoTaskMemAlloc(nimstr{index+1}.len + 1)
    {{.emit: ["strcpy(", cstr{index+1}, ", ", nimstr{index+1}.cstring, ");"].}}"""
      )

proc translateProc(node: PNode): string =
  let procName = node.itemName
  let paramNode = procParamNode(node)
  if paramNode.isNone:
    styledEcho fgRed, "Error!!! FormalParamNode missing!"
  let formalParamNode = paramNode.get()
  var trParamList, callableParamList, callableParamListJs, flagNameListJs =
    newSeq[string]()
  var hasFlagEnum = false
  var needJsFuncCall = false
  var stringArrays: Table[string, (string, string)] # nimArryName: (paramName, arrayLen)
  for i in 1 ..< formalParamNode.safeLen:
    var paramIsFlagEnum = false
    let paramNames = formalParamNode[i].paramNames
    let formalParamTypeNode = formalParamNode[i][formalParamNode[i].len - 2]
    let paramType =
      if formalParamTypeNode.kind == nkTupleConstr:
        formalParamTypeNode.getRegAnonymousTupleType()
      else:
        formalParamNode[i].paramType
    var trParamType = paramType.replaceType
    if paramType.contains("|"):
      let containerTypeInfo = paramType.split("|")
      case containerTypeInfo[0]
      of "array":
        trParamType =
          &"array[{containerTypeInfo[2]}, {containerTypeInfo[1].replaceType}]"
    trParamType = convertProcParamTypeForCppCompilation(trParamType, namedTypes)
    if flagEnums.contains(paramType):
      hasFlagEnum = true
      paramIsFlagEnum = true
      var procTable = flagEnumRevrsLookupTbl.mgetOrPut(procName)
      for paramName in paramNames:
        procTable[paramName] = paramType
      flagEnumRevrsLookupTbl[procName] = procTable
    let trParam = &"""{paramNames.join(", ")}: {trParamType}"""
    trParamList.add(trParam)
    var valNames: seq[string]
    var tupleMemberTypes: seq[string]
    if anonymousTuplesNameToSig.contains(paramType):
      tupleMemberTypes = anonymousTuplesNameToSig[paramType].split(",")
      valNames = generateValNames(tupleMemberTypes.len)
    for paramName in paramNames:
      let paramNameCopy = paramName
      let callableParam =
        if anonymousTuplesNameToSig.contains(paramType):
          &"""({valNames.zip(tupleMemberTypes).map(x => convertType(paramNameCopy & "." & x[0], x[1], ConvertDirection.fromC, flagEnums.contains(x[1]))).join(", ")})"""
        elif paramType.contains("|"):
          # container type
          let containerTypeInfo = paramType.split("|")
          let containerTypeNim =
            if containerTypeInfo.len == 3:
              "$#[$#, $#]" %
                [containerTypeInfo[0], containerTypeInfo[2], containerTypeInfo[1]]
            else:
              "$#[$#]" % [containerTypeInfo[0], containerTypeInfo[1]]
          if containerTypeInfo[0] == "array" and containerTypeInfo[1] == "string":
            let nimArrayName = paramName & "NimArray"
            stringArrays[nimArrayName] = (paramName, containerTypeInfo[2])
            &"""{nimArrayName}"""
          else:
            &"""cast[{containerTypeNim}]({paramName})"""
        else:
          &"{paramName.convertType(paramType.replaceType, ConvertDirection.fromC, flagEnums.contains(paramType))}"
      if paramIsFlagEnum:
        if callableParamListJs.len == 0:
          callableParamListJs = callableParamList
        let callableParamJs = paramName & "Flag"
        flagNameListJs.add(callableParamJs)
        callableParamListJs.add(callableParamJs)
      elif anonymousTuplesNameToSig.contains(paramType):
        needJsFuncCall = true
        if callableParamListJs.len == 0:
          callableParamListJs = callableParamList
        let callableParamJs = (0 ..< tupleMemberTypes.len).toSeq
          .zip(tupleMemberTypes)
          .map(
            x =>
              convertType(
                "$#[$#].to($#)" % [paramNameCopy, $x[0], x[1]],
                x[1],
                ConvertDirection.fromC,
                flagEnums.contains(x[1]),
              )
          )
          .join(", ")
        callableParamListJs.add("($#)".format(callableParamJs))
      else:
        callableParamListJs.add(callableParam)
      callableParamList.add(callableParam)
  let origRetType =
    case formalParamNode[0].kind
    of nkEmpty:
      ""
    of nkTupleConstr:
      formalParamNode[0].getRegAnonymousTupleType()
    else:
      formalParamNode[0].paramType
  if origRetType == "string" or (
    anonymousTuplesNameToSig.contains(origRetType) and
    anonymousTuplesNameToSig[origRetType].contains("cstring")
  ):
    containsStringRet = true
  var retType = origRetType
  if origRetType.contains("|"):
    let containerTypeInfo = origRetType.split("|")
    case containerTypeInfo[0]
    of "array":
      let memberType = containerTypeInfo[1]
      let size = containerTypeInfo[2]
      let retArrType = &"{memberType.capitalizeAscii}{size}Array"
      returnArrayTbl[retArrType] = (memberType.replaceType, size)
      retType = retArrType
  if flagEnums.contains(origRetType):
    hasFlagEnum = true
    retType = "int"
    var procTable = flagEnumRevrsLookupTbl.mgetOrPut(procName)
    procTable[retTypeLookupKey] = origRetType
    flagEnumRevrsLookupTbl[procName] = procTable
  let retTypePart =
    if retType == "":
      ""
    else:
      &""": {retType.replaceType}"""
  let procCallNormal = &"""{moduleName}.{procName}({callableParamList.join(", ")})"""
  let procCallJs = &"""{moduleName}.{procName}({callableParamListJs.join(", ")})"""
  let procCallStmt =
    if needJsFuncCall:
      &"""when defined(js):
    {procCallJs}
  else:
    {procCallNormal}"""
    else:
      procCallNormal
  var valNames: seq[string]
  var tupleMemberTypes: seq[string]
  var strTypeIndices: seq[int]
  if anonymousTuplesNameToSig.contains(retType):
    tupleMemberTypes = anonymousTuplesNameToSig[retType].split(",")
    valNames = generateValNames(tupleMemberTypes.len)
    strTypeIndices = (0 ..< tupleMemberTypes.len)
      .mapIt(if tupleMemberTypes[it] == "cstring": it else: -1)
      .filterIt(it != -1)
  var retBody =
    if retType == "":
      procCallStmt
    elif anonymousTuplesNameToSig.contains(retType):
      # &"a" & (if shouldUseVCCStr and strTypeIndices.len > 0: &"b"
      # else: &"c") & &"d"
      &"""let ({valNames.join(", ")}) = {(if needJsFuncCall: "\n    " & procCallStmt.replace("\n", "\n  ") else: procCallStmt)}
  when defined(cpp):
    return {(if tupleMemberTypes.len == 2: "makePair" else: "makeTuple")}({valNames.zip(tupleMemberTypes).map(x => (if x[1] == "cstring": "cast[ConstCString]($#)" else: "$#") % [x[0].convertType(x[1].replaceType, ConvertDirection.toC, flagEnums.contains(x[1]))]).join(", ")})
  elif defined(js):
    return @[{valNames.zip(tupleMemberTypes).map(x => "$#.toJs" % [x[0].convertType(x[1].replaceType, ConvertDirection.toC, flagEnums.contains(x[1]))]).join(", ")}]""" &
      (
        if shouldUseVCCStr and strTypeIndices.len > 0:
          &"""

  elif defined(vcc):
{handleAnonymousTuplesVccStr(strTypeIndices, valNames)}
    return {retType}(
      {(0..<valNames.len).toSeq.zip(tupleMemberTypes).map(x =>
        valNames[x[0]] & ": " &
        (if strTypeIndices.contains(x[0]):
          (if strTypeIndices.len == 1: "cstr" else: "cstr" & $strTypeIndices[x[0]])
        else: valNames[x[0]].convertType(x[1].replaceType, ConvertDirection.toC, flagEnums.contains(x[1]))
        )
      ).join(", ")}
    )"""
        else: ""
      ) &
        &"""

  else:
    return {origRetType}({valNames.zip(tupleMemberTypes).map(x => "$#: $#" % [x[0], x[0].convertType(x[1].replaceType, ConvertDirection.toC, flagEnums.contains(x[1]))]).join(", ")})"""
    elif returnArrayTbl.contains(retType):
      let (memberType, size) = returnArrayTbl[retType]
      let procCallCapture =
        if needJsFuncCall:
          &"""var retArr: array[{size}, {memberType.replaceType}]
  when defined(js):
    retArr = {procCallJs}
  else:
    retArr = {procCallNormal}"""
        else:
          &"""let retArr = {procCallNormal}"""
      &"""{procCallCapture}
  var c_retArr: array[{size}, {memberType}]
  for i in 0 ..< {size}:
    c_retArr[i] = {"retArr[i]".convertType(memberType.replaceType, ConvertDirection.toC)}
  when defined(js):
    return c_retArr
  else:
    return {retType}(values: c_retArr)"""
    else:
      let normalRet =
        &"return {procCallNormal.convertType(origRetType, ConvertDirection.toC, flagEnums.contains(origRetType))}"
      if needJsFuncCall:
        &"""when defined(js):
    return {procCallJs}
  else:
    {normalRet}"""
      else:
        &"{normalRet}"
  if shouldUseVCCStr and retType == "string":
    retBody =
      &"""when defined(vcc):
    let nimstr = {procCallNormal}
    let cstr = CoTaskMemAlloc(nimstr.len + 1)
    {{.emit: ["strcpy(", cstr, ", ", nimstr.cstring, ");"].}}
    return cstr""" &
      (
        if needJsFuncCall: "\n" & retBody.replace("when", "elif")
        else:
        &"""

  else:
    {retBody}"""
      )

  if stringArrays.len > 0:
    var arrays: seq[string]
    for nimArray, arrayInfo in stringArrays:
      let (paramName, arrayLen) = arrayInfo
      let arrayLoop =
        &"""var {nimArray}: array[{arrayLen}, string]
  for i in 0 ..< {arrayLen}:
    {nimArray}[i] = {(paramName & "[i]").convertType("cstring", ConvertDirection.fromC, false)}"""
      arrays.add(arrayLoop)
    retBody =
      &"""{arrays.join("\n")}
  {retBody}"""
  # TODO: Refactor flagLines for js to work with other js handling codes (tuple params, along with
  # other return types, e.g. tuple param, flag param, return array)
  if hasFlagEnum:
    var flagLines: seq[string]
    for flag in flagNameListJs:
      var paramName = flag
      paramName.removeSuffix("Flag")
      let paramType = flagEnumRevrsLookupTbl[procName][paramName]
      let flagConvLine =
        &"""
    let {flag} = {paramName}.int.fastLog2.{paramType}"""
      flagLines.add(flagConvLine)
    var retLineJs = procCallJs.convertType(origRetType, ConvertDirection.toC)
    if retType != "":
      retLineJs =
        if flagEnums.contains(origRetType):
          &"return 1 shl {retLineJs}.int"
        else:
          &"return {retLineJs}"
    let jsBody =
      if flagLines.len > 0:
        &"""{flagLines.join("\n")}
    {retLineJs}"""
      else:
        &"""
    {retLineJs}"""
    retBody =
      &"""when defined(js):
{jsBody}""" & (
        if retBody.contains("when"): "\n  " & retBody.replace("when", "elif")
        else:
        &"""

  else:
    {retBody}"""
      )
  result =
    &"""
proc {procName}*({trParamList.join(", ")}){retTypePart} {{.ffiexport.}} =
  {retBody}"""

proc wrapApi(api: PNode): string =
  case api.kind
  of nkProcDef, nkFuncDef, nkMethodDef:
    result = translateProc(api)
  else:
    result = "Cannot wrap api"

proc generateWrapperApi(wrappableAST: seq[PNode]): string =
  var trApis = newSeq[string]()
  for api in wrappableAST:
    let wrappedApi = wrapApi(api)
    trApis.add(wrappedApi)
  result =
    &"""
{trApis.join("\n\n")}"""

proc preprocessTypes(node: PNode) =
  case node.subType
  of nkEnumTy:
    namedTypes[node.itemName] = NamedTypeCategory.enumType
    containsEnum = true
  of nkBracketExpr:
    let containerType = node[2][0].ident.s
    let memberType = node[2][1].ident.s
    if containerType == "set":
      namedTypes[node.itemName] = NamedTypeCategory.setType
      if namedTypes.getOrDefault(memberType, NamedTypeCategory.noneType) ==
          NamedTypeCategory.enumType:
        flagEnums.add(memberType)
        flagEnumSets[memberType] = node.itemName
  else:
    discard

proc separateWrappableAST(publicAST: seq[PNode]): (seq[PNode], seq[PNode]) =
  ## separate public AST into wrappable and unwrappable ASTs
  var wrappableAST, unwrappableAST: seq[PNode]
  for node in publicAST:
    case node.kind
    of nkTypeDef:
      node.preprocessTypes()
      unwrappableAST.add(node)
    of nkProcDef, nkFuncDef, nkMethodDef:
      wrappableAST.add(node)
    else:
      if showVerboseOutput:
        styledEcho fgYellow, "Unhandled AST: $#".format(node.kind)
  return (wrappableAST, unwrappableAST)

proc translateToCompatibleWrapperApi*(
    publicAST: seq[PNode]
): (string, seq[PNode], seq[PNode]) =
  let (wrappableAST, unwrappableAST) = separateWrappableAST(publicAST)
  if showVerboseOutput:
    styledEcho fgYellow, "Unwrappable AST:"
    for node in unwrappableAST:
      echo treeToYaml(configRef, node)
  let apiContent = generateWrapperApi(wrappableAST)
  if showVerboseOutput:
    styledEcho fgYellow, "Wrapped Apis:"
    echo apiContent
  return (apiContent, wrappableAST, unwrappableAST)
