#!/usr/bin/env python3
"""Render the two public landing pages using the latest stable GitHub release."""
import argparse
import json
import shutil
from html import escape
from pathlib import Path
from string import Template
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
SITE = ROOT / "site"
REPO = "https://github.com/chicogong/photo-carry"
IMAGES = {
    "brand.png": "App/Brand.png",
    "lake.jpg": "App/Samples/山野/冰湖独舟.jpg",
    "ridges.jpg": "App/Samples/山野/山脊晨光.jpg",
    "lighthouse.jpg": "App/Samples/海岸/暮色灯塔.jpg",
    "mac-gallery.jpg": "Docs/图库预览.jpg",
    "iphone-gallery.jpg": "Docs/iPhone图库.jpg",
    "iphone-video.jpg": "Docs/iPhone视频.jpg",
    "share.jpg": "site/share.jpg",
}


def release_links(release):
    tag = release["tag_name"]
    if release["draft"] or release["prerelease"] or not tag.startswith("v"):
        raise ValueError("The download links require a published stable release.")
    files = {asset["name"]: asset["browser_download_url"] for asset in release["assets"]}
    name = f"PhotoCarry-{tag[1:]}"
    return {
        "tag": tag, "release_url": release["html_url"],
        "mac_url": files[f"{name}-macOS-arm64.zip"],
        "ipa_url": files[f"{name}-iPhone-unsigned.ipa"],
        "source_url": files[f"{name}-source.zip"],
        "sums_url": files["SHA256SUMS"],
    }


def build(output, base, release):
    links = release_links(release)
    images = output / "assets"
    images.mkdir(parents=True, exist_ok=True)
    for name, original in IMAGES.items():
        shutil.copyfile(ROOT / original, images / name)
    for name in ("style.css", "preview.js"):
        shutil.copyfile(SITE / name, output / name)
    shutil.copytree(SITE / "fonts", output / "fonts", dirs_exist_ok=True)
    page = Template((SITE / "page.html").read_text(encoding="utf-8"))
    for language, prefix, other_link, other_lang, guide, help_locale in [
        ("en", "", "zh/", "zh-Hans", "README.en.md#install-on-iphone-or-ipad", "en-us"),
        ("zh", "zh/", "../", "en", "README.md#在-iphone-上安装", "zh-cn"),
    ]:
        strings = json.loads((SITE / f"{language}.json").read_text(encoding="utf-8"))
        readme = f"{REPO}/blob/main/{guide.split('#')[0]}"
        values = dict(strings, **links, repo=REPO, base=base, canonical=base + prefix,
                      path="../" if prefix else "", home="./", other_url=other_link,
                      other_lang=other_lang, readme_url=readme, guide_url=f"{REPO}/blob/main/{guide}",
                      apple_help=f"https://support.apple.com/{help_locale}/102445")
        target = output / prefix
        target.mkdir(exist_ok=True)
        (target / "index.html").write_text(page.substitute({k: escape(v, quote=True) for k, v in values.items()}), encoding="utf-8")
    urls = "".join(f"<url><loc>{escape(base + suffix)}</loc></url>" for suffix in ("", "zh/"))
    (output / "sitemap.xml").write_text(
        '<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'
        + urls + "</urlset>\n", encoding="utf-8")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--release", type=Path, required=True, help="JSON from the GitHub releases/latest REST endpoint")
    parser.add_argument("--base-url", required=True, help="Public HTTPS project URL, including its path")
    parser.add_argument("--output", type=Path, default=ROOT / "dist/site")
    args = parser.parse_args()
    url = urlsplit(args.base_url)
    if url.scheme != "https" or not url.netloc or url.query or url.fragment:
        parser.error("--base-url must be an HTTPS URL without a query or fragment")
    build(args.output, args.base_url.rstrip("/") + "/", json.loads(args.release.read_text(encoding="utf-8")))
