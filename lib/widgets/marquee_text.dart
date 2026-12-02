import 'package:flutter/material.dart';

/// Однострочный текст, который прокручивается, если не помещается в отведённую
/// ширину. В режиме без анимаций и при помещающемся тексте ведёт себя как
/// обычный Text с многоточием, поэтому постоянного движения нет.
class MarqueeText extends StatefulWidget {
  const MarqueeText(
    this.text, {
    super.key,
    this.style,
    this.animate = true,
    this.respectReduceMotion = true,
    this.gap = 48,
    this.pixelsPerSecond = 34,
  });

  final String text;
  final TextStyle? style;
  final bool animate;

  /// Если true, при системном «уменьшении движения» текст просто обрезается.
  /// Для раскрытия длинного названия передачи прокрутка нужна всегда,
  /// поэтому блок расписания передаёт false.
  final bool respectReduceMotion;
  final double gap;
  final double pixelsPerSecond;

  @override
  State<MarqueeText> createState() => _MarqueeTextState();
}

class _MarqueeTextState extends State<MarqueeText> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  ({double width, double height}) _metrics() {
    final painter = TextPainter(
      // Text сливает свой стиль со стилем по умолчанию, поэтому измеряем
      // ровно то, что будет нарисовано.
      text: TextSpan(text: widget.text, style: DefaultTextStyle.of(context).style.merge(widget.style)),
      maxLines: 1,
      textDirection: Directionality.of(context),
      // Тот же масштаб, что и при отрисовке: иначе сдвиг цикла чуть короче
      // реальной ширины и в конце прокрутки виден рывок.
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final size = (width: painter.width, height: painter.height);
    painter.dispose();
    return size;
  }

  Widget _text() => Text(
    widget.text,
    maxLines: 1,
    softWrap: false,
    overflow: TextOverflow.visible,
    style: widget.style,
  );

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final metrics = _metrics();
        final overflow = metrics.width - constraints.maxWidth;
        final animate = widget.animate && !(widget.respectReduceMotion && MediaQuery.disableAnimationsOf(context));
        if (!animate || overflow <= 0) {
          if (_controller.isAnimating) _controller.stop();
          return Text(
            widget.text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: widget.style,
          );
        }
        // Полный цикл: строка целиком уходит влево и снова появляется справа,
        // поэтому сдвиг равен ширине текста плюс промежуток, а не величине обрезки.
        final distance = metrics.width + widget.gap;
        final duration = Duration(milliseconds: (distance / widget.pixelsPerSecond * 1000).round());
        if (_controller.duration != duration) _controller.duration = duration;
        if (!_controller.isAnimating) _controller.repeat();
        // Positioned внутри Stack не влияет на размеры, а широкая строка
        // обрезается ClipRect: ограничения родителя не нарушаются.
        return SizedBox(
          height: metrics.height,
          child: ClipRect(
            child: AnimatedBuilder(
              animation: _controller,
              builder: (context, child) => Stack(
                clipBehavior: Clip.hardEdge,
                children: [
                  Positioned(
                    left: -_controller.value * distance,
                    top: 0,
                    child: child!,
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [_text(), SizedBox(width: widget.gap), _text()],
              ),
            ),
          ),
        );
      },
    );
  }
}
