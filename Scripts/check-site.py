#!/usr/bin/env python3
"""Check project-relative links, fragments and assets in both published languages."""
import re
import sys
from html.parser import HTMLParser
from pathlib import Path
from urllib.parse import unquote, urljoin, urlsplit
from xml.etree import ElementTree


class Document(HTMLParser):
    def __init__(self, path):
        super().__init__()
        self.ids = set()
        self.links = []
        self.alternates = {}
        self.canonical = ""
        self.feed(path.read_text(encoding="utf-8"))

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if "id" in attrs:
            if attrs["id"] in self.ids:
                raise ValueError(f"Duplicate HTML id: {attrs['id']}")
            self.ids.add(attrs["id"])
        if tag == "link" and attrs.get("rel") == "canonical":
            self.canonical = attrs["href"]
        if tag == "link" and "hreflang" in attrs:
            self.alternates[attrs["hreflang"]] = attrs["href"]
        if tag == "img" and not attrs.get("alt"):
            # The brand icon is followed by the product name in its link.
            if "alt" not in attrs or not attrs["src"].endswith("/brand.png"):
                raise ValueError(f"Missing image alternative: {attrs.get('src')}")
        for key in ("href", "src"):
            if key in attrs:
                self.links.append(attrs[key])
        if tag == "meta" and attrs.get("property") == "og:image":
            self.links.append(attrs["content"])
        if "aria-controls" in attrs:
            self.links.append("#" + attrs["aria-controls"])


def verify(root):
    pages = {target: Document(target) for target in (root / "index.html", root / "zh/index.html")}
    base = pages[root / "index.html"].canonical
    base_url = urlsplit(base)
    if base_url.scheme != "https" or not base.endswith("/"):
        raise ValueError("Expected an absolute HTTPS project URL")
    expected = {"en": base, "zh-Hans": base + "zh/", "x-default": base}
    sitemap = ElementTree.parse(root / "sitemap.xml")
    if {node.text for node in sitemap.findall("{*}url/{*}loc")} != {base, base + "zh/"}:
        raise ValueError("Sitemap does not match the two canonical URLs")

    for source, page in pages.items():
        prefix = "" if source.parent == root else "zh/"
        if page.canonical != base + prefix or page.alternates != expected:
            raise ValueError(f"Incorrect canonical or language links in {source}")
        for link in page.links:
            url = urlsplit(urljoin(page.canonical, link))
            if url.netloc != base_url.netloc:
                if url.scheme != "https":
                    raise ValueError(f"Expected HTTPS in {source}: {link}")
                continue
            if not url.path.startswith(base_url.path):
                raise ValueError(f"Link escapes the project path in {source}: {link}")
            target = root / unquote(url.path[len(base_url.path):])
            if target.is_dir():
                target = target / "index.html"
            if not target.is_file():
                raise ValueError(f"Missing target in {source}: {link}")
            if url.fragment and (target not in pages or unquote(url.fragment) not in pages[target].ids):
                raise ValueError(f"Unknown fragment in {source}: {link}")
    css = (root / "style.css").read_text(encoding="utf-8")
    for asset in re.findall(r'url\("([^"]+)"\)', css):
        if not (root / asset).is_file():
            raise ValueError(f"Missing CSS asset: {asset}")
    print("Verified both languages, their alternate URLs, local links, images, fonts, panels and sitemap.")


if __name__ == "__main__":
    verify(Path(sys.argv[1]).resolve())
