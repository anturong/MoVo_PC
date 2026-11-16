import 'package:flutter/material.dart';

/// MODE 档位风格的多档滑块（三档：蓝牙 · 自动 · WSS）。
///
/// 照无人机遥控器三档开关的样子：圆角轨道内一块高亮滑块吸在当前档，
/// 点按或横向拖动切档。设置页与各面板主机位弹卡共用（传同一份档位状态）。
class TriSwitch extends StatelessWidget {
  const TriSwitch({
    super.key,
    required this.labels,
    required this.index,
    required this.onIndexChanged,
    this.height = 34,
    this.accent = const Color(0xFF4ECCA3),
    this.track = const Color(0xFF242E37),
    this.thumb = const Color(0xFF35424D),
    this.labelStyle = const TextStyle(color: Color(0xFF9AA4AD), fontSize: 12),
    this.activeStyle = const TextStyle(color: Color(0xFF4ECCA3), fontSize: 12),
  }) : assert(labels.length >= 2);

  /// 各档标签（顺序即档位顺序）。
  final List<String> labels;

  /// 当前档位下标。
  final int index;

  final ValueChanged<int> onIndexChanged;

  final double height;
  final Color accent;
  final Color track;
  final Color thumb;
  final TextStyle labelStyle;
  final TextStyle activeStyle;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: height,
      decoration: BoxDecoration(
        color: track,
        borderRadius: BorderRadius.circular(height / 2),
      ),
      child: LayoutBuilder(
        builder: (BuildContext ctx, BoxConstraints c) {
          final double seg = c.maxWidth / labels.length;
          void snapTo(double dx) {
            final int i = (dx / seg).floor().clamp(0, labels.length - 1);
            if (i != index) onIndexChanged(i);
          }

          return GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragUpdate: (DragUpdateDetails d) => snapTo(d.localPosition.dx),
            onTapUp: (TapUpDetails d) => snapTo(d.localPosition.dx),
            child: Stack(
              children: <Widget>[
                // 当前档高亮滑块（动画吸附）。
                AnimatedPositioned(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  left: seg * index + 2,
                  top: 2,
                  bottom: 2,
                  width: seg - 4,
                  child: Container(
                    decoration: BoxDecoration(
                      color: thumb,
                      borderRadius: BorderRadius.circular(height / 2 - 2),
                      border: Border.all(color: accent, width: 1.2),
                    ),
                  ),
                ),
                // 档位文字层（当前档用高亮色）。
                Row(
                  children: <Widget>[
                    for (int i = 0; i < labels.length; i++)
                      Expanded(
                        child: Center(
                          child: Text(
                            labels[i],
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: i == index ? activeStyle : labelStyle,
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}
