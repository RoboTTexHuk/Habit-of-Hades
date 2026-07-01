import 'package:flutter/material.dart';

/// Отдельный класс: линия загрузки + надпись "LOADING".
/// Стилизовано под огненную тему (золото/оранжевый на тёмном фоне).
class LoadingIndicator extends StatefulWidget {
  final String label;
  final double width;
  final Color color;
  final Color trackColor;
  final Duration duration;

  const LoadingIndicator({
    super.key,
    this.label = 'LOADING',
    this.width = 260,
    this.color = const Color(0xFFE07A1F), // огненно-оранжевый
    this.trackColor = const Color(0x33E07A1F),
    this.duration = const Duration(seconds: 2),
  });

  @override
  State<LoadingIndicator> createState() => _LoadingIndicatorState();
}

class _LoadingIndicatorState extends State<LoadingIndicator>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: widget.duration)
      ..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        // Линия загрузки
        SizedBox(
          width: widget.width,
          height: 2,
          child: AnimatedBuilder(
            animation: _controller,
            builder: (context, _) {
              return CustomPaint(
                painter: _LoadingLinePainter(
                  progress: _controller.value,
                  color: widget.color,
                  trackColor: widget.trackColor,
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 14),
        // Надпись LOADING с разрядкой букв, как на референсе
        Text(
          _spacedText(widget.label),
          style: TextStyle(
            color: widget.color.withOpacity(0.9),
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
        ),
      ],
    );
  }

  String _spacedText(String text) => text.split('').join(' ');
}

/// Рисует бегущую полоску по линии загрузки.
class _LoadingLinePainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color trackColor;

  _LoadingLinePainter({
    required this.progress,
    required this.color,
    required this.trackColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final trackPaint = Paint()
      ..color = trackColor
      ..strokeWidth = size.height
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      Offset(0, size.height / 2),
      Offset(size.width, size.height / 2),
      trackPaint,
    );

    final barWidth = size.width * 0.28;
    final travel = size.width + barWidth;
    final start = -barWidth + progress * travel;

    final barPaint = Paint()
      ..shader = LinearGradient(
        colors: [color.withOpacity(0), color, color.withOpacity(0)],
      ).createShader(Rect.fromLTWH(start, 0, barWidth, size.height))
      ..strokeWidth = size.height
      ..strokeCap = StrokeCap.round;

    canvas.drawLine(
      Offset(start, size.height / 2),
      Offset(start + barWidth, size.height / 2),
      barPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _LoadingLinePainter oldDelegate) => true;
}
