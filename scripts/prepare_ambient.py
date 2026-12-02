#!/usr/bin/env python3
"""Encode reviewed ambient sources and create frame contact sheets."""
import argparse
import csv
import io
import json
import re
import subprocess
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from PIL import Image, ImageDraw

parser = argparse.ArgumentParser()
parser.add_argument('root', type=Path, help='Directory with source/; outputs full/, standard/ and review/')
parser.add_argument('--ffmpeg', default='ffmpeg')
args = parser.parse_args()
clips = json.loads(Path(__file__).with_name('ambient-sources.json').read_text(encoding='utf-8'))
review = args.root / 'review'
full = args.root / 'full' / 'ambient'
standard = args.root / 'standard' / 'ambient'
for directory in (review, full, standard):
    directory.mkdir(parents=True, exist_ok=True)

def encode(source, destination, start, duration, height):
    width = {360: 640, 480: 854, 720: 1280, 1080: 1920}[height]
    filters = (f'scale={width}:{height}:force_original_aspect_ratio=increase:flags=lanczos,'
               f'crop={width}:{height},setsar=1,fps=24')
    pending = destination.with_suffix('.tmp.mp4')
    subprocess.run([args.ffmpeg, '-nostdin', '-v', 'error', '-y', '-ss', str(start), '-i', str(source),
                    '-threads', '3', '-filter_threads', '2', '-t', str(duration), '-an', '-map', '0:v:0',
                    '-vf', filters, '-c:v', 'libx264', '-profile:v', 'main', '-level:v', '4.0',
                    '-pix_fmt', 'yuv420p', '-preset', 'fast', '-crf', '20',
                    '-maxrate', '3400k' if height > 480 else '680k',
                    '-bufsize', '6800k' if height > 480 else '1360k',
                    '-movflags', '+faststart', str(pending)], check=True)
    pending.replace(destination)


def media_info(source):
    return subprocess.run(
        [args.ffmpeg, '-hide_banner', '-i', str(source)], capture_output=True, text=True
    ).stderr


def is_complete(path, seconds):
    if not path.is_file():
        return False
    duration = re.search(r'Duration: (\d{2}):(\d{2}):(\d{2}\.\d+)', media_info(path))
    if not duration:
        return False
    hours, minutes, remainder = map(float, duration.groups())
    return hours * 3600 + minutes * 60 + remainder >= seconds - 0.5

def prepare(clip):
    ident = clip['id']
    suffix = Path(clip['file']).suffix
    source = args.root / 'source' / (ident + suffix)
    if not source.is_file():
        return None
    report = media_info(source)
    dimensions = re.search(r'Video: .*?\b(\d{3,5})x(\d{3,5})\b', report)
    if not dimensions or int(dimensions[1]) < 1920 or int(dimensions[2]) < 1080:
        raise ValueError(f'{source.name} must have a native frame of at least 1920 × 1080')
    target = full / (ident + '.mp4')
    if not is_complete(target, clip['duration']):
        encode(source, target, clip['start'], clip['duration'], clip['height'])
    if ident == 'fire' and not is_complete(standard / 'fire.mp4', min(35, clip['duration'])):
        encode(source, standard / 'fire.mp4', clip['start'], min(35, clip['duration']), 480)
    sheet = Image.new('RGB', (1056, 176), '#151922')
    draw = ImageDraw.Draw(sheet)
    draw.text((12, 9), f"{ident}   {clip['height']}p   {clip['duration']} s", fill='white')
    for col, fraction in enumerate((.08, .34, .60, .86)):
        frame = subprocess.check_output([args.ffmpeg, '-nostdin', '-v', 'error', '-ss',
                                         str(clip['duration'] * fraction), '-i', str(target),
                                         '-frames:v', '1', '-vf', 'scale=256:144', '-f', 'image2pipe',
                                         '-vcodec', 'png', '-threads', '1', '-'])
        if not frame:
            raise ValueError(f'{target.name} has no frame at {fraction:.0%}')
        sheet.paste(Image.open(io.BytesIO(frame)), (8 + 262 * col, 27))
    sheet.save(review / (ident + '.jpg'), quality=91)
    return {'ID': ident, 'Height': clip['height'], 'Seconds': clip['duration'], 'Bytes': target.stat().st_size}

with ThreadPoolExecutor(max_workers=2) as executor:
    prepared = [result for result in executor.map(prepare, clips) if result is not None]
if prepared:
    page = Image.new('RGB', (1056, 176 * len(prepared)), '#151922')
    for index, row in enumerate(prepared):
        page.paste(Image.open(review / (row['ID'] + '.jpg')), (0, 176 * index))
    page.save(review / 'contact-sheet.jpg', quality=91)
    with (review / 'video-sizes.csv').open('w', encoding='utf-8', newline='') as csv_file:
        writer = csv.DictWriter(csv_file, fieldnames=('ID', 'Height', 'Seconds', 'Bytes'))
        writer.writeheader()
        writer.writerows(prepared)
print('Prepared:', ', '.join(row['ID'] for row in prepared))
if len(prepared) != len(clips):
    raise SystemExit('Some source files are missing')
