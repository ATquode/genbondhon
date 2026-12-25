// SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
//
// SPDX-License-Identifier: MIT

//
//  main.swift
//  CommandLineTool1
//
//  Created by Atunu on 7/17/24.
//

import Foundation

NimMain()
noop()
extraNoOp()
let a = constRet()
print(a)
let b = constRetBool()
print(b)
let c = constRetFloat()
print(c)
let d = constRetChar()
print(d)
let e = constRetStr()
print(e)
let f = constRetUnicodeStr()
print(f)
let g = addIntNum(a: 5, b: 3)
print(g)
printCond(a: g == 8)
printCond(a: g != 8)
let h = addDouble(a: 5.03, b: 3.05)
print(h)
let i = addFloat(a: 5.3, b: 3.5)
print(i)
takeChar(a: "a")
printStr(a: "nim")
printStr(a: "hello ñíℳ")
let j = sayHello(name: "ñíℳ")
print(j)
print2Str(str1: "Hello", str2: "World!")
var direction = Direction.south
printDirectionRawValue(direction: direction)
direction = getOpposite(direction: Direction.north)
print("Opposite of north: expected \(Direction.south), got \(direction)")
direction = getDirection(hint: "south")
print("Direction: \(direction), value: \(direction.rawValue)")
let gameState = GameState.game_over
print("Game State: \(gameState), value: \(gameState.rawValue)")
let newGameState = togglePause(curState: gameState)
print("Game State: \(newGameState), value: \(newGameState.rawValue)")
var statusCode = authenticate(username: "user1")
print("Status code: \(statusCode), value: \(statusCode.rawValue)")
statusCode = setGameState(username: "user", state: GameState.game_over)
print("set Game State result: \(statusCode), value: \(statusCode.rawValue)")
let newUser = requestPermission(permission: FilePermission.write)
print("\(newUser) has permission value: 0x\(String(format: "%02x", FilePermission.write.rawValue))")
let permission = getLeastPriviledgedPermission()
print("Least priviledged permission value: 0x\(String(format: "%02x", permission.rawValue))")
let reqRes = requestAccess(requestedPermission: FilePermission.write, targetPath: "/")
print("Request access result: \(reqRes)")
let k = addIntNum2(a: 11, b: 14)
print(k)
let (l, m) = divMod(a: 10, b: 3)
print("\(l), \(m)")
let position = (1, 2)
let position3D = extendTo3D(point: position, zValue: 3)
print("\(position3D.0), \(position3D.1), \(position3D.2)")
let newPosition3D = translate3D(point: (1, 2, 3), zDistance: -2)
print("\(newPosition3D.0), \(newPosition3D.1), \(newPosition3D.2)")
let quaternion = inverseQuaternion(q: (1, -2, 2, 1))
print("\(quaternion.0), \(quaternion.1), \(quaternion.2), \(quaternion.3)")
let swappedRects = swapBoundingBoxes(rects: (1, 2, 3, 4, "order"))
print("\(swappedRects.0), \(swappedRects.1), \(swappedRects.2), \(swappedRects.3), \(swappedRects.4)")
let n: [5 of Double] = [1.0, 2.0, 3.0, 4.0, 5.0]
let o = calculateAverage(scores: n)
print("avg: \(o)")
let strArr: [3 of String] = ["  Admin@Example.com ", "invalid-email", "support@company.org"]
filterPrintEmails(rawEmails: strArr)
let colors = hexToRgb(hex: "#FF5733")
print("rgb: \(colors[0]), \(colors[1]), \(colors[2])")
