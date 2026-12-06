#!/usr/bin/env python3
"""Compare a picture of the simulation with MAME's snapshot of the same frame.

    tools/frame_cmp.py <sim.ppm> <mame.png>

Prints how many dots differ and by how much, and writes the simulation's picture as a PNG
next to the PPM (and, if there are differences, <name>_diff.png with the differing dots white).
"""
import sys

from PIL import Image, ImageChops


def main():
    sim = Image.open(sys.argv[1]).convert("RGB")
    sim.save(sys.argv[1].rsplit(".", 1)[0] + ".png")
    ref = Image.open(sys.argv[2]).convert("RGB")
    if sim.size != ref.size:
        print(f"sizes differ: simulation {sim.size}, MAME {ref.size}")
        return 1
    diff = ImageChops.difference(sim, ref)
    box = diff.getbbox()
    if box is None:
        print(f"identical, {sim.size[0]} x {sim.size[1]}")
        return 0
    px = diff.load()
    n = 0
    worst = 0
    for y in range(sim.size[1]):
        for x in range(sim.size[0]):
            d = max(px[x, y])
            if d:
                n += 1
                worst = max(worst, d)
    print(f"{n} of {sim.size[0] * sim.size[1]} dots differ, at most by {worst} of 255, inside {box}")
    diff.point(lambda v: 255 if v else 0).save(sys.argv[1].rsplit(".", 1)[0] + "_diff.png")
    return 1


if __name__ == "__main__":
    sys.exit(main())
