"""Build the study guide PDFs from the HTML sources in this folder.

    docs/study_guide/guide_en.html  ->  docs/AgriPulse_Study_Guide.pdf
    docs/study_guide/guide_ar.html  ->  docs/AgriPulse_Study_Guide_AR.pdf

Needs Microsoft Edge or Google Chrome (headless printing). Run from the project root:
    python docs/study_guide/build_pdf.py
"""

from __future__ import annotations

import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
DOCS = HERE.parent
GUIDES = {"guide_en.html": "AgriPulse_Study_Guide.pdf", "guide_ar.html": "AgriPulse_Study_Guide_AR.pdf"}
BROWSERS = [
    r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
    r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    r"C:\Program Files (x86)\Google\Chrome\Application\chrome.exe",
    "/usr/bin/google-chrome", "/usr/bin/chromium", "/usr/bin/chromium-browser",
]


def find_browser() -> str:
    for b in BROWSERS:
        if Path(b).exists():
            return b
    for name in ("msedge", "chrome", "google-chrome", "chromium"):
        found = shutil.which(name)
        if found:
            return found
    sys.exit("Microsoft Edge or Google Chrome is needed to print the study guides.")


def main() -> int:
    browser = find_browser()
    with tempfile.TemporaryDirectory() as tmp:
        for html, pdf in GUIDES.items():
            out = Path(tmp) / pdf          # an ASCII path: some browsers fail on others
            subprocess.run([browser, "--headless=new", "--disable-gpu", "--no-pdf-header-footer",
                            "--allow-file-access-from-files", f"--user-data-dir={tmp}\\profile",
                            f"--print-to-pdf={out}", (HERE / html).as_uri()],
                           check=True, capture_output=True, timeout=180)
            shutil.copyfile(out, DOCS / pdf)
            print(f"docs/{pdf}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
