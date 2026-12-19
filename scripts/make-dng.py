#!/usr/bin/env python3
"""Writes a small synthetic Bayer DNG, so RAW development can be tested without a camera file.

Usage: make-dng.py OUTPUT.dng   (needs: pip install pidng numpy)
"""
import os
import sys

import numpy as np
from pidng.core import RAW2DNG, DNGTags, Tag
from pidng.defs import CalibrationIlluminant, CFAPattern, DNGVersion, Orientation, PhotometricInterpretation, PreviewColorSpace

width, height, bpp = 256, 192, 12
# A horizontal ramp, with the top half redder than the bottom, mosaiced as RGGB.
ramp = np.linspace(0.08, 0.9, width)[None, :].repeat(height, axis=0)
red = ramp * np.where(np.arange(height)[:, None] < height // 2, 1.0, 0.4)
green = ramp * 0.7
blue = ramp * 0.4
raw = np.zeros((height, width))
raw[0::2, 0::2] = red[0::2, 0::2]
raw[0::2, 1::2] = green[0::2, 1::2]
raw[1::2, 0::2] = green[1::2, 0::2]
raw[1::2, 1::2] = blue[1::2, 1::2]
black, white = 256, (1 << bpp) - 1
data = (black + raw * (white - black)).astype(np.uint16)

matrix = [[32406, 10000], [-15372, 10000], [-4986, 10000], [-9689, 10000], [18758, 10000], [415, 10000],
          [557, 10000], [-2040, 10000], [10570, 10000]]
t = DNGTags()
t.set(Tag.ImageWidth, width)
t.set(Tag.ImageLength, height)
t.set(Tag.TileWidth, width)
t.set(Tag.TileLength, height)
t.set(Tag.Orientation, Orientation.Horizontal)
t.set(Tag.PhotometricInterpretation, PhotometricInterpretation.Color_Filter_Array)
t.set(Tag.SamplesPerPixel, 1)
t.set(Tag.BitsPerSample, bpp)
t.set(Tag.CFARepeatPatternDim, [2, 2])
t.set(Tag.CFAPattern, CFAPattern.RGGB)
t.set(Tag.BlackLevel, black)
t.set(Tag.WhiteLevel, white)
t.set(Tag.ColorMatrix1, matrix)
t.set(Tag.CalibrationIlluminant1, CalibrationIlluminant.D65)
t.set(Tag.AsShotNeutral, [[1, 1], [1, 1], [1, 1]])
t.set(Tag.BaselineExposure, [[0, 100]])
t.set(Tag.Make, "PhotoFun")
t.set(Tag.Model, "SelfTest")
t.set(Tag.DNGVersion, DNGVersion.V1_4)
t.set(Tag.DNGBackwardVersion, DNGVersion.V1_2)
t.set(Tag.PreviewColorSpace, PreviewColorSpace.sRGB)

out = os.path.abspath(sys.argv[1])
converter = RAW2DNG()
converter.options(t, path=os.path.dirname(out) + os.sep, compress=False)
converter.convert(data, filename=os.path.splitext(os.path.basename(out))[0])
print("wrote", out, os.path.getsize(out), "bytes")
