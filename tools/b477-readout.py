#!/usr/bin/env python3
"""Read a b477 capture: the wallpaper question, in one screen.

  tools/b477-readout.py /tmp/b477-live.log [more logs...]

Prints, in the order the verdict needs them:

  1. the panel photo's frame line (min/mean/max) per minute -- the only number
     that separates "home screen on black" (mean ~8, B200) from "the WWDC2018
     still" (mean ~109, measured off the asset at panel size)
  2. the timeline with panel_nz and surface_nz as FRACTIONS, because the counts
     were misread in both directions: nz~5001 was a cap, and 410 of 412 is 99.5%
  3. the census -- how many surfaces, and which holds the most content
  4. the wallpaper probe -- whether SpringBoard has an image to draw at all
  5. the panel photo itself, last, because it is 40 lines

Nothing here is inferred: every line is either a number from the log or a ratio
of two numbers from the log.
"""
import re
import sys

MEAN_BLACK = 8       # B200: home screen on black, mean=8 (driver's own comment)
MEAN_WALLPAPER = 109 # WWDC2018 at 480x854, measured with magick


def frac(n, d):
    if not d:
        return '?'
    return '%5.1f%%' % (100.0 * n / d)


def main(paths):
    for path in paths:
        try:
            raw = open(path, 'rb').read().decode('utf-8', 'replace')
        except OSError as e:
            print('!! %s: %s' % (path, e))
            continue
        lines = [l.rstrip('\r') for l in raw.split('\n')]

        print('=' * 78)
        print('%s  (%d bytes, %d lines)' % (path, len(raw), len(lines)))

        tl = [l for l in lines if 'OP2 FB TL min' in l]
        if tl:
            print('\n-- timeline: is the panel black or a wallpaper --')
            for l in tl:
                m = re.search(r'TL min(\d+).*?shown=(\d+).*?panel_nz=(\d+)/(\d+)'
                              r'.*?surface_nz=(\d+)/(\d+)', l)
                if not m:
                    print('  ' + l)
                    continue
                print('  min%-2s shown=%s  panel %s  surface %s' %
                      (m.group(1), m.group(2),
                       frac(int(m.group(3)), int(m.group(4))),
                       frac(int(m.group(5)), int(m.group(6)))))

        frames = [l for l in lines if 'OP2 FB ASCII min: frame' in l]
        print('\n-- the mean: %d = no wallpaper, %d = the still --' %
              (MEAN_BLACK, MEAN_WALLPAPER))
        if not frames:
            print('  (no photo in this log)')
        for l in frames:
            m = re.search(r'min=(\d+) mean=(\d+) max=(\d+)', l)
            if not m:
                continue
            mean = int(m.group(2))
            if mean >= 70:
                verdict = 'WALLPAPER (mean %d)' % mean
            elif mean <= 20:
                verdict = 'still black (mean %d)' % mean
            else:
                verdict = 'partial / mis-scaled (mean %d)' % mean
            print('  %-3s %-42s -> %s' % (m.group(1), 'mean %d' % mean, verdict))

        cen = [l for l in lines if 'census #' in l]
        print('\n-- census: does a second surface with content exist --')
        if not cen:
            print('  (none)')
        for l in cen:
            print('  ' + l.split('OP2 FB: ')[-1])

        wp = [l for l in lines if 'OP2 WP:' in l or 'OP2 LS:' in l]
        print('\n-- wallpaper probe: what SpringBoard has to draw --')
        if not wp:
            print('  (none -- the probe thread never reached t=120)')
        for l in wp:
            print('  ' + l.split('OP2 ')[-1])

        photo = [l for l in lines if re.search(r'ASCII min r\d\d\|', l)]
        if photo:
            print('\n-- the panel, as darkness (space=uniform white, @=has black) --')
            for l in photo:
                print('  ' + l.split('ASCII min ')[-1])


if __name__ == '__main__':
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    main(sys.argv[1:])
