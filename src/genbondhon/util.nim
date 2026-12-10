# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

import std/[math, options, sequtils, strutils, sugar, tables]
import compiler/ast
import convertutil

func subType*(node: PNode): TNodeKind =
  ## get actual type from TypeDef node
  ## Note: node needs to be TypeDef type node
  node[2].kind

func itemName*(node: PNode): string =
  ## get identifier name from node
  var itemNode = node[0]
  if itemNode.kind == nkPragmaExpr:
    itemNode = itemNode[0]
  if itemNode.kind == nkPostfix:
    itemNode = itemNode[1]
  return itemNode.ident.s

func enumNameValue*(node: PNode): (string, Option[int]) =
  ## get enum item name & value pair
  ## Note: node needs to be a non empty children of enum type (`nkEnumTy`)
  case node.kind
  of nkEnumFieldDef:
    result = (node[0].ident.s, some(node[1].intVal.int))
  of nkIdent:
    result = (node.ident.s, none(int))
  else:
    result = ("error: unexpeceted node", none(int))

func procParamNode*(node: PNode): Option[PNode] =
  ## get `nkFormalParams` node from `node`
  for i in countdown(node.safeLen - 1, 0):
    if node[i].kind == nkFormalParams:
      return some(node[i])
  return none(PNode)

func paramNames*(node: PNode): seq[string] =
  ## get paramName seq from `procParamNode`
  ## Note: node needs to be formal param node type
  for i in 0 ..< node.safeLen - 2:
    result.add(node[i].ident.s)

func paramName*(node: PNode): string =
  node[0].ident.s

func containerParamType(node: PNode): string =
  ## get container type details from `nkBracketExpr`
  ## Note: node needs to be nkBracketExpr node type
  let containerType = node[0].ident.s
  var memberType: string
  var size: string
  case containerType
  of "array":
    size = $node[1].intVal
    memberType = node[2].ident.s
  result = "$#|$#|$#" % [containerType, memberType, size]

func getParamType(node: PNode): string =
  ## get paramType from `nkBracketExpr` or `nkIdent` node
  if node.kind == nkBracketExpr:
    result = node.containerParamType
  else:
    result = node.ident.s

func paramType*(node: PNode): string =
  ## get paramType from node
  if node.kind == nkIdentDefs:
    result = getParamType(node[node.len - 2])
  else:
    result = getParamType(node)

func returnTypeContainsType(retTypeNode: PNode, reqType: string): bool =
  if retTypeNode.kind != nkEmpty and retTypeNode.ident.s == reqType: true else: false

func paramListContainsType(paramList: seq[PNode], reqType: string): bool =
  paramList.anyIt(it.paramType == reqType)

func containsType*(apis: seq[PNode], reqType: string): bool =
  for i in 0 ..< apis.len:
    let api = apis[i]
    if api.procParamNode.isNone:
      continue
    let formalParamNode = api.procParamNode.get()
    let retTypeNode = formalParamNode[0]
    if retTypeNode.returnTypeContainsType(reqType):
      return true
    if formalParamNode.safeLen == 1:
      continue
    let paramList = collect:
      for i in 1 ..< formalParamNode.safeLen:
        formalParamNode[i]
    if paramList.paramListContainsType(reqType):
      return true
  return false

func checkRestoreFlagEnumType*(
    paramName: string, paramType: string, flagLookupTbl: Table[string, string]
): string =
  flagLookupTbl.getOrDefault(paramName, paramType)

func generateValNames*(count: int): seq[string] =
  for i in 1 .. count:
    result.add("val" & $i)

func revertParamTypeToNimNativeType*(
    paramType: string, namedTypeTbl: Table[string, NamedTypeCategory]
): string =
  if paramType == "ConstCString":
    result = "cstring"
  elif paramType.startsWith("array|ConstCString"):
    result = paramType.replace("ConstCString", "cstring")
  elif paramType.endsWith("WrapEnum"):
    var vParamType = paramType
    vParamType.removeSuffix("WrapEnum")
    if namedTypeTbl.getOrDefault(vParamType, NamedTypeCategory.noneType) ==
        NamedTypeCategory.enumType:
      result = vParamType
    else:
      result = paramType
  else:
    result = paramType
