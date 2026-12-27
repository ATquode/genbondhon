// SPDX-FileCopyrightText: 2024 Rifat Hasan <atunutemp1@gmail.com>
//
// SPDX-License-Identifier: MIT

#include <iostream>
#include <iomanip>
#ifdef __WIN32__
#include <windows.h>
#endif /* __WIN32__ */

#include "nomuna.hpp"

using namespace std;

int main() {
#ifdef __WIN32__
    SetConsoleOutputCP(CP_UTF8);
#endif /* __WIN32__ */
    NimMain();
    noop();
    extraNoOp();
    int a = constRet();
    cout << a << endl;
    bool b = constRetBool();
    cout << b << endl;
    double c = constRetFloat();
    cout << c << endl;
    char d = constRetChar();
    cout << d << endl;
    const char* e = constRetStr();
    string f = e;
    cout << f << endl;
    const char* g = constRetUnicodeStr();
    string h = g;
    cout << h << endl;
    int i = addIntNum(5, 3);
    cout << i << endl;
    printCond(i == 8);
    printCond(i == 7);
    double j = addDouble(5.03, 3.05);
    cout << j << endl;
    float k = addFloat(5.3, 3.5);
    cout << k << endl;
    char l = 'a';
    takeChar(l);
    printStr("nim");
    printStr("hello ñíℳ"); // Unicode
    const char* m = sayHello("ñíℳ");
    string n = m;
    cout << n << endl;
    print2Str("Hello", "World!");
    Direction direction = Direction::South;
    printDirectionRawValue(direction);
    direction = getOpposite(Direction::North);
    cout << "Opposite of North: expected " << static_cast<int>(Direction::South) << ", got " << static_cast<int>(direction) << endl;
    direction = getDirection("south");
    cout << "Direction: " << static_cast<int>(direction) << endl;
    GameState gameState = GameState::Game_over;
    cout << "Game State: " << static_cast<int>(gameState) << endl;
    GameState newGameState = togglePause(gameState);
    cout << "Game State: " << static_cast<int>(newGameState) << endl;
    HttpStatusCode statusCode = authenticate("user1");
    cout << "Status code: " << static_cast<int>(statusCode) << endl;
    statusCode = setGameState("user", GameState::Game_over);
    cout << "set Game State result: " << static_cast<int>(statusCode) << endl;
    const char* newUser = requestPermission(FilePermission::Write);
    string nUser = newUser;
    cout << nUser << " has permission value: " << std::hex << std::showbase << std::internal << std::setw(4) << std::setfill('0') << static_cast<int>(FilePermission::Write) << std::noshowbase << std::dec << endl;
    FilePermission permission = getLeastPriviledgedPermission();
    cout << "Least priviledged permission value: " << std::hex << std::showbase << std::internal << std::setw(4) << std::setfill('0') << static_cast<int>(permission) << std::noshowbase << std::dec << endl;
    bool reqRes = requestAccess(FilePermission::Write, "/");
    cout << "Request access result: " << std::boolalpha << reqRes << std::noboolalpha << endl;
    int o = addIntNum2(11, 14);
    cout << o << endl;
    std::pair<int, int> p = divMod(10, 3);
    cout << p.first << ", " << p.second << endl;
    std::pair<int, int> position {1, 2};
    std::tuple<int, int, int> position3d = extendTo3D(position, 3);
    cout << std::get<0>(position3d) << ", " << std::get<1>(position3d) << ", " << std::get<2>(position3d) << endl;
    std::tuple<int, int, int> newPosition3d = translate3D({1, 2, 3}, -2);
    cout << std::get<0>(newPosition3d) << ", " << std::get<1>(newPosition3d) << ", " << std::get<2>(newPosition3d) << endl;
    std::tuple<double, double, double, double> inverseQuat = inverseQuaternion({1.0, -2.0, 2.0, 1.0});
    cout << std::get<0>(inverseQuat) << ", " << std::get<1>(inverseQuat) << ", " << std::get<2>(inverseQuat) << ", " << std::get<3>(inverseQuat) << endl;
    std::tuple<int, int, int, int, const char*> swappedRects = swapBoundingBoxes({1, 2, 3, 4, "order"});
    cout << std::get<0>(swappedRects) << ", " << std::get<1>(swappedRects) << ", " << std::get<2>(swappedRects) << ", " << std::get<3>(swappedRects) << ", " << std::get<4>(swappedRects) << endl;
    double q[5] = {1.0, 2.0, 3.0, 4.0, 5.0};
    double r = calculateAverage(q);
    cout << "avg: " << r << endl;
    const char *strArr[] = {"  Admin@Example.com ", "invalid-email", "support@company.org"};
    filterPrintEmails(strArr);
    Int3Array colors = hexToRgb("#FF5733");
    cout << "rgb: " << colors.values[0] << ", " << colors.values[1] << ", " << colors.values[2] << endl;
    String2Array header = parseHeader("Content-Type: application/json; charset=utf-8");
    cout << "headers: " << header.values[0] << ", " << header.values[1] << endl;
    return 0;
}
