# SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
#
# SPDX-License-Identifier: MIT

import std/[options, os, paths, sequtils, strformat, strutils, sugar, tables, terminal]
import base
import compiler/ast
import ../[convertutil, currentconfig, store, util]

const androidAbiArchArray = [
  (arch: "arm64", abi: "arm64-v8a", target: "aarch64"),
  (arch: "arm", abi: "armeabi-v7a", target: "armv7a"),
  (arch: "i386", abi: "x86", target: "i686"),
  (arch: "amd64", abi: "x86_64", target: "x86_64"),
]

type KotlinLangGen = ref object of BaseLangGen
  cppModuleDir: Path
  cppLangDir: Path
  wrapperFileName: Path
  jvmPackageName: string
  headerFileName: Path
  enumValueTypes: Table[string, string]
  importForFlagEnums: bool
  genericTupleMarks: array[1 .. 26, bool] # limit generic params count to 26
  containsStrArray: bool

proc newKotlinLangGen*(bindingDir: Path, jvmPkgName: string): KotlinLangGen =
  ## `KotlinLangGen` constructor
  result = KotlinLangGen(
    langDir: bindingDir / "Kotlin".Path,
    cppModuleDir: bindingDir / "Kotlin".Path / "cpp".Path,
    cppLangDir: bindingDir / "C++".Path,
    wrapperFileName: moduleName.capitalizeAscii.Path.addFileExt("kt"),
    jvmPackageName: jvmPkgName,
    headerFileName: moduleName.Path.addFileExt("hpp"),
  )
  initBaseLangGen(result)

func replaceTypeJNI(nimJNIType: string): string =
  ## Replaces Nim Compat Types to JNI Types & vice versa
  nimCompatAndJNITypeTbl.getOrDefault(nimJNIType, nimJNIType)

func replaceTypeC(nimCType: string): string =
  ## Replaces Nim Compat Types to C Types
  nimCompatToCTypeTbl.getOrDefault(nimCType, nimCType)

func convertTypeJNI(
    code: string,
    origType: string,
    namedTypeCategory: NamedTypeCategory = NamedTypeCategory.noneType,
): string =
  convertNimAndJNIType(origType, code, namedTypeCategory)

proc copyCppHeader(self: KotlinLangGen) =
  ## Copies C++ Header from C++ Output
  let cppLangDirHeaderPath = self.cppLangDir / self.headerFileName
  self.ensureDir(self.cppModuleDir)
  cppLangDirHeaderPath.string.copyFileToDir(self.cppModuleDir.string)

func startLowerCase(s: string): string =
  if s.len == 0:
    return s
  let firstChar = s[0]
  if firstChar.isLowerAscii:
    return s
  let lowerChar = firstChar.toLowerAscii
  if s.len == 1:
    return $lowerChar
  let newString = lowerChar & s[1 ..^ 1]
  return newString

func wrapperFuncName(funcName: string): string =
  funcName.startLowerCase & "Val"

func jniFuncName(jvmPkgName: string, className: string, origFuncName: string): string =
  &"""Java_{jvmPkgName.replace(".", "_")}_{className.capitalizeAscii}_{origFuncName.startLowerCase}"""

func translateProcToJNI(
    self: KotlinLangGen,
    node: PNode,
    className: string,
    flagLookupTbl: Table[string, Table[string, string]],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): string =
  let funcName = node.itemName
  let hasFlagEnum = flagLookupTbl.contains(funcName)
  var wrFuncName = funcName
  let paramNode = procParamNode(node)
  var retType = "void"
  var trParamList = @["JNIEnv *env", "jobject thiz"]
  var callableParamList: seq[string]
  var jstringTbl: Table[string, string]
  var jenumTbl: Table[string, (string, string)]
  var tupleWithStringList: seq[string]
  var arrayList: seq[(string, string)]
  var strArrTbl: Table[string, string] # paramName: size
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
          paramType
      var trParamType = origParamType.replaceTypeJNI
      if self.typeCategory(origParamType) == NamedTypeCategory.enumType:
        trParamType = "jint" # Kotlin enum -> JNI jint
        wrFuncName = funcName.wrapperFuncName
      elif tupleNameSigTbl.contains(origParamType):
        trParamType = "jobject"
      for paramName in paramNames:
        var trParam = &"{trParamType} {paramName}"
        if origParamType.contains("|"):
          let containerTypeInfo = origParamType.split("|")
          case containerTypeInfo[0]
          of "array":
            let paramType = containerTypeInfo[1]
            arrayList.add((paramName, paramType))
            if paramType == "cstring":
              trParamType = "jobjectArray"
              self.containsStrArray = true
              strArrTbl[paramName] = containerTypeInfo[2]
            else:
              trParamType = paramType.replaceTypeJNI & "Array"
            trParam = &"{trParamType} {paramName}"
            var callableParam = "c_" & paramName
            if paramType == "cstring":
              callableParam = callableParam & ".data"
            callableParamList.add(callableParam)
        trParamList.add(trParam)
        if trParamType == "jstring":
          jstringTbl[paramName] = "c_" & paramName
          callableParamList.add(jstringTbl[paramName])
        elif self.typeCategory(origParamType) == NamedTypeCategory.enumType:
          jenumTbl[paramName] = ("c_" & paramName, origParamType)
          callableParamList.add(jenumTbl[paramName][0])
        elif tupleNameSigTbl.contains(origParamType):
          let memberTypes = tupleNameSigTbl[origParamType].split(",")
          if memberTypes.contains("cstring"):
            tupleWithStringList.add(tupleNameSigTbl[origParamType])
          let createTupleFunc =
            case memberTypes.len
            of 2: "createCppPairPrimitive"
            else: "createCppTuplePrimitive"
          var callableTupleParams = &"env, {paramName}"
          if memberTypes.len > 2:
            var tupleParamNames = @["first", "second", "third"]
            if memberTypes.len > 3:
              tupleParamNames =
                tupleParamNames & (4 .. memberTypes.len).toSeq.mapIt("item" & $it).toSeq
            let tupleParamArray =
              &"""{{ {tupleParamNames.mapIt("\"$#\"" % it).join(", ")} }}"""
            callableTupleParams = &"""{callableTupleParams}, {tupleParamArray}"""
          let callableTuple =
            &"""{createTupleFunc}<{memberTypes.mapIt(it.replaceTypeJNI).join(", ")}>({callableTupleParams})"""
          callableParamList.add(callableTuple)
        elif callableParamList.len > 0 and
            callableParamList[^1].startsWith("c_" & paramName):
          continue
        else:
          let callableParam = paramName.convertTypeJNI(trParamType)
          callableParamList.add(callableParam)
    if formalParamNode[0].kind != nkEmpty:
      retType = formalParamNode[0].paramType
  let origRetType =
    if hasFlagEnum:
      checkRestoreFlagEnumType(retTypeLookupKey, retType, flagLookupTbl[funcName])
    elif tupleNameSigTbl.contains(retType):
      "jobject"
    elif retArrTbl.contains(retType):
      "$#Array" % retArrTbl[retType][0].replaceTypeJni
    else:
      retType
  var trRetType = origRetType
  if self.typeCategory(origRetType) == NamedTypeCategory.enumType:
    trRetType = "cint" # Kotlin enum -> nim cint -> JNI jint
    if not wrFuncName.contains("Val"):
      wrFuncName = funcName.wrapperFuncName
  let procCallStmt =
    if tupleWithStringList.len == 0:
      &"""{funcName}({callableParamList.join(", ")})"""
    else:
      let tupleCalls =
        callableParamList.filterIt(it.contains("createCppTuplePrimitive"))
      var tupleCallList: seq[string] = (0 ..< tupleCalls.len).toSeq.mapIt(
        block:
          let cppData =
            if tupleCalls.len > 1:
              &"cpp_data{$it}"
            else:
              "cpp_data"
          let memberTypes = tupleWithStringList[it].split(",")
          &"""std::tuple(
            {(0..<memberTypes.len).toSeq.zip(memberTypes).mapIt(
              block:
                if it[1] == "cstring":
                  "std::get<$#>($#).c_str()" % [$it[0], cppData]
                else:
                  "std::get<$#>($#)" % [$it[0], cppData]
            ).join(",\n" & " ".repeat(12))}
        )"""
      )
      let updCallParamList = callableParamList.mapIt(
        block:
          if it.contains("createCppTuplePrimitive"):
            tupleCallList.pop()
          else:
            it
      )
      &"""{funcName}(
        {updCallParamList.join(", ")}
    )"""
  var retLine = ""
  var preCallLines, postCallLines: seq[string]
  if jstringTbl.len > 0:
    for key, value in jstringTbl:
      let getStrCode = &"const char* {value} = env->GetStringUTFChars({key}, nullptr);"
      preCallLines.add(getStrCode)
      let releaseStrCode = &"env->ReleaseStringUTFChars({key}, {value});"
      postCallLines.add(releaseStrCode)
  if jenumTbl.len > 0:
    for key, value in jenumTbl:
      let getEnumCode =
        &"""auto {value[0]} = static_cast<{value[1]}>({key.convertTypeJNI("jint")});"""
      preCallLines.add(getEnumCode)
  if tupleWithStringList.len > 0:
    let tupleCalls = callableParamList.filterIt(it.contains("createCppTuplePrimitive"))
    if tupleCalls.len == 1:
      let tupleCall = tupleCalls[0]
      let cppLine = &"auto cpp_data = {tupleCall};"
      preCallLines.add(cppLine)
    else:
      for i, tupleCall in tupleCalls:
        let cppLine = &"auto cpp_data{i} = {tupleCall};"
        preCallLines.add(cppLine)
  if tupleNameSigTbl.contains(retType):
    let memberTypes = tupleNameSigTbl[retType].split(",")
    let memberLen = memberTypes.len
    let createTupleFunc =
      case memberLen
      of 2:
        "createKotlinPairPrimitive"
      of 3:
        "createKotlinTriplePrimitive"
      else:
        &"""createKotlinTuple<{memberTypes.mapIt(nimCompatToCTypeTbl.getOrDefault(it, it)).join(", ")}>"""
    var retTupleParams = "env, data"
    let q1 = "\""
    if memberLen > 3:
      retTupleParams = &"""{retTupleParams}, "Generic{memberLen}Tuple{q1}"""
    retLine = &"return {createTupleFunc}({retTupleParams});"
  if arrayList.len > 0:
    for (paramName, paramType) in arrayList:
      let jParamName = "c_" & paramName
      let getArrayCode =
        if paramType == "cstring":
          &"JniStringArray<{strArrTbl[paramName]}> {jParamName}(env, {paramName});"
        else:
          &"""auto {jParamName} = env->Get{paramType.replaceTypeC.capitalizeAscii}ArrayElements({paramName}, nullptr);"""
      preCallLines.add(getArrayCode)
      if paramType != "cstring":
        let releaseArrayCode =
          &"""env->Release{paramType.replaceTypeC.capitalizeAscii}ArrayElements({paramName}, {jParamName}, JNI_ABORT);"""
        postCallLines.add(releaseArrayCode)
  if retArrTbl.contains(retType):
    let (arrType, size) = retArrTbl[retType]
    let sizeConst = &"jsize size = {size};"
    preCallLines.insert(sizeConst, 0)
    let arrSetup =
      &"""{trRetType} dataArr = env->New{arrType.replaceTypeC.capitalizeAscii}Array(size);
    env->Set{arrType.replaceTypeC.capitalizeAscii}ArrayRegion(dataArr, 0, size, data.values);"""
    postCallLines.add(arrSetup)
    retLine = "return dataArr;"

  var procCallLine = &"{procCallStmt};"
  if origRetType != "void":
    if retLine == "":
      if postCallLines.len > 0:
        procCallLine = &"auto data = {procCallStmt};"
        retLine =
          &"""return {"data".convertTypeJNI(trRetType, self.typeCategory(trRetType))};"""
      else:
        procCallLine = ""
        retLine =
          &"return {procCallStmt.convertTypeJNI(trRetType, self.typeCategory(trRetType))};"
    else:
      procCallLine = &"auto data = {procCallStmt};"
  let retBody = [
      preCallLines.join("\n    "), procCallLine, postCallLines.join("\n    "), retLine
    ]
    .filterIt(it != "")
    .join("\n    ")

  result =
    &"""
extern "C"
JNIEXPORT {trRetType.replaceTypeJNI} JNICALL
{jniFuncName(self.jvmPackageName, className, wrFuncName)}({trParamList.join(", ")}) {{
    {retBody}
}}"""

func translateApiToJNI(
    self: KotlinLangGen,
    api: PNode,
    className: string,
    flagTbl: Table[string, Table[string, string]],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): string =
  case api.kind
  of nkTypeDef:
    result = "" # C/C++ header has the definition
  of nkProcDef, nkFuncDef, nkMethodDef:
    result = self.translateProcToJNI(
      api, className, flagTbl, namedTypeTbl, tupleNameSigTbl, retArrTbl
    )
  else:
    result = "Cannot translate Api to JNI"

proc generateJNIWrapperContent(
    self: KotlinLangGen, bindingAST: seq[PNode], className: string
): string =
  var jniApis: seq[string]
  for api in bindingAST:
    let trApi = self.translateApiToJNI(
      api, className, flagEnumRevrsLookupTbl, namedTypes, anonymousTuplesNameToSig,
      returnArrayTbl,
    )
    if trApi != "":
      jniApis.add(trApi)
  let stringHeader = if useCppPairTuple: "#include <string>" else: ""
  let mapHeader = if useCppPairTuple: "#include <map>" else: ""
  let q1 = "\""
  let cppHeader = &"""#include "{self.headerFileName.string}{q1}"""
  let includePart = ["#include <jni.h>", stringHeader, mapHeader, cppHeader]
    .filterIt(it != "")
    .join("\n")

  let constPart =
    if useCppPairTuple:
      &"""std::map<std::string, std::string> typeSignMap = {{
    {{"Integer", "I"}},
    {{"Double", "D"}},
    {{"Boolean", "Z"}},
    {{"Long", "J"}},
    {{"Float", "F"}},
    {{"Character", "C"}}
}};"""
    else:
      ""
  let cppPairTupleTemplatePart =
    if useCppPairTuple:
      &"""template<typename JniT>
struct JniToCpp {{ using type = JniT; }};

template<> struct JniToCpp<jint>     {{ using type = int; }};
template<> struct JniToCpp<jdouble>  {{ using type = double; }};
template<> struct JniToCpp<jboolean> {{ using type = bool; }};
template<> struct JniToCpp<jlong>    {{ using type = long long; }};
template<> struct JniToCpp<jfloat>   {{ using type = float; }};
template<> struct JniToCpp<jstring>  {{ using type = std::string; }};
template<> struct JniToCpp<jchar>    {{ using type = char; }};

template<typename JniT>
using to_cpp_t = typename JniToCpp<JniT>::type;

template<typename T>
std::string getDataType() {{
    if constexpr (std::is_same_v<T, jint>) {{
        return "Integer";
    }} else if constexpr (std::is_same_v<T, jdouble>) {{
        return "Double";
    }} else if constexpr (std::is_same_v<T, jboolean>) {{
        return "Boolean";
    }} else if constexpr (std::is_same_v<T, jlong>) {{
        return "Long";
    }} else if constexpr (std::is_same_v<T, jfloat>) {{
        return "Float";
    }} else if constexpr (std::is_same_v<T, jchar>) {{
        return "Character";
    }} else {{
        return "Unsupported type";
    }}
}}

template<typename T>
jobject boxPrimitive(JNIEnv *env, T value) {{
    if constexpr(std::is_same_v<T, const char*>) {{
        return env->NewStringUTF(value);
    }}

    std::string dataType = getDataType<T>();
    std::string typeSign = typeSignMap[dataType];

    std::string className = "java/lang/" + dataType;
    std::string signature = "(" + typeSign + ")" + "L" + className + ";";
    jclass cls = env->FindClass(className.c_str());
    jmethodID valueOfMethod = env->GetStaticMethodID(cls, "valueOf", signature.c_str());

    return env->CallStaticObjectMethod(cls, valueOfMethod, value);
}}

template<typename T>
to_cpp_t<T> unboxPrimitive(JNIEnv *env, jobject obj) {{
    if constexpr (std::is_same_v<T, jstring>) {{
        auto jStr = static_cast<jstring>(obj);
        if (!jStr) return "";

        const char* cStr = env->GetStringUTFChars(jStr, nullptr);
        std::string result(cStr);
        env->ReleaseStringUTFChars(jStr, cStr);
        return result;
    }}

    std::string dataType = getDataType<T>();
    std::string methodName = dataType;
    methodName[0] = static_cast<char>(std::tolower(static_cast<unsigned char>(dataType[0])));
    if (methodName == "integer") {{
        methodName = "int";
    }} else if (methodName == "character") {{
        methodName = "char";
    }}
    methodName += "Value";
    std::string typeSign = typeSignMap[dataType];

    std::string className = "java/lang/" + dataType;
    std::string signature = "()" + typeSign;
    jclass cls = env->FindClass(className.c_str());
    jmethodID valueMethod = env->GetMethodID(cls, methodName.c_str(), signature.c_str());

    if constexpr (std::is_same_v<T, jint>) return env->CallIntMethod(obj, valueMethod);
    else if constexpr (std::is_same_v<T, jfloat>) return env->CallFloatMethod(obj, valueMethod);
    else if constexpr (std::is_same_v<T, jdouble>) return env->CallDoubleMethod(obj, valueMethod);
    else if constexpr (std::is_same_v<T, jboolean>) return env->CallBooleanMethod(obj, valueMethod);
    else if constexpr (std::is_same_v<T, jlong>) return env->CallLongMethod(obj, valueMethod);
    else if constexpr (std::is_same_v<T, jchar>) return env->CallCharMethod(obj, valueMethod);
}}

template <typename T1, typename T2>
jobject createKotlinPairPrimitive(JNIEnv *env, std::pair<T1, T2> p) {{
    jobject firstObj = boxPrimitive(env, p.first);
    jobject secondObj = boxPrimitive(env, p.second);
    jclass pairClass = env->FindClass("kotlin/Pair");
    jmethodID constructor = env->GetMethodID(pairClass, "<init>", "(Ljava/lang/Object;Ljava/lang/Object;)V");
    return env->NewObject(pairClass, constructor, firstObj, secondObj);
}}

template <typename T1, typename T2, typename T3>
jobject createKotlinTriplePrimitive(JNIEnv *env, std::tuple<T1, T2, T3> tuple) {{
    jobject firstObj = boxPrimitive(env, std::get<0>(tuple));
    jobject secondObj = boxPrimitive(env, std::get<1>(tuple));
    jobject thirdObj = boxPrimitive(env, std::get<2>(tuple));
    jclass tripleClass = env->FindClass("kotlin/Triple");
    jmethodID constructor = env->GetMethodID(tripleClass, "<init>", "(Ljava/lang/Object;Ljava/lang/Object;Ljava/lang/Object;)V");
    return env->NewObject(tripleClass, constructor, firstObj, secondObj, thirdObj);
}}

template <typename... Ts, size_t... Is>
jobject getKotlinTupleObj(JNIEnv *env, jclass clazz, jmethodID method, std::tuple<Ts...>& tuple, std::index_sequence<Is...>) {{
    return env->NewObject(clazz, method, boxPrimitive(env, std::get<Is>(tuple))...);
}}

template <typename... Ts>
jobject createKotlinTuple(JNIEnv *env, std::tuple<Ts...>& tuple, std::string className) {{
    std::string fullClass = "com/example/myapplication1/Nomuna$" + className;
    jclass kotlinCls = env->FindClass(fullClass.c_str());
    constexpr auto tupleSize = sizeof...(Ts);
    std::string sig = "(";
    for (std::size_t i = 0; i < tupleSize; ++i) {{
        sig += "Ljava/lang/Object;";
    }}
    sig += ")V";
    jmethodID constructor = env->GetMethodID(kotlinCls, "<init>", sig.c_str());
    return getKotlinTupleObj(env, kotlinCls, constructor, tuple, std::index_sequence_for<Ts...>{{}});
}}

template <typename T1, typename T2>
std::pair<T1, T2> createCppPairPrimitive(JNIEnv *env, jobject p) {{
    jclass pairClass = env->FindClass("kotlin/Pair");
    jfieldID firstField = env->GetFieldID(pairClass, "first", "Ljava/lang/Object;");
    jfieldID secondField = env->GetFieldID(pairClass, "second", "Ljava/lang/Object;");
    jobject firstObj = env->GetObjectField(p, firstField);
    jobject secondObj = env->GetObjectField(p, secondField);
    auto firstVal = unboxPrimitive<T1>(env, firstObj);
    auto secondVal = unboxPrimitive<T2>(env, secondObj);
    return std::make_pair(firstVal, secondVal);
}}

template <typename... Ts, size_t... Is>
std::tuple<to_cpp_t<Ts>...> cppTupleImpl(JNIEnv *env,
                               jclass kotlinCls,
                               jobject t,
                               const std::array<std::string_view, sizeof...(Ts)>& fieldNames,
                               std::index_sequence<Is...>) {{
    return std::make_tuple(unboxPrimitive<Ts>(
            env,
            env->GetObjectField(
                    t,
                    env->GetFieldID(kotlinCls, fieldNames[Is].data(), "Ljava/lang/Object;")
                    )
            )...
    );
}}

template <typename... Ts>
std::tuple<to_cpp_t<Ts>...> createCppTuplePrimitive(JNIEnv *env, jobject t, const std::array<std::string_view, sizeof...(Ts)>& fieldNames) {{
    jclass kotlinClass = env->GetObjectClass(t);
    return cppTupleImpl<Ts...>(env, kotlinClass, t, fieldNames, std::index_sequence_for<Ts...>{{}});
}}"""
    else:
      ""
  let stringArrayTemplatePart =
    if self.containsStrArray:
      &"""template <jsize N>
struct JniStringArray {{
    JNIEnv* env;
    const char* data[N] = {{}};
    jstring jStrings[N] = {{}};
    
    JniStringArray(JNIEnv* env, jobjectArray array): env(env) {{
        if (array == nullptr) return;

        for (jsize i = 0; i < N; i++) {{
            jStrings[i] = static_cast<jstring>(env->GetObjectArrayElement(array, i));
            if (jStrings[i] != nullptr) {{
                data[i] = env->GetStringUTFChars(jStrings[i], nullptr);
            }}
        }}
    }}

    ~JniStringArray() {{
        for (jsize i = 0; i < N; i++) {{
            if (jStrings[i] != nullptr) {{
                if (data[i] != nullptr) {{
                    env->ReleaseStringUTFChars(jStrings[i], data[i]);
                }}
                env->DeleteLocalRef(jStrings[i]);
            }}
        }}
    }}

    JniStringArray(const JniStringArray&) = delete;
    JniStringArray& operator=(const JniStringArray&) = delete;
}};"""
    else:
      ""

  let templatePart =
    [cppPairTupleTemplatePart, stringArrayTemplatePart].filterIt(it != "").join("\n\n")

  let topPart = [includePart, constPart, templatePart].filterIt(it != "").join("\n\n")

  result =
    &"""
{topPart}

{jniApis.join("\n\n")}
"""

func jniWrapperFileName(modName: string): string =
  modName & "JNI.cpp"

func className(modName: string): string =
  modName.capitalizeAscii

proc generateJNIWrapper(self: KotlinLangGen, bindingAST: seq[PNode]) =
  let content = self.generateJNIWrapperContent(bindingAST, moduleName.className)
  if showVerboseOutput:
    styledEcho fgGreen, "JNI wrapper content:"
    echo content
  let jniWrapperFilePath = self.cppModuleDir / moduleName.jniWrapperFileName.Path
  jniWrapperFilePath.string.writeFile(content)

func jniLibName(modName: string): string =
  &"{modName}JNI"

func generateCMakeListsContent(self: KotlinLangGen, modName: string): string =
  result =
    &"""
cmake_minimum_required(VERSION 3.22.1)

project("{modName.jniLibName}")

add_library(${{PROJECT_NAME}} SHARED
        {modName.jniWrapperFileName} {self.headerFileName.string})

find_library(log-lib log)
target_link_libraries(${{PROJECT_NAME}}
        ${{CMAKE_CURRENT_LIST_DIR}}/${{ANDROID_ABI}}/lib{modName}.a
        android
        ${{log-lib}})
"""

proc generateCMakeLists(self: KotlinLangGen) =
  let content = self.generateCMakeListsContent(moduleName)
  if showVerboseOutput:
    styledEcho fgGreen, "android CMakeLists content:"
    echo content
  let cmakeFilePath = self.cppModuleDir / "CMakeLists.txt".Path
  cmakeFilePath.string.writeFile(content)

func replaceType(nimCType: string): string =
  ## Replaces Nim Compat Types to Kotlin Types
  nimCompatToKotlinTypeTbl.getOrDefault(nimCType, nimCType)

method translateEnum(self: KotlinLangGen, node: PNode): (string, string) =
  var enumName = node.itemName
  self.storeNamedType(enumName, NamedTypeCategory.enumType)
  let enumValsParent = node[2]
  var enumVals: seq[string]
  var hasExplicitValue = false
  var incVal = 0
  for i in 1 ..< enumValsParent.safeLen:
    let (enumValName, enumValVal) = enumValsParent[i].enumNameValue
    var val =
      &"""
{enumValName.toUpperAscii}"""
    if enumValVal.isSome:
      let enumVal = enumValVal.unsafeGet
      incVal = enumVal
      val = &"{val}({enumVal})"
      if not hasExplicitValue:
        hasExplicitValue = true
        self.enumValueTypes[enumName] = "int"
        for j in 0 ..< enumVals.len:
          enumVals[j] = &"{enumVals[j]}({enumVal-enumVals.len+j})"
    elif hasExplicitValue:
      incVal += 1
      val = &"{val}({incVal})"
    enumVals.add(val)
  if hasExplicitValue:
    enumName = &"{enumName}(val intVal: Int)"
  let trResult =
    &"""
    enum class {enumName} {{
        {enumVals.join(",\n        ")}
    }}"""
  result = (enumName, trResult)

method translateAnonymousTuple(self: KotlinLangGen, node: PNode): (string, string) =
  let tupleName = node.itemName
  let signature = anonymousTuplesNameToSig[tupleName]
  let memberTypes = signature.split(",")
  if memberTypes.len <= 3:
    return (tupleName, "")
  if self.genericTupleMarks[memberTypes.len]:
    return (tupleName, "")
  let memberNames =
    @["first", "second", "third"] &
    (4 .. memberTypes.len).toSeq.mapIt("item" & $it).toSeq
  let genericTypes = toSeq('A' .. 'Z')[0 ..< memberTypes.len].mapIt($it)
    # not allowing more than 26 members
  let tupleDef =
    &"""
    data class Generic{memberTypes.len}Tuple<{genericTypes.join(", ")}>({memberNames.zip(genericTypes).map(x => "val $#: $#" % [x[0], x[1]]).join(", ")})"""
  result = (tupleName, tupleDef)
  self.genericTupleMarks[memberTypes.len] = true

func convertTypeToStdType(
    paramType: string, tupleNameSigTbl: Table[string, string]
): string =
  # pair/tuple
  if tupleNameSigTbl.contains(paramType):
    let signature = tupleNameSigTbl[paramType]
    let memberTypes = signature.split(",")
    let memberList = memberTypes.mapIt(it.replaceType).join(", ")
    if memberTypes.len == 2:
      result = &"Pair<{memberList}>"
    elif memberTypes.len == 3:
      result = &"Triple<{memberList}>"
    else:
      result = &"Generic{memberTypes.len}Tuple<{memberList}>"
  else:
    result = paramType

func translateProc(
    self: KotlinLangGen,
    node: PNode,
    flagLookupTbl: Table[string, Table[string, string]],
    flagEnumSeq: seq[string],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): (string, string) =
  var shouldWrap = false
  let funcName = node.itemName
  let hasFlagEnum = flagLookupTbl.contains(funcName)
  let paramNode = procParamNode(node)
  var retType = ""
  var trParamList, wrParamList, callableParamList: seq[string]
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
        var trParam = &"{paramName}: {origParamType.replaceType}"
        if origParamType.contains("|"):
          let containerTypeInfo = origParamType.split("|")
          case containerTypeInfo[0]
          of "array":
            let paramType = containerTypeInfo[1]
            var trParamType = paramType.replaceType
            if paramType == trParamType or trParamType == "String":
              trParamType = "Array<$#>" % trParamType
            else:
              trParamType = "$#Array" % trParamType
            trParam = &"""{paramName}: {trParamType}"""
        var callableParam = paramName
        if self.typeCategory(origParamType) == NamedTypeCategory.enumType:
          shouldWrap = true
          if wrParamList.len == 0:
            wrParamList = trParamList
          let wrapType = "Int" # Kotlin enum -> Int for JNI
          let wrParam = &"{paramName}: {wrapType}"
          wrParamList.add(wrParam)
          let valueType = self.enumValueTypes.getOrDefault(paramType, "ordinal")
          case valueType
          of "int":
            callableParam = &"{paramName}.intVal"
          else:
            callableParam = &"{paramName}.ordinal"
          if flagEnumSeq.contains(origParamType):
            callableParam = &"1 shl {callableParam}"
        elif shouldWrap:
          let wrParam = trParam
          wrParamList.add(wrParam)
        trParamList.add(trParam)
        callableParamList.add(callableParam)
    if formalParamNode[0].kind != nkEmpty:
      retType = formalParamNode[0].paramType
  let origRetType =
    if hasFlagEnum:
      checkRestoreFlagEnumType(retTypeLookupKey, retType, flagLookupTbl[funcName])
    elif tupleNameSigTbl.contains(retType):
      convertTypeToStdType(retType, tupleNameSigTbl)
    elif retArrTbl.contains(retType):
      "$#Array" % retArrTbl[retType][0].replaceType
    else:
      retType
  let retTypePart =
    if origRetType == "":
      ""
    else:
      &": {origRetType.replaceType}"
  var wrRetType = origRetType
  var wrRetTypePart = retTypePart
  if self.typeCategory(origRetType) == NamedTypeCategory.enumType:
    shouldWrap = true
    if wrParamList.len == 0:
      wrParamList = trParamList
    wrRetType = "Int"
    wrRetTypePart = &": {wrRetType}"
  let trProc =
    &"""fun {funcName.startLowerCase}({trParamList.join(", ")}){retTypePart}"""
  let procCallStmt = &"""{funcName.wrapperFuncName}({callableParamList.join(", ")})"""
  var retBody = procCallStmt
  if wrRetType == "Int":
    let valueType = self.enumValueTypes.getOrDefault(origRetType.replaceType, "ordinal")
    let retTypeAccess =
      if valueType == "int":
        &"{origRetType}.entries.first {{ it.intVal == data }}"
      else:
        &"{origRetType}.entries[data]"
    var procCallWrap = procCallStmt
    if flagEnumSeq.contains(origRetType):
      self.importForFlagEnums = true
      procCallWrap = &"log2({procCallStmt}.toFloat()).toInt()"

    retBody =
      &"""
        val data = {procCallWrap}
        return {retTypeAccess}"""
  elif wrRetType != "":
    retBody =
      &"""
        return {retBody}"""
  else:
    retBody =
      &"""
        {retBody}"""
  let trResult =
    if shouldWrap:
      &"""
    {trProc} {{
{retBody}
    }}

    private external fun {funcName.wrapperFuncName}({wrParamList.join(", ")}){wrRetTypePart}"""
    else:
      &"""
    external {trProc}"""
  result = (funcName, trResult)

func translateApi(
    self: KotlinLangGen,
    api: PNode,
    flagTbl: Table[string, Table[string, string]],
    flagList: seq[string],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): (string, string) =
  case api.kind
  of nkTypeDef:
    result = self.translateType(api)
  of nkProcDef, nkFuncDef, nkMethodDef:
    result = self.translateProc(
      api, flagTbl, flagList, namedTypeTbl, tupleNameSigTbl, retArrTbl
    )
  else:
    result = (&"fail-{$api.kind}", "Cannot translate Api to Kotlin")

method convertEnumToEnumFlag(self: KotlinLangGen, enumBody: string): string =
  let enumBodyLines = enumBody.splitLines
  let spaceCount =
    enumBodyLines[0].len - enumBodyLines[0].strip(trailing = false, chars = {' '}).len
  # TODO: Replace with EnumSet variable after Set support is implemented.
  # Using comment for now. Later, a Set variable has to be replaced with EnumSet.
  let commentInstruction = "// Use EnumSet from `java.util` for enum flags"
  let startPart = " ".repeat(spaceCount) & commentInstruction
  result = startPart & "\n" & enumBody

func generateKotlinWrapperContent(
    self: KotlinLangGen,
    bindingAST: seq[PNode],
    modName: string,
    libName: string,
    flagLookupTbl: Table[string, Table[string, string]],
    flagSeq: seq[string],
    namedTypeTbl: Table[string, NamedTypeCategory],
    tupleNameSigTbl: Table[string, string],
    retArrTbl: Table[string, (string, string)],
): string =
  var kotlinApis: OrderedTable[string, string]
  for api in bindingAST:
    let (apiId, trApi) = self.translateApi(
      api, flagLookupTbl, flagSeq, namedTypeTbl, tupleNameSigTbl, retArrTbl
    )
    if apiId == "NimMain":
      for retType in retArrTbl.keys:
        kotlinApis[retType] = ""
    kotlinApis[apiId] = trApi
  kotlinApis = self.handleEnumFlags(kotlinApis)
  kotlinApis = collect(initOrderedTable):
    for k, v in kotlinApis.pairs:
      if v != "":
        {k: v}
  let importPart =
    if self.importForFlagEnums:
      &"""

import kotlin.math.log2
"""
    else:
      ""
  result =
    &"""
package {self.jvmPackageName}
{importPart}
class {modName.className} {{
{kotlinApis.values.toseq.join("\n\n")}

    companion object {{
        init {{
            System.loadLibrary("{libName}")
        }}
    }}
}}
"""

proc generateKotlinWrapper(self: KotlinLangGen, bindingAST: seq[PNode]) =
  let content = self.generateKotlinWrapperContent(
    bindingAST, moduleName, moduleName.jniLibName, flagEnumRevrsLookupTbl, flagEnums,
    namedTypes, anonymousTuplesNameToSig, returnArrayTbl,
  )
  if showVerboseOutput:
    styledEcho fgGreen, "Kotlin wrapper content:"
    echo content
  let wrapperFilePath = self.langDir / self.wrapperFileName
  self.ensureDir()
  wrapperFilePath.string.writeFile(content)

func getNimCompilationCommands(
    self: KotlinLangGen, androidCacheDirBase: string
): string =
  var cmds: seq[string]
  for (arch, _, _) in androidAbiArchArray:
    cmds.add &"""
    nim cpp -c -d:release --cpu:{arch} --os:android -d:androidNDK --noMain:on --app:staticlib --nimcache:{androidCacheDirBase}-{arch} {self.bindingModuleFile.string}"""
  return cmds.join("\n")

func copyHelperTypesCommands(androidCacheDirBase: string): string =
  var cmds: seq[string]
  for (arch, _, _) in androidAbiArchArray:
    cmds.add &"""
    cp bindings/helper_types.h {androidCacheDirBase}-{arch}/"""
  return cmds.join("\n")

func getCppCompilationCommands(androidCacheDirBase: string): string =
  var cmds: seq[string]
  for (arch, _, target) in androidAbiArchArray:
    cmds.add &"""
    cd {androidCacheDirBase}-{arch}
    ~/Android/Sdk/ndk/27.0.12077973/toolchains/llvm/prebuilt/linux-x86_64/bin/clang++ -target {target}-linux-android24 -c -I ~/Applications/nim/lib -fPIC *.cpp
    cd .."""
  return cmds.join("\n")

func getArchiveCommands(libFileName: string, androidCacheDirBase: string): string =
  var cmds: seq[string]
  for (arch, abi, _) in androidAbiArchArray:
    cmds.add &"""
    mkdir {abi}
    ar r {abi}/{libFileName} {androidCacheDirBase}-{arch}/*.o
    rm -r {androidCacheDirBase}-{arch}"""
  return cmds.join("\n")

func moveLibCommands(self: KotlinLangGen): string =
  var cmds: seq[string]
  for (_, abi, _) in androidAbiArchArray:
    cmds.add &"""
    mv {abi}/ {self.cppModuleDir}/"""
  return cmds.join("\n")

method getReadMeContent(self: KotlinLangGen): string =
  let common = procCall self.BaseLangGen.getReadMeContent()
  let androidCacheDirBase = "androidCache"
  let libFileName = &"lib{moduleName}.a"
  result =
    &"""
{common}
Provide JVM Package Name in command line using the respective option.

#### Static Library
First, compile the nim code to C++ code for android with the following command.

{getNimCompilationCommands(self, androidCacheDirBase)}

Copy `helper_types.h` to the cache folders.

{copyHelperTypesCommands(androidCacheDirBase)}

Then compile the C++ code with proper android C++ compiler. You may find it as
`$ANDROID_HOME/ndk/$ndkVer/toolchains/llvm/prebuilt/$hostOS/bin/clang++`.
Provide the target architecture and minAndroidSdkVersion, e.g. aarch64-linux-android24.
Provide the directory of `"nimbase.h"` for include.
Provide all generated C++ files. It will generate .o files.

{getCppCompilationCommands(androidCacheDirBase)}

Archive the obj files to static libraries. Remove {androidCacheDirBase}-* directories, they aren't needed anymore.

{getArchiveCommands(libFileName, androidCacheDirBase)}

Copy this `{libFileName}` files to `{self.cppModuleDir.string}`.

{self.moveLibCommands}

Collect `{self.wrapperFileName.string}` and `cpp` folder from `{self.langDir.string}`.
Put them in the respective location inside your android project directory.
e.g. `cpp` folder should be in `$YourApp/app/src/main/cpp` and
`{self.wrapperFileName.string}` should be in `$YourApp/app/src/main/java/com/yourcompany/yourapp/{self.wrapperFileName.string}`

Open your Android Studio project and add the following to your `build.gradle.kts(:app)` file.

    ...
    android {{
        ...
        defaultConfig {{
            ...
        }}

        externalNativeBuild {{
            cmake {{
                path("src/main/cpp/CMakeLists.txt")
            }}
        }}
        ...
    }}
    ...

Now sync and build your project.

#### Dynamic Library
Not tested
"""

method generateBinding*(self: KotlinLangGen, bindingAST: seq[PNode]) =
  ## Generates binding & documentation for Kotlin
  self.generateKotlinWrapper(bindingAST)
  self.copyCppHeader()
  self.generateJNIWrapper(bindingAST)
  self.generateCMakeLists()
  self.generateReadMe()
