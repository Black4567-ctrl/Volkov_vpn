import 'package:flutter/material.dart';

/// Палитра «зимний лес ночью»: ель, мох, иней и янтарные глаза волка.
class VolkovColors {
  static const spruce = Color(0xFF0E1F1C); // фон
  static const pine = Color(0xFF17302B); // поверхности
  static const moss = Color(0xFF2A4B42); // контуры, «спящие» глаза
  static const frost = Color(0xFFE3EDE9); // основной текст, волк
  static const ash = Color(0xFF9DB3AB); // второй текст
  static const amber = Color(0xFFF0B43C); // акцент: подключено
}

ThemeData volkovTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: VolkovColors.moss,
    brightness: Brightness.dark,
  ).copyWith(
    surface: VolkovColors.spruce,
    primary: VolkovColors.amber,
    onPrimary: VolkovColors.spruce,
    secondary: VolkovColors.ash,
    onSurface: VolkovColors.frost,
  );

  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: VolkovColors.spruce,
    textTheme: Typography.whiteMountainView.apply(
      bodyColor: VolkovColors.frost,
      displayColor: VolkovColors.frost,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: VolkovColors.pine,
      hintStyle: const TextStyle(color: VolkovColors.ash),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: VolkovColors.moss),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: VolkovColors.moss),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: VolkovColors.amber, width: 1.5),
      ),
    ),
  );
}
