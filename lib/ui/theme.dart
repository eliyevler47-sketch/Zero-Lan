import 'package:flutter/material.dart';

const kBg = Color(0xFF0B1114);
const kCard = Color(0xFF131C20);
const kBorder = Color(0xFF223038);
const kAccent = Color(0xFF2DD4BF);
const kWarn = Color(0xFFFBBF24);
const kBad = Color(0xFFF87171);
const kOk = Color(0xFF4ADE80);
const kInfo = Color(0xFF60A5FA);
const kMuted = Color(0xFF94A3B8);

ThemeData buildTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: kAccent, brightness: Brightness.dark);
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: kBg,
    appBarTheme: const AppBarTheme(
      backgroundColor: kBg,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: const Color(0xFF0F171B),
      indicatorColor: kAccent.withAlpha(50),
    ),
    navigationRailTheme: NavigationRailThemeData(
      backgroundColor: const Color(0xFF0F171B),
      indicatorColor: kAccent.withAlpha(50),
    ),
  );
}

BoxDecoration cardDecoration({Color? border}) => BoxDecoration(
      color: kCard,
      borderRadius: BorderRadius.circular(18),
      border: Border.all(color: border ?? kBorder),
    );
