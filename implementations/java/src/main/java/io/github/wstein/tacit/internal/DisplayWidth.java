package io.github.wstein.tacit.internal;

/** Terminal column width using the fixed Unicode 17 tables shared by Tacit ports. */
final class DisplayWidth {
  private DisplayWidth() {}

  static int measure(String text) {
    var width = new State();
    for (int offset = 0; offset < text.length(); ) {
      int point = text.codePointAt(offset);
      width.add(point);
      offset += Character.charCount(point);
    }
    return width.total;
  }

  static int scalar(int point) {
    var width = new State();
    width.add(point);
    return width.total;
  }

  private static final class State {
    private int total;
    private int last;
    private boolean base;
    private boolean joinNext;
    private boolean regional;
    private int keycapState;
    private int previous = -1;

    private void add(int point) {
      boolean indicator = point >= 0x1F1E6 && point <= 0x1F1FF;
      boolean keycap = point == 0x20E3 && keycapState > 0;
      boolean keycapBase = point == '#' || point == '*' || (point >= '0' && point <= '9');
      if (point == 0xFE0E || point == 0xFE0F || keycap) {
        if (last > 0 && (point != 0xFE0F || contains(GeneratedWidth.EMOJI_CHARACTER, previous))) {
          int adjusted = point == 0xFE0E ? 1 : 2;
          total += adjusted - last;
          last = adjusted;
        }
      } else if (!contains(GeneratedWidth.ZERO, point)
          && !(contains(GeneratedWidth.MODIFIER, point)
              && contains(GeneratedWidth.MODIFIER_BASE, previous))) {
        int width;
        if ((joinNext && contains(GeneratedWidth.PICTOGRAPHIC, point)) || (regional && indicator))
          width = 0;
        else if (contains(GeneratedWidth.SPACING, point)) width = 1;
        else if (indicator
            || contains(GeneratedWidth.EMOJI, point)
            || contains(GeneratedWidth.WIDE, point)) width = 2;
        else width = 1;
        total += width;
        last = width;
        base = true;
      }
      keycapState = keycapBase ? 1 : point == 0xFE0F && keycapState == 1 ? 2 : 0;
      joinNext = point == 0x200D && base;
      regional = indicator && !regional;
      previous = point;
    }
  }

  private static boolean contains(int[] ranges, int point) {
    int first = 0;
    int last = ranges.length / 2 - 1;
    while (first <= last) {
      int middle = (first + last) >>> 1;
      if (point < ranges[middle * 2]) last = middle - 1;
      else if (point > ranges[middle * 2 + 1]) first = middle + 1;
      else return true;
    }
    return false;
  }
}
