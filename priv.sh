#!/bin/bash
# Mic and camera in use, as key=value lines.
if [ "$(pactl list short source-outputs 2>/dev/null | wc -l)" -gt 0 ]; then echo mic=1; else echo mic=0; fi
if fuser /dev/video* >/dev/null 2>&1; then echo cam=1; else echo cam=0; fi
