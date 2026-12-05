#!/usr/bin/env python3
"""Builds the File Explorer app icon master (SVG) on Apple's 1024 px icon grid.

Concept: a golden folder with a compass set into its front -- "a folder you explore with".

Usage: make_icon.py <output.svg> [--small]

--small draws the simplified artwork used at 16 and 32 px: a larger folder and dial, a
bolder needle, and none of the fine detail that turns to noise at that size.
"""
import math
import sys

CANVAS = 1024
CENTER = CANVAS / 2
PLATE_HALF = 412          # 824 px plate, as on Apple's macOS icon grid
SUPERELLIPSE_N = 5.0      # close match for the macOS continuous-corner shape


def superellipse_path(half: float, steps: int = 360) -> str:
    """Closed path for |x/a|^n + |y/a|^n = 1 centered on the canvas."""
    exponent = 2.0 / SUPERELLIPSE_N
    points = []
    for step in range(steps):
        angle = 2 * math.pi * step / steps
        cos_a, sin_a = math.cos(angle), math.sin(angle)
        x = CENTER + half * math.copysign(abs(cos_a) ** exponent, cos_a)
        y = CENTER + half * math.copysign(abs(sin_a) ** exponent, sin_a)
        points.append(f"{x:.2f},{y:.2f}")
    return "M" + " L".join(points) + " Z"


def needle(cx: float, cy: float, length: float, half_width: float, degrees: float) -> str:
    """Four-facet compass needle; the north tip points `degrees` clockwise from up."""
    facets = [
        # (tip y, side x, fill)
        (-length, -half_width, "url(#northLight)"),
        (-length, half_width, "url(#northDark)"),
        (length, -half_width, "#33457A"),
        (length, half_width, "#1B2752"),
    ]
    parts = [f'<g transform="translate({cx} {cy}) rotate({degrees})">']
    for tip_y, side_x, fill in facets:
        parts.append(f'<path d="M0,{tip_y} L{side_x},0 L0,0 Z" fill="{fill}"/>')
    parts.append("</g>")
    return "\n    ".join(parts)


def cardinal_marks(cx: float, cy: float, radius: float) -> str:
    """A red north pointer and three quiet dots: reads as a compass, not a clock face."""
    north_y = cy - radius
    parts = [
        f'<path d="M{cx - 13},{north_y - 9} L{cx + 13},{north_y - 9} L{cx},{north_y + 13} Z" '
        f'fill="#E5342A" stroke="#E5342A" stroke-width="4" stroke-linejoin="round"/>'
    ]
    for degrees in (90, 180, 270):
        angle = math.radians(degrees)
        x, y = cx + radius * math.sin(angle), cy - radius * math.cos(angle)
        parts.append(f'<circle cx="{x:.1f}" cy="{y:.1f}" r="7.5" fill="#A9B6CE"/>')
    return "\n    ".join(parts)


def build(small: bool = False) -> str:
    plate = superellipse_path(PLATE_HALF)
    dial_x, dial_y = 512, 586
    dial_r = 136 if small else 122
    needle_length, needle_half_width = (104, 46) if small else (86, 33)
    pivot_r = 19 if small else 14
    art_scale = 1.13 if small else 1.0
    chart_rings = "" if small else """<g fill="none" stroke="#FFFFFF" stroke-opacity="0.09" stroke-width="5">
      <circle cx="512" cy="540" r="300"/>
      <circle cx="512" cy="540" r="400"/>
      <circle cx="512" cy="540" r="500"/>
    </g>"""
    marks = "" if small else cardinal_marks(dial_x, dial_y, dial_r - 22)

    return f"""<?xml version="1.0" encoding="UTF-8"?>
<svg xmlns="http://www.w3.org/2000/svg" width="{CANVAS}" height="{CANVAS}" viewBox="0 0 {CANVAS} {CANVAS}">
  <title>File Explorer</title>
  <defs>
    <linearGradient id="plateFill" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#3FA9FF"/>
      <stop offset="0.55" stop-color="#2468F2"/>
      <stop offset="1" stop-color="#1638B8"/>
    </linearGradient>
    <radialGradient id="plateGlow" cx="0.28" cy="0.16" r="0.85">
      <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.38"/>
      <stop offset="0.5" stop-color="#FFFFFF" stop-opacity="0.06"/>
      <stop offset="1" stop-color="#FFFFFF" stop-opacity="0"/>
    </radialGradient>
    <linearGradient id="plateEdge" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFFFFF" stop-opacity="0.55"/>
      <stop offset="0.35" stop-color="#FFFFFF" stop-opacity="0"/>
      <stop offset="1" stop-color="#001A66" stop-opacity="0.35"/>
    </linearGradient>
    <linearGradient id="folderBack" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#F7A81B"/>
      <stop offset="1" stop-color="#DB7F06"/>
    </linearGradient>
    <linearGradient id="folderFront" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFE27A"/>
      <stop offset="0.5" stop-color="#FFCB3D"/>
      <stop offset="1" stop-color="#FDAE12"/>
    </linearGradient>
    <linearGradient id="sheet" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#FFFFFF"/>
      <stop offset="1" stop-color="#DCE8FF"/>
    </linearGradient>
    <radialGradient id="dialFace" cx="0.4" cy="0.32" r="0.9">
      <stop offset="0" stop-color="#FFFFFF"/>
      <stop offset="1" stop-color="#E3ECFB"/>
    </radialGradient>
    <linearGradient id="dialRim" x1="0" y1="0" x2="0" y2="1">
      <stop offset="0" stop-color="#C76A00"/>
      <stop offset="1" stop-color="#FFE9A8"/>
    </linearGradient>
    <linearGradient id="northLight" x1="0" y1="1" x2="0" y2="0" gradientUnits="objectBoundingBox">
      <stop offset="0" stop-color="#FF6A4D"/>
      <stop offset="1" stop-color="#FF4530"/>
    </linearGradient>
    <linearGradient id="northDark" x1="0" y1="1" x2="0" y2="0" gradientUnits="objectBoundingBox">
      <stop offset="0" stop-color="#E5342A"/>
      <stop offset="1" stop-color="#C81E2B"/>
    </linearGradient>
    <clipPath id="plateClip"><path d="{plate}"/></clipPath>
    <filter id="plateShadow" x="-20%" y="-20%" width="140%" height="140%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="14"/>
      <feOffset dy="14" result="blurred"/>
      <feComponentTransfer><feFuncA type="linear" slope="0.32"/></feComponentTransfer>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <filter id="folderShadow" x="-25%" y="-25%" width="150%" height="160%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="20"/>
      <feOffset dy="22" result="blurred"/>
      <feComponentTransfer><feFuncA type="linear" slope="0.38"/></feComponentTransfer>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
    <filter id="softShadow" x="-30%" y="-30%" width="160%" height="170%">
      <feGaussianBlur in="SourceAlpha" stdDeviation="7"/>
      <feOffset dy="6" result="blurred"/>
      <feComponentTransfer><feFuncA type="linear" slope="0.30"/></feComponentTransfer>
      <feMerge><feMergeNode/><feMergeNode in="SourceGraphic"/></feMerge>
    </filter>
  </defs>

  <!-- Plate -->
  <g filter="url(#plateShadow)">
    <path d="{plate}" fill="url(#plateFill)"/>
  </g>
  <g clip-path="url(#plateClip)">
    <rect x="0" y="0" width="{CANVAS}" height="{CANVAS}" fill="url(#plateGlow)"/>
    <!-- Faint chart rings: the map behind the folder -->
    {chart_rings}
    <path d="{plate}" fill="none" stroke="url(#plateEdge)" stroke-width="10"/>
  </g>

  <g transform="translate(512 524) scale({art_scale}) translate(-512 -524)">
  <!-- Folder -->
  <g filter="url(#folderShadow)">
    <path fill="url(#folderBack)" d="
      M228,348 A40,40 0 0 1 268,308 L424,308
      C446,308 458,316 470,332 L484,351
      C492,362 502,366 516,366 L756,366
      A40,40 0 0 1 796,406 L796,700 A40,40 0 0 1 756,740
      L268,740 A40,40 0 0 1 228,700 Z"/>
    <rect x="266" y="392" width="492" height="230" rx="22" fill="url(#sheet)"/>
    <path fill="url(#folderFront)" d="
      M228,470 A38,38 0 0 1 266,432 L758,432 A38,38 0 0 1 796,470
      L796,700 A40,40 0 0 1 756,740 L268,740 A40,40 0 0 1 228,700 Z"/>
    <path fill="none" stroke="#FFF6CC" stroke-opacity="0.9" stroke-width="5" stroke-linecap="round"
          d="M234,466 A34,34 0 0 1 266,436 L758,436 A34,34 0 0 1 790,466"/>
  </g>

  <!-- Compass set into the folder front -->
  <circle cx="{dial_x}" cy="{dial_y}" r="{dial_r + 14}" fill="url(#dialRim)"/>
  <circle cx="{dial_x}" cy="{dial_y}" r="{dial_r}" fill="url(#dialFace)"/>
  <g>
    {marks}
  </g>
  <g filter="url(#softShadow)">
    {needle(dial_x, dial_y, needle_length, needle_half_width, 45)}
  </g>
  <circle cx="{dial_x}" cy="{dial_y}" r="{pivot_r}" fill="#FFFFFF" stroke="#F0A010" stroke-width="7"/>
  </g>
</svg>
"""


def main() -> int:
    arguments = sys.argv[1:]
    small = "--small" in arguments
    outputs = [argument for argument in arguments if argument != "--small"]
    if len(outputs) != 1:
        print(__doc__, file=sys.stderr)
        return 2
    with open(outputs[0], "w", encoding="utf-8") as handle:
        handle.write(build(small=small))
    return 0


if __name__ == "__main__":
    sys.exit(main())
