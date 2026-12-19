#!/usr/bin/env python3
"""
BeanMic 视觉素材确定性渲染脚本（零截屏、零水印、可重复生成）。

工作原理：
1. 静态图：使用本机 Playwright + Chromium 无头渲染 scripts/media_templates/*.html，
   以 2x Retina 像素密度导出高清 PNG 到 docs/assets/。
2. 动图与视频：打开 scripts/media_templates/demo.html，按确定性时间步长调用
   window.renderAt(t)（不依赖实时录屏，绝不掉帧），再由 ffmpeg 生成：
   - docs/assets/demo.gif（960px 宽，15 fps，两遍调色板优化，适合 GitHub README）
   - build/media/BeanMic-demo-1080p.mp4（1920x1080，30 fps，H.264，留存本地供分享）
3. 完整流程教程视频（可选）：若存在 scripts/media_templates/full-guide.html，
   使用同一确定性逐帧接口渲染 build/media/BeanMic-full-guide-1080p.mp4（约 30s 1080p，仅留本地）。

前置依赖（本机均已就绪）：
- Python 3 + playwright（Chromium）
- ffmpeg（/opt/homebrew/bin/ffmpeg）
"""

from __future__ import annotations

import argparse
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
from playwright.sync_api import Browser, Error, Playwright, sync_playwright

ROOT = Path(__file__).resolve().parent.parent
TEMPLATES_DIR = ROOT / "scripts" / "media_templates"
ASSETS_DIR = ROOT / "docs" / "assets"
LOCAL_MEDIA_DIR = ROOT / "build" / "media"

STATIC_CARDS = [
    ("hero-overview.html", "hero-overview.png", 1600, 900),
    ("step-open-app.html", "step-open-app.png", 1600, 760),
    ("step-bind.html", "step-bind.png", 1600, 760),
    ("step-autoswitch.html", "step-autoswitch.png", 1600, 760),
    ("step-menu-tour.html", "step-menu-tour.png", 1600, 900),
]


def launch_chromium(p: Playwright) -> Browser:
    """优先使用 Playwright 配套的 Chromium，缺失时用本机 Chrome 的临时无头会话。"""
    try:
        return p.chromium.launch()
    except Error as exc:
        if "Executable doesn't exist" not in str(exc):
            raise
        return p.chromium.launch(channel="chrome", args=["--disable-background-networking"])


def ensure_app_icon_png() -> Path:
    """将 Resources/AppIcon.icns 转出一份 512px PNG 到 build/media/ 供模板直接引用。"""
    LOCAL_MEDIA_DIR.mkdir(parents=True, exist_ok=True)
    out = LOCAL_MEDIA_DIR / "app-icon-512.png"
    icns = ROOT / "Resources" / "AppIcon.icns"
    if icns.exists():
        subprocess.run(
            ["sips", "-s", "format", "png", "-z", "512", "512", str(icns), "--out", str(out)],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
    return out


def render_static_cards(scale: int = 2) -> None:
    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as p:
        browser = launch_chromium(p)
        try:
            for html_name, png_name, width, height in STATIC_CARDS:
                html_path = TEMPLATES_DIR / html_name
                if not html_path.exists():
                    raise FileNotFoundError(f"缺少静态模板文件：{html_path}")
                page = browser.new_page(
                    viewport={"width": width, "height": height},
                    offline=True,
                    device_scale_factor=scale,
                )
                page.goto(html_path.as_uri(), wait_until="networkidle")
                page.evaluate("() => document.fonts ? document.fonts.ready : Promise.resolve()")
                out_path = ASSETS_DIR / png_name
                page.screenshot(path=str(out_path), type="png")
                page.close()
                kb = out_path.stat().st_size / 1024
                print(f"已生成静态图  {out_path.relative_to(ROOT)}  ({width * scale}x{height * scale}, {kb:.1f} KB)")
        finally:
            browser.close()


def _render_sequence_to_mp4(
    html_path: Path,
    mp4_out: Path,
    fps: int = 30,
    width: int = 1920,
    height: int = 1080,
    gif_out: Path | None = None,
    gif_fps: int = 15,
    gif_width: int = 960,
) -> None:
    if not html_path.exists():
        raise FileNotFoundError(f"缺少动画模板文件：{html_path}")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg:
        raise RuntimeError("未找到 ffmpeg，请先执行 brew install ffmpeg")

    ASSETS_DIR.mkdir(parents=True, exist_ok=True)
    LOCAL_MEDIA_DIR.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="beanmic-frames-", dir=LOCAL_MEDIA_DIR) as tmp:
        frames_dir = Path(tmp)
        with sync_playwright() as p:
            browser = launch_chromium(p)
            try:
                page = browser.new_page(
                    viewport={"width": width, "height": height},
                    offline=True,
                    device_scale_factor=1,
                )
                page.goto(html_path.as_uri(), wait_until="networkidle")
                page.evaluate("() => document.fonts ? document.fonts.ready : Promise.resolve()")
                duration = float(page.evaluate("() => Number(window.DEMO_DURATION)"))
                total_frames = max(1, int(round(duration * fps)))
                print(f"开始逐帧渲染 {html_path.name}：{duration:.2f}s @ {fps}fps（共 {total_frames} 帧）…")
                for idx in range(total_frames):
                    t = idx / fps
                    page.evaluate("(t) => window.renderAt(t)", t)
                    frame_path = frames_dir / f"frame_{idx:05d}.png"
                    page.screenshot(path=str(frame_path), type="png")
                    if (idx + 1) % 60 == 0 or idx + 1 == total_frames:
                        print(f"  进度 {idx + 1}/{total_frames}")
                page.close()
            finally:
                browser.close()

        subprocess.run(
            [
                ffmpeg,
                "-y",
                "-framerate",
                str(fps),
                "-i",
                str(frames_dir / "frame_%05d.png"),
                "-c:v",
                "libx264",
                "-pix_fmt",
                "yuv420p",
                "-crf",
                "18",
                "-movflags",
                "+faststart",
                str(mp4_out),
            ],
            check=True,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        print(f"已生成本地高清视频  {mp4_out.relative_to(ROOT)}  ({mp4_out.stat().st_size / 1024 / 1024:.2f} MB)")

        if gif_out is not None:
            palette = frames_dir / "palette.png"
            vf_base = f"fps={gif_fps},scale={gif_width}:-1:flags=lanczos"
            subprocess.run(
                [
                    ffmpeg,
                    "-y",
                    "-framerate",
                    str(fps),
                    "-i",
                    str(frames_dir / "frame_%05d.png"),
                    "-vf",
                    f"{vf_base},palettegen=max_colors=192:stats_mode=diff",
                    str(palette),
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            subprocess.run(
                [
                    ffmpeg,
                    "-y",
                    "-framerate",
                    str(fps),
                    "-i",
                    str(frames_dir / "frame_%05d.png"),
                    "-i",
                    str(palette),
                    "-lavfi",
                    f"{vf_base}[x];[x][1:v]paletteuse=dither=bayer:bayer_scale=4:diff_mode=rectangle",
                    "-loop",
                    "0",
                    str(gif_out),
                ],
                check=True,
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            )
            gif_mb = gif_out.stat().st_size / 1024 / 1024
            print(f"已生成 README 动图  {gif_out.relative_to(ROOT)}  ({gif_width}px @ {gif_fps}fps, {gif_mb:.2f} MB)")
            if gif_out.stat().st_size > 3_000_000:
                print("提示：demo.gif 超过 3 MB，可调低 --gif-width 或 --gif-fps 以优化 GitHub 加载速度。")


def render_demo_video_and_gif(
    fps: int = 30,
    gif_fps: int = 15,
    gif_width: int = 960,
    width: int = 1920,
    height: int = 1080,
) -> None:
    _render_sequence_to_mp4(
        html_path=TEMPLATES_DIR / "demo.html",
        mp4_out=LOCAL_MEDIA_DIR / "BeanMic-demo-1080p.mp4",
        fps=fps,
        width=width,
        height=height,
        gif_out=ASSETS_DIR / "demo.gif",
        gif_fps=gif_fps,
        gif_width=gif_width,
    )


def render_full_guide_video(
    fps: int = 30,
    width: int = 1920,
    height: int = 1080,
) -> None:
    _render_sequence_to_mp4(
        html_path=TEMPLATES_DIR / "full-guide.html",
        mp4_out=LOCAL_MEDIA_DIR / "BeanMic-full-guide-1080p.mp4",
        fps=fps,
        width=width,
        height=height,
        gif_out=None,
    )


def main() -> int:
    parser = argparse.ArgumentParser(description="渲染 BeanMic README 配图、GIF 动图与本地 1080p MP4")
    parser.add_argument("--only", choices=["all", "static", "video", "full-video"], default="all")
    parser.add_argument("--fps", type=int, default=30, help="MP4 渲染帧率（默认 30）")
    parser.add_argument("--gif-fps", type=int, default=15, help="GIF 帧率（默认 15）")
    parser.add_argument("--gif-width", type=int, default=960, help="GIF 宽度像素（默认 960）")
    args = parser.parse_args()

    ensure_app_icon_png()
    if args.only in ("all", "static"):
        render_static_cards()
    if args.only in ("all", "video"):
        render_demo_video_and_gif(fps=args.fps, gif_fps=args.gif_fps, gif_width=args.gif_width)
    if args.only == "full-video" or (args.only == "all" and (TEMPLATES_DIR / "full-guide.html").exists()):
        render_full_guide_video(fps=args.fps)
    return 0


if __name__ == "__main__":
    sys.exit(main())
