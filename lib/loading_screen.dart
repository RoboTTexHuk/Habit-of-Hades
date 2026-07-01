import 'package:flutter/material.dart';
import 'loading_indicator.dart';

/// Экран загрузки: фоновая картинка на весь экран + LoadingIndicator внизу.
///
/// Положи картинку в assets/images/loading_bg.png и добавь в pubspec.yaml:
///
/// flutter:
///   assets:
///     - assets/images/loading_bg.png
class LoadingScreen extends StatelessWidget {
  final String backgroundAsset;

  const LoadingScreen({
    super.key,
    this.backgroundAsset = 'assets/loading_bg.png',
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Фон
          Image.asset(
            backgroundAsset,
            fit: BoxFit.cover,
          ),
          // Линия загрузки + текст внизу экрана
          Positioned(
            left: 0,
            right: 0,
            bottom: 64,
            child: Center(
              child: LoadingIndicator(),
            ),
          ),
        ],
      ),
    );
  }
}
