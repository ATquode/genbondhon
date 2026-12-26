// SPDX-FileCopyrightText: 2025 Rifat Hasan <atunutemp1@gmail.com>
//
// SPDX-License-Identifier: MIT

import {
  addDouble,
  addFloat,
  addIntNum,
  constRet,
  constRetBool,
  constRetChar,
  constRetFloat,
  constRetStr,
  constRetUnicodeStr,
  extraNoOp,
  noop,
  printCond,
  takeChar,
  printStr,
  sayHello,
  print2Str,
  Direction,
  printDirectionRawValue,
  GameState,
  getOpposite,
  togglePause,
  getDirection,
  authenticate,
  setGameState,
  requestPermission,
  FilePermission,
  getLeastPriviledgedPermission,
  requestAccess,
  addIntNum2,
  divMod,
  extendTo3D,
  translate3D,
  inverseQuaternion,
  swapBoundingBoxes,
  calculateAverage,
  filterPrintEmails,
  hexToRgb,
} from "./nomuna";

noop();
extraNoOp();
let a = constRet();
console.log(a);
let b = constRetBool();
console.log(b);
let c = constRetFloat();
console.log(c);
let d = constRetChar();
console.log(String.fromCharCode(parseInt(d)));
let e = constRetStr();
console.log(e);
let f = constRetUnicodeStr();
console.log(f);
let g = addIntNum(5, 3);
console.log(g);
printCond(g == 8);
printCond(g == 7);
let h = addDouble(5.03, 3.05);
console.log(h);
let i = addFloat(5.3, 3.5);
console.log(i);
let j = "a".charCodeAt(0).toString();
takeChar(j);
printStr("nim");
printStr("hello ñíℳ"); // Unicode
let k = sayHello("ñíℳ");
console.log(k);
print2Str("Hello", "World!");
let direction = Direction.South;
printDirectionRawValue(direction);
direction = getOpposite(Direction.North);
console.log(`Opposite of North: expected ${Direction.South}, got ${direction}`);
direction = getDirection("south");
console.log(`Direction: ${direction}`);
let gameState = GameState.Game_over;
console.log(`Game State: ${gameState}`);
let newGameState = togglePause(gameState);
console.log(`Game State: ${newGameState}`);
let statusCode = authenticate("user1");
console.log(`Status code: ${statusCode}`);
statusCode = setGameState("user", GameState.Game_over);
console.log(`set Game State result: ${statusCode}`);
let newUser = requestPermission(FilePermission.Write);
console.log(
  `${newUser} has permission value: 0x${FilePermission.Write.toString(
    16,
  ).padStart(2, "0")}`,
);
let permission = getLeastPriviledgedPermission();
console.log(
  `Least priviledged permission value: 0x${permission
    .toString(16)
    .padStart(2, "0")}`,
);
let reqRes = requestAccess(FilePermission.Write, "/");
console.log(`Request access result: ${reqRes}`);
let l = addIntNum2(11, 14);
console.log(l);
let [m, n] = divMod(10, 3);
console.log(`${m}, ${n}`);
let [o, p, q] = extendTo3D([1, 2], 3);
console.log(`${o}, ${p}, ${q}`);
let [r, s, t] = translate3D([1, 2, 3], -2);
console.log(`${r}, ${s}, ${t}`);
let [q1, q2, q3, q4] = inverseQuaternion([1, -2, 2, 1]);
console.log(`${q1}, ${q2}, ${q3}, ${q4}`);
let [sr1, sr2, sr3, sr4, sr5] = swapBoundingBoxes([1, 2, 3, 4, "order"]);
console.log(`${sr1}, ${sr2}, ${sr3}, ${sr4}, ${sr5}`);
let u = calculateAverage([1.0, 2.0, 3.0, 4.0, 5.0]);
console.log(`avg: ${u}`);
let strArr = ["  Admin@Example.com ", "invalid-email", "support@company.org"];
filterPrintEmails(strArr);
let colors = hexToRgb("#FF5733");
console.log(`rgb: ${colors[0]}, ${colors[1]}, ${colors[2]}`);
