import 'dart:io' show Platform;

import 'package:flutter/material.dart';

import 'engine/android_vpn_engine.dart';
import 'home_screen.dart';
import 'theme.dart';
import 'vpn_engine.dart';

void main() => runApp(const VolkovApp());

class VolkovApp extends StatelessWidget {
  const VolkovApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Volkov_VPN',
      debugShowCheckedModeBanner: false,
      theme: volkovTheme(),
      home: HomeScreen(
        engine: Platform.isAndroid ? AndroidVpnEngine() : FakeVpnEngine(),
      ),
    );
  }
}
